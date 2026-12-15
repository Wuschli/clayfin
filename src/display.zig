// SPDX-License-Identifier: GPL-3.0-or-later
//! Switches the display to a refresh rate that fits the video while it plays
//! (`refresh_rate: match` in config.yml, only with --drm), and back to the
//! normal mode afterwards. Always the same resolution. The TV goes black for
//! a moment at each switch, so the video starts only after `wait_ms`.
const std = @import("std");
const c = @import("c");
const refresh = @import("refresh.zig");

pub var enabled = false;
/// How long the TV needs after a switch until it shows a picture again.
pub var wait_ms: u64 = 3000;
var window: ?*c.SDL_Window = null;
/// The rate set for a video; null: the normal mode.
var set: ?f64 = null;

pub fn init(win: *c.SDL_Window, on: bool, drm: bool, wait_seconds: u32) void {
    window = win;
    wait_ms = @as(u64, wait_seconds) * std.time.ms_per_s;
    enabled = on and drm;
    if (on and !drm) std.log.info("refresh rate: matching the video needs --drm, the rate stays", .{});
    if (enabled) logRates();
}

/// The rates the display offers at its resolution, to see what can be chosen.
fn logRates() void {
    const display = c.SDL_GetDisplayForWindow(window.?);
    const desktop: *const c.SDL_DisplayMode = c.SDL_GetDesktopDisplayMode(display) orelse return;
    var count: c_int = 0;
    const modes = c.SDL_GetFullscreenDisplayModes(display, &count) orelse return;
    defer c.SDL_free(@ptrCast(modes));
    var buf: [512]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    for (modes[0..@intCast(count)]) |m| {
        const mode: *const c.SDL_DisplayMode = m;
        if (mode.w != desktop.w or mode.h != desktop.h or mode.pixel_density != desktop.pixel_density) continue;
        w.print(" {d:.3}", .{hz(mode)}) catch break;
    }
    std.log.info("refresh rate: {d}×{d} at {d:.3} Hz, offered:{s}", .{ desktop.w, desktop.h, hz(desktop), w.buffered() });
}

fn hz(mode: *const c.SDL_DisplayMode) f64 {
    if (mode.refresh_rate_denominator > 0) {
        return @as(f64, @floatFromInt(mode.refresh_rate_numerator)) / @as(f64, @floatFromInt(mode.refresh_rate_denominator));
    }
    return mode.refresh_rate;
}

/// Sets the mode that fits a video at `fps` (Jellyfin's frame rate, null if
/// unknown), or the normal one if none does. Returns true if it switched.
pub fn fit(fps: ?f64) bool {
    if (!enabled) return false;
    const win = window orelse return false;
    const display = c.SDL_GetDisplayForWindow(win);
    const desktop: *const c.SDL_DisplayMode = c.SDL_GetDesktopDisplayMode(display) orelse return false;
    const normal = hz(desktop);
    const now = set orelse normal;
    const rate = fps orelse {
        std.log.info("refresh rate: the video's frame rate is unknown", .{});
        return restore();
    };

    var count: c_int = 0;
    const modes = c.SDL_GetFullscreenDisplayModes(display, &count) orelse return false;
    defer c.SDL_free(@ptrCast(modes));
    // Only modes of the same size; SDL lists each rate once.
    var rates: [64]f64 = undefined;
    var found: [64]*const c.SDL_DisplayMode = undefined;
    var n: usize = 0;
    for (modes[0..@intCast(count)]) |m| {
        const mode: *const c.SDL_DisplayMode = m;
        if (mode.w != desktop.w or mode.h != desktop.h or mode.pixel_density != desktop.pixel_density) continue;
        if (n == rates.len) break;
        rates[n] = hz(mode);
        found[n] = mode;
        n += 1;
    }
    const best = refresh.choose(rate, rates[0..n], now) orelse {
        std.log.info("refresh rate: no mode of {d}×{d} fits {d:.3} fps", .{ desktop.w, desktop.h, rate });
        return restore();
    };
    const target = rates[best];
    if (refresh.same(target, now)) return false;
    if (refresh.same(target, normal)) return restore();
    std.log.info("refresh rate: {d:.3} Hz for {d:.3} fps", .{ target, rate });
    if (!c.SDL_SetWindowFullscreenMode(win, found[best])) {
        std.log.warn("refresh rate: {s}", .{c.SDL_GetError()});
        return false;
    }
    set = target;
    return true;
}

/// Back to the normal mode. Returns true if it switched.
pub fn restore() bool {
    if (set == null) return false;
    set = null;
    std.log.info("refresh rate: back to the normal mode", .{});
    if (!c.SDL_SetWindowFullscreenMode(window.?, null)) std.log.warn("refresh rate: {s}", .{c.SDL_GetError()});
    return true;
}
