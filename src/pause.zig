// SPDX-License-Identifier: GPL-3.0-or-later
//! While a video is paused: what plays, the clock and when it would end, quietly
//! at the top. After a while without a key, paused or on the start page, the
//! picture dims against burn-in; the next key only brings it back.
const std = @import("std");
const c = @import("c");
const ui = @import("ui.zig");
const text = @import("text.zig");
const clock = @import("clock.zig");
const mouse = @import("mouse.zig");

/// 0: never.
pub var dim_after_ms: u64 = 5 * std.time.ms_per_min;
pub var dimmed = false;
/// Whether the screen may dim now, and since when nothing happened (SDL ticks).
var allowed = false;
var quiet_since: u64 = 0;
/// The minute of the day the clock showed last, and whether the last frame
/// showed a time that depends on it (the clock, an end time).
var shown_minute: i64 = -1;
var clock_shown = false;

/// A key, a click or a command from another device. Returns true if the
/// picture was dimmed: then that is all it does.
pub fn activity() bool {
    quiet_since = c.SDL_GetTicks();
    defer dimmed = false;
    return dimmed;
}

/// Once per turn of the main loop, with whether the screen may dim now (paused
/// or on the start page). Returns true if the screen has to be redrawn.
pub fn update(may_dim: bool) bool {
    const now = c.SDL_GetTicks();
    if (may_dim != allowed) {
        allowed = may_dim;
        quiet_since = now;
    }
    if (!allowed or dim_after_ms == 0) {
        defer dimmed = false;
        return dimmed;
    }
    if (dimmed or now < quiet_since + dim_after_ms) return false;
    dimmed = true;
    return true;
}

/// When `update` has something to do, in SDL ticks.
pub fn deadline() u64 {
    if (!allowed or dimmed or dim_after_ms == 0) return std.math.maxInt(u64);
    return quiet_since + dim_after_ms;
}

pub const Now = struct { minute: i64, second: i64 };

fn wallClock() Now {
    var t: c.SDL_Time = 0;
    var dt: c.SDL_DateTime = undefined;
    if (!c.SDL_GetCurrentTime(&t) or !c.SDL_TimeToDateTime(t, &dt, true)) return .{ .minute = 0, .second = 0 };
    return .{ .minute = dt.hour * 60 + dt.minute, .second = dt.second };
}

/// When the clock shows the next minute, in SDL ticks.
pub fn nextMinute() u64 {
    return c.SDL_GetTicks() + @as(u64, @intCast(60 - wallClock().second)) * std.time.ms_per_s;
}

/// Before the elements of a frame are declared.
pub fn beginFrame() void {
    clock_shown = false;
}

/// The time of day for a frame that shows it or something that follows from it.
pub fn wallNow() Now {
    const t = wallClock();
    shown_minute = t.minute;
    clock_shown = true;
    return t;
}

/// Whether the last frame showed the time of day, so it is redrawn each minute.
pub fn showsClock() bool {
    return clock_shown;
}

/// Whether the clock would show another minute than in the last frame.
pub fn minuteChanged() bool {
    return clock_shown and wallClock().minute != shown_minute;
}

/// "1 h 52 min  ·  ends at 22:41" for a video of `duration` seconds, stopped at `position`.
pub fn untilEnd(buf: []u8, duration: f64, position: f64) []const u8 {
    const t = wallNow();
    return clock.untilEnd(buf, t.minute, t.second, duration, position);
}

pub const Info = struct {
    /// The show or the film, and below it season, episode and title, or the year.
    name: []const u8,
    about: []const u8,
    position: f64,
    duration: f64,
    /// A quiet arrow left of the name, which stops the video with the mouse.
    back: bool = false,
};

// The strings must live until the frame is drawn.
var clock_buf: [8]u8 = undefined;
var line_buf: [96]u8 = undefined;
var fit_buf: [1024]u8 = undefined;

/// Light enough to read on a bright picture.
const quiet = c.Clay_Color{ .r = 215, .g = 215, .b = 222, .a = 255 };

