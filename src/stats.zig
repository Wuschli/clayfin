//! Playback statistics for debugging: measures how long each video frame
//! stays on the screen and shows mpv's own counters. Also logged every second.
const std = @import("std");
const c = @import("c");
const ui = @import("ui.zig");

pub var visible = false;

/// reply_userdata of our requests; the properties follow in order.
pub const first_reply = 100;
const Property = enum { fps, estimated_fps, decoder, width, height, format, dropped, decoder_dropped, delayed, avsync };
const names = [_][*:0]const u8{
    "container-fps",               "estimated-vf-fps", "hwdec-current",            "video-params/w",         "video-params/h",
    "video-params/hw-pixelformat", "frame-drop-count", "decoder-frame-drop-count", "vo-delayed-frame-count", "avsync",
};
var values: [names.len][32]u8 = undefined;
var lens: [names.len]usize = @splat(0);

var refresh: f64 = 60;
var last_swap: u64 = 0; // 0: do not measure the next frame
var window_start: u64 = 0;
// Since the last line:
var frames: u32 = 0;
var redraws: u32 = 0;
var longest: u64 = 0;
var held: [6]u32 = @splat(0); // frames shown for 0, 1, 2 ... 5+ refreshes
// Since the video started:
var total: u64 = 0;
var irregular: u64 = 0;

const line_count = 6;
var lines: [line_count][128]u8 = undefined;
var line_lens: [line_count]usize = @splat(0);

/// Call when a video starts.
pub fn reset() void {
    total = 0;
    irregular = 0;
    lens = @splat(0);
    line_lens = @splat(0);
    held = @splat(0);
    frames = 0;
    redraws = 0;
    longest = 0;
    window_start = 0;
    interrupt();
}

/// Call on pause and seek, so the gap does not count as a stutter.
pub fn interrupt() void {
    last_swap = 0;
}

fn get(property: Property) []const u8 {
    const i = @intFromEnum(property);
    return if (lens[i] > 0) values[i][0..lens[i]] else "-";
}

/// Takes over an answer from mpv.
pub fn reply(event: *const c.mpv_event) void {
    const i = event.reply_userdata - first_reply;
    if (i >= names.len) return;
    lens[i] = 0;
    if (event.@"error" < 0) return;
    const property: *c.mpv_event_property = @ptrCast(@alignCast(event.data orelse return));
    if (property.format != c.MPV_FORMAT_STRING) return;
    const string: *[*:0]const u8 = @ptrCast(@alignCast(property.data orelse return));
    const value = std.mem.span(string.*);
    lens[i] = @min(value.len, values[i].len);
    @memcpy(values[i][0..lens[i]], value[0..lens[i]]);
}

/// Call after each buffer swap. `new_frame` is false if only the UI changed.
pub fn swapped(mpv: *c.mpv_handle, window: *c.SDL_Window, new_frame: bool) void {
    if (!visible) return;
    const now = c.SDL_GetTicksNS();
    if (!new_frame) {
        redraws += 1;
    } else {
        if (last_swap != 0) measure(now - last_swap);
        last_swap = now;
    }
    if (window_start == 0) window_start = now;
    if (now - window_start < std.time.ns_per_s) return;

    if (c.SDL_GetCurrentDisplayMode(c.SDL_GetDisplayForWindow(window))) |mode| {
        if (mode.*.refresh_rate > 0) refresh = mode.*.refresh_rate;
    }
    summarize(now - window_start);
    // Asynchronous, so measuring does not cause stutter itself.
    for (names, 0..) |name, i| _ = c.mpv_get_property_async(mpv, first_reply + i, name, c.MPV_FORMAT_STRING);
    window_start = now;
    frames = 0;
    redraws = 0;
    longest = 0;
    held = @splat(0);
}

