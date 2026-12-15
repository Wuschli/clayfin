// SPDX-License-Identifier: GPL-3.0-or-later
//! Finding a place in a video: seeks with the keys gather while they come
//! quickly, a preview above the bar shows where they land (Jellyfin's
//! trickplay thumbnail, the time and the chapter), and chapters are marked.
const std = @import("std");
const c = @import("c");
const ui = @import("ui.zig");
const jellyfin = @import("jellyfin.zig");
const Images = @import("images.zig").Images;
const Image = @import("images.zig").Image;

/// Where the gathered seeks lead, in seconds. Sent to mpv at `send_at`.
pub var target: ?f64 = null;
pub var send_at: u64 = 0;
/// How long a seek waits for the next key.
const gather_ms = 750;

/// Starts or moves a seek, `seconds` from where it is now.
pub fn by(seconds: f64, position: f64, duration: f64) void {
    to((target orelse position) + seconds, duration);
}

/// Starts or moves a seek to `seconds`.
pub fn to(seconds: f64, duration: f64) void {
    target = if (duration > 0) std.math.clamp(seconds, 0, duration) else @max(seconds, 0);
    send_at = c.SDL_GetTicks() + gather_ms;
}

/// To the start of the next chapter (`step` 1) or of this or the previous one
/// (-1). Returns false without chapters.
pub fn chapter(chapters: []const jellyfin.Chapter, step: i32, position: f64, duration: f64) bool {
    if (chapters.len == 0) return false;
    to(neighbour(chapters, step, target orelse position, duration), duration);
    return true;
}

fn neighbour(chapters: []const jellyfin.Chapter, step: i32, from: f64, duration: f64) f64 {
    if (step > 0) {
        for (chapters) |ch| if (ch.start > from + 0.5) return ch.start;
        // After the last one: its end is the end of the video.
        return if (duration > 0) duration else from;
    }
    // A few seconds into a chapter, back goes to its start, as in music players.
    var i = chapters.len;
    while (i > 0) {
        i -= 1;
        if (chapters[i].start < from - 3) return chapters[i].start;
    }
    return 0;
}

/// Previous and next (`step` -1 or 1): a seek to the neighbouring chapter, which
/// gathers like the others. Returns false if there is none in that direction:
/// then the neighbouring episode is next. The start of the video counts as a
/// chapter, also in a video without any, so previous first goes back to it.
pub fn chapterOrEpisode(chapters: []const jellyfin.Chapter, step: i32, position: f64, duration: f64) bool {
    const from = target orelse position;
    if (step > 0) {
        for (chapters) |ch| {
            // One right before the end would only end the video.
            if (duration > 0 and ch.start >= duration - 1) break;
            if (ch.start > from + 0.5) {
                to(ch.start, duration);
                return true;
            }
        }
        return false;
    }
    if (from < 3) return false;
    to(neighbour(chapters, -1, from, duration), duration);
    return true;
}

/// The seek to send now, if the keys have stopped.
pub fn due() ?f64 {
    const t = target orelse return null;
    if (c.SDL_GetTicks() < send_at) return null;
    target = null;
    return t;
}

pub fn cancel() void {
    target = null;
}

/// The chapter that `seconds` lies in.
fn chapterAt(chapters: []const jellyfin.Chapter, seconds: f64) ?jellyfin.Chapter {
    var found: ?jellyfin.Chapter = null;
    for (chapters) |ch| {
        if (ch.start > seconds) break;
        found = ch;
    }
    return found;
}

/// "1:02:03", or "2:03" in a video shorter than an hour.
pub fn formatTime(buf: []u8, seconds: f64, duration: f64) []const u8 {
    const t: u64 = @intFromFloat(@max(seconds, 0));
    return if (duration >= 3600)
        std.fmt.bufPrint(buf, "{d}:{d:0>2}:{d:0>2}", .{ t / 3600, t / 60 % 60, t % 60 }) catch ""
    else
        std.fmt.bufPrint(buf, "{d}:{d:0>2}", .{ t / 60, t % 60 }) catch "";
}

