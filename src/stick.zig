// SPDX-License-Identifier: GPL-3.0-or-later
//! The left stick of a controller as arrow keys: pushed far enough it is one
//! step in that direction, held there it repeats.
const std = @import("std");
const c = @import("c");
const Action = @import("keymap.zig").Action;

/// How far the stick has to be pushed (of 32767), and how far it has to come
/// back: apart, so a stick near the edge does not step twice.
const push = 18000;
const rest = 11000;
/// The time until the first repeated step, and between the next ones.
const first_ms = 400;
const next_ms = 130;
const never = std.math.maxInt(u64);

/// The controller the position belongs to.
var pad: c.SDL_JoystickID = 0;
var x: i32 = 0;
var y: i32 = 0;
var direction: ?Action = null;
/// When the step repeats, in SDL ticks.
var repeat_at: u64 = never;

/// An axis of controller `which` moved. The axes come one after the other, so
/// the direction is only looked at in `settled`: a stick let go from a diagonal
/// would else point along one axis for a moment.
pub fn moved(which: c.SDL_JoystickID, axis: u8, value: i16) void {
    if (axis != c.SDL_GAMEPAD_AXIS_LEFTX and axis != c.SDL_GAMEPAD_AXIS_LEFTY) return;
    if (which != pad) {
        // Another controller lying around does not disturb the one in use.
        if (direction != null) return;
        pad = which;
        x = 0;
        y = 0;
    }
    if (axis == c.SDL_GAMEPAD_AXIS_LEFTX) x = value else y = value;
}

/// All axes of controller `which` are up to date. Returns the direction if it
/// is a new one.
pub fn settled(which: c.SDL_JoystickID, now: u64) ?Action {
    if (which != pad) return null;
    const new = towards(x, y, direction);
    if (new == direction) return null;
    direction = new;
    repeat_at = if (new != null) now + first_ms else never;
    return new;
}

/// Where a stick at this position points to, after it pointed to `current`.
pub fn towards(px: i32, py: i32, current: ?Action) ?Action {
    const horizontal: Action = if (px < 0) .left else .right;
    const vertical: Action = if (py < 0) .up else .down;
    const ax = @abs(px);
    const ay = @abs(py);
    // Close to the diagonal the direction stays as it is.
    if (current) |d| {
        if (d == horizontal and ax > rest and (ay < push or ay * 3 < ax * 4)) return d;
        if (d == vertical and ay > rest and (ax < push or ax * 3 < ay * 4)) return d;
    }
    if (@max(ax, ay) < push) return null;
    return if (ax > ay) horizontal else vertical;
}

/// The direction again if it is held long enough.
pub fn repeated(now: u64) ?Action {
    if (now < repeat_at) return null;
    repeat_at = now + next_ms;
    return direction;
}

/// When `repeated` has something to do, in SDL ticks.
pub fn deadline() u64 {
    return repeat_at;
}

/// No more steps until the stick is moved again.
pub fn pause() void {
    repeat_at = never;
}

/// The controller is gone, maybe with its stick pushed.
pub fn removed(which: c.SDL_JoystickID) void {
    if (which != pad) return;
    x = 0;
    y = 0;
    direction = null;
    repeat_at = never;
}

test settled {
    const expect = std.testing.expectEqual;
    const none: ?Action = null;
    const to = struct {
        fn to(which: c.SDL_JoystickID, new_x: i16, new_y: i16, now: u64) ?Action {
            moved(which, c.SDL_GAMEPAD_AXIS_LEFTX, new_x);
            moved(which, c.SDL_GAMEPAD_AXIS_LEFTY, new_y);
            return settled(which, now);
        }
    }.to;
    defer removed(pad);
    // Drift and other axes do nothing.
    try expect(none, to(1, 6000, -7000, 0));
    moved(1, c.SDL_GAMEPAD_AXIS_RIGHTX, 32767);
    try expect(none, settled(1, 0));
    try expect(never, deadline());
    // One step, then repeated ones.
    try expect(.right, to(1, 20000, 0, 1000));
    try expect(none, to(1, 32767, 0, 1010));
    try expect(none, repeated(1399));
    try expect(.right, repeated(1400));
    try expect(none, repeated(1500));
    try expect(.right, repeated(1530));
    // Trembling at the edge is no new step.
    try expect(none, to(1, 15000, 0, 1600));
    try expect(none, to(1, 20000, 0, 1610));
    // A second controller does not interfere.
    try expect(none, to(2, 0, -32768, 1620));
    try expect(.right, direction);
    // Diagonal: stays, until the other axis clearly wins.
    try expect(none, to(1, 20000, 21000, 1700));
    try expect(.down, to(1, 20000, 30000, 1710));
    // From one end to the other, also the lowest value there is.
    try expect(.up, to(1, 0, -32768, 1800));
    pause();
    try expect(none, repeated(9000));
    try expect(none, to(1, 0, 0, 9100));
    try expect(none, direction);
    // Let go from a diagonal: no step along the axis that comes later.
    try expect(.right, to(1, 30000, 20000, 9200));
    try expect(none, to(1, 0, 0, 9300));
    try expect(never, deadline());
    // Unplugged while pushed.
    try expect(.left, to(1, -32768, 0, 9400));
    removed(1);
    try expect(none, repeated(99999));
}