/// The line at the top, over a shade that fades out downwards.
pub fn layout(info: Info, w: f32, s: f32) void {
    const t = wallNow();

    // Strips of whole pixels, small enough that no steps show.
    const strip_h = @max(@round(2 * s), 1);
    const strips: usize = @intFromFloat(@round(190 * s / strip_h));
    const shade_h = strip_h * @as(f32, @floatFromInt(strips));
    var shade = ui.box(w, shade_h, ui.none, 0);
    shade.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
    shade.floating.attachTo = c.CLAY_ATTACH_TO_ROOT;
    ui.open(shade);
    for (0..strips) |i| {
        const left = 1 - @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(strips));
        const black = c.Clay_Color{ .r = 0, .g = 0, .b = 0, .a = 215 * left * left };
        ui.leaf(ui.box(w, strip_h, black, 0));
    }
    ui.close();

    const side = 64 * s;
    const inner = @max(w - 2 * side, 1);
    if (info.back) {
        const size = 40 * s;
        var arrow = ui.box(size, size, if (mouse.over(.back)) ui.hover else ui.none, size / 2);
        arrow.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        arrow.floating.attachTo = c.CLAY_ATTACH_TO_ROOT;
        // Centred on the name's line, just left of it.
        arrow.floating.offset = .{ .x = side - size - 8 * s, .y = 40 * s };
        mouse.spot(&arrow, .back);
        ui.open(arrow);
        ui.icon(.back, 24 * s, if (mouse.over(.back)) ui.white else quiet);
        ui.close();
    }
    var line = ui.box(inner, 0, ui.none, 0);
    line.layout.sizing.height = std.mem.zeroes(c.Clay_SizingAxis); // fits
    line.floating.attachTo = c.CLAY_ATTACH_TO_ROOT;
    line.floating.offset = .{ .x = side, .y = 40 * s };
    ui.open(line);

    var fba = std.heap.FixedBufferAllocator.init(&fit_buf);
    const a = fba.allocator();
    const left_w = inner * 0.65;
    var names = ui.box(left_w, 0, ui.none, 0);
    names.layout.sizing.height = std.mem.zeroes(c.Clay_SizingAxis);
    names.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
    names.layout.childGap = @intFromFloat(6 * s);
    ui.open(names);
    ui.outlinedText(text.fit(a, info.name, 30 * s, left_w), 30 * s, ui.white);
    if (info.about.len > 0) ui.outlinedText(text.fit(a, info.about, 20 * s, left_w), 20 * s, quiet);
    ui.close();

    var times = ui.box(inner - left_w, 0, ui.none, 0);
    times.layout.sizing.height = std.mem.zeroes(c.Clay_SizingAxis);
    times.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
    times.layout.childAlignment.x = c.CLAY_ALIGN_X_RIGHT;
    times.layout.childGap = @intFromFloat(6 * s);
    ui.open(times);
    ui.outlinedText(clock.timeOfDay(&clock_buf, t.minute), 30 * s, ui.white);
    if (info.duration > 0) {
        const left = @max(info.duration - info.position, 0);
        var end_buf: [8]u8 = undefined;
        var len_buf: [24]u8 = undefined;
        const end = clock.timeOfDay(&end_buf, clock.endsAt(t.minute, t.second, left));
        const rest = clock.length(&len_buf, clock.wholeMinutes(left));
        const shown = std.fmt.bufPrint(&line_buf, "ends at {s}  ·  {s} left", .{ end, rest }) catch "";
        ui.outlinedText(shown, 20 * s, quiet);
    }
    ui.close();
    ui.close();
}

/// Over everything else.
pub fn layoutDim(w: f32, h: f32) void {
    if (!dimmed) return;
    var cover = ui.box(w, h, .{ .r = 0, .g = 0, .b = 0, .a = 215 }, 0);
    cover.floating.attachTo = c.CLAY_ATTACH_TO_ROOT;
    cover.floating.zIndex = 100;
    ui.leaf(cover);
}