/// Thin gaps in the bar where chapters start. Inside the open bar element.
pub fn layoutMarks(chapters: []const jellyfin.Chapter, duration: f64, track_w: f32, thick: f32, s: f32) void {
    if (duration <= 0) return;
    const gap = @max(2 * s, 1);
    for (chapters) |ch| {
        if (ch.start <= 0 or ch.start >= duration) continue;
        const x: f32 = @floatCast(ch.start / duration * track_w);
        var mark = ui.box(gap, thick, .{ .r = 0, .g = 0, .b = 0, .a = 200 }, 0);
        mark.floating.attachTo = c.CLAY_ATTACH_TO_PARENT;
        mark.floating.offset = .{ .x = x - gap / 2, .y = 0 };
        ui.leaf(mark);
    }
}

var time_buf: [32]u8 = undefined;
/// The thumbnail: the tile's texture, showing only the part of the thumbnail.
var thumbnail: Image = .{};

/// The preview for `seconds`, above the open bar element of width `track_w`.
pub fn layoutPreview(video: *const jellyfin.Play, thumbs: *Images, seconds: f64, duration: f64, track_w: f32, s: f32) void {
    const pad = 6 * s;
    const p: u16 = @intFromFloat(pad);
    const inner = 240 * s;
    var image: ?*Image = null;
    var image_h: f32 = 0;
    if (video.trickplay) |trick| {
        var path_buf: [512]u8 = undefined;
        if (trick.find(&path_buf, video.id, seconds)) |found| if (thumbs.get(found.path)) |tile| {
            const w: f32 = @floatFromInt(trick.width);
            const h: f32 = @floatFromInt(trick.height);
            const col: f32 = @floatFromInt(found.column);
            const row: f32 = @floatFromInt(found.row);
            thumbnail = tile.*;
            thumbnail.region = .{ col * w / tile.w, row * h / tile.h, w / tile.w, h / tile.h };
            thumbnail.w = w;
            thumbnail.h = h;
            image = &thumbnail;
        };
        // Also while it loads, so the preview does not change its size.
        image_h = inner * @as(f32, @floatFromInt(trick.height)) / @as(f32, @floatFromInt(trick.width));
    }
    const ch = chapterAt(video.chapters, seconds);
    const named = ch != null and ch.?.name.len > 0;
    const line_h = 26 * s;
    const panel_w = inner + 2 * pad;
    const panel_h = image_h + (if (image_h > 0) pad else 0) + line_h * (if (named) @as(f32, 2) else 1) + 2 * pad;

    const frac: f32 = if (duration > 0) @floatCast(std.math.clamp(seconds / duration, 0, 1)) else 0;
    // Centred above the place, but not further out than a little past the bar's ends.
    const x = std.math.clamp(frac * track_w - panel_w / 2, -40 * s, track_w - panel_w + 40 * s);
    var panel = ui.box(panel_w, panel_h, ui.panel, 10 * s);
    panel.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
    panel.layout.padding = .{ .left = p, .right = p, .top = p, .bottom = p };
    panel.layout.childGap = 0;
    panel.layout.childAlignment.x = c.CLAY_ALIGN_X_CENTER;
    panel.floating.attachTo = c.CLAY_ATTACH_TO_PARENT;
    panel.floating.attachPoints = .{ .element = c.CLAY_ATTACH_POINT_LEFT_BOTTOM, .parent = c.CLAY_ATTACH_POINT_LEFT_TOP };
    panel.floating.offset = .{ .x = x, .y = -18 * s };
    ui.open(panel);
    defer ui.close();

    if (image_h > 0) {
        var picture = ui.box(inner, image_h, ui.dim, 6 * s);
        if (image) |i| picture.image.imageData = i;
        ui.leaf(picture);
        ui.leaf(ui.box(1, pad, ui.none, 0));
    }
    var time = ui.box(inner, line_h, ui.none, 0);
    time.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
    ui.open(time);
    ui.text(formatTime(&time_buf, seconds, duration), 20 * s, ui.white);
    ui.close();
    if (named) {
        var name = ui.box(inner, line_h, ui.none, 0);
        name.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        // Long names are cut off.
        const clipped = ui.canClip();
        if (clipped) ui.openClip(name, 0, 0) else ui.open(name);
        ui.text(ch.?.name, 16 * s, ui.grey);
        if (clipped) ui.closeClip() else ui.close();
    }
}