fn measure(ns: u64) void {
    frames += 1;
    total += 1;
    longest = @max(longest, ns);
    const n = refreshes(ns, refresh);
    held[@min(n, held.len - 1)] += 1;
    const fps = std.fmt.parseFloat(f64, get(.fps)) catch return;
    if (fps > 0 and !regular(n, refresh / fps)) irregular += 1;
}

/// How many screen refreshes fit into that time.
fn refreshes(ns: u64, hz: f64) usize {
    return @intFromFloat(@round(@as(f64, @floatFromInt(ns)) * hz / std.time.ns_per_s));
}

/// 24 fps on 60 Hz has to alternate between 2 and 3 refreshes. Anything else
/// is a frame that came too early or too late.
fn regular(n: usize, ideal: f64) bool {
    const shown: f64 = @floatFromInt(n);
    return shown >= @floor(ideal + 0.01) and shown <= @max(@ceil(ideal - 0.01), 1);
}

fn print(index: usize, comptime format: []const u8, args: anytype) void {
    line_lens[index] = (std.fmt.bufPrint(&lines[index], format, args) catch return).len;
}

fn summarize(elapsed: u64) void {
    const seconds = @as(f64, @floatFromInt(elapsed)) / std.time.ns_per_s;
    const shown = @as(f64, @floatFromInt(frames)) / seconds;
    const longest_ms = @as(f64, @floatFromInt(longest)) / std.time.ns_per_ms;
    print(0, "Video {s}x{s} {s}, {s} fps (measured {s})", .{ get(.width), get(.height), get(.format), get(.fps), get(.estimated_fps) });
    print(1, "Screen {d:.2} Hz, shown {d:.1} fps, extra redraws {d}", .{ refresh, shown, redraws });
    print(2, "Refreshes per frame  0: {d}  1: {d}  2: {d}  3: {d}  4: {d}  5+: {d}", .{ held[0], held[1], held[2], held[3], held[4], held[5] });
    print(3, "Irregular {d} of {d} frames, longest {d:.1} ms", .{ irregular, total, longest_ms });
    print(4, "Dropped {s}, by decoder {s}, delayed {s}", .{ get(.dropped), get(.decoder_dropped), get(.delayed) });
    print(5, "Decoder {s}, A/V offset {s} s", .{ get(.decoder), get(.avsync) });
    std.log.info("stats: {s} | {s} | {s} | {s} | {s} | {s}", .{ text(0), text(1), text(2), text(3), text(4), text(5) });
}

fn text(index: usize) []const u8 {
    return lines[index][0..line_lens[index]];
}

/// Floats in the top left corner, on top of everything else.
pub fn layout(s: f32) void {
    if (!visible) return;
    const pad: u16 = @intFromFloat(10 * s);
    var panel = ui.box(560 * s, line_count * 22 * s + 20 * s, ui.panel, 8 * s);
    panel.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
    panel.layout.padding = .{ .left = pad, .right = pad, .top = pad, .bottom = pad };
    panel.floating.attachTo = c.CLAY_ATTACH_TO_ROOT;
    panel.floating.offset = .{ .x = 24 * s, .y = 24 * s };
    ui.open(panel);
    for (0..line_count) |i| {
        ui.open(ui.box(540 * s, 22 * s, ui.none, 0));
        ui.text(if (line_lens[i] > 0) text(i) else if (i == 0) "Measuring …" else "", 14 * s, ui.white);
        ui.close();
    }
    ui.close();
}

test regular {
    try std.testing.expectEqual(2, refreshes(33_400_000, 60));
    try std.testing.expectEqual(3, refreshes(50_100_000, 60));
    const film = 60.0 / 23.976;
    try std.testing.expect(!regular(1, film) and regular(2, film) and regular(3, film) and !regular(4, film));
    const matched = 23.976 / 23.976;
    try std.testing.expect(!regular(0, matched) and regular(1, matched) and !regular(2, matched));
    try std.testing.expect(!regular(1, 50.0 / 25.0) and regular(2, 50.0 / 25.0) and !regular(3, 50.0 / 25.0));
}
