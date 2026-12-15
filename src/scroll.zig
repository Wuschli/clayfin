// SPDX-License-Identifier: GPL-3.0-or-later
//! Scroll position. It follows the selection until the mouse takes over, which
//! moves it smoothly. All lengths are in units of the layout, not in pixels.
const std = @import("std");
const c = @import("c");

/// How much the mouse wheel scrolls per step.
pub const notch = 110;

/// Something is still moving, so another frame is needed.
pub var moving = false;
var seconds: f32 = 0; // since the last frame
var last_ns: u64 = 0;

/// Before the layout of every frame.
pub fn begin() void {
    const now = c.SDL_GetTicksNS();
    // After a pause the first step is that of a normal frame.
    seconds = if (moving) @min(@as(f32, @floatFromInt(now - last_ns)) / std.time.ns_per_s, 0.05) else 1.0 / 60.0;
    last_ns = now;
    moving = false;
}

pub const Scroll = struct {
    /// Set by the mouse: the position stays, wherever the selection is.
    pinned: bool = false,
    position: f32 = 0,
    goal: f32 = 0,
    /// The greatest useful position.
    last: f32 = 0,

    /// Call in every frame. `wanted` is where the selection is well visible.
    pub fn update(self: *Scroll, wanted: f32, last: f32) void {
        self.last = last;
        if (!self.pinned) {
            self.goal = @min(wanted, last);
            self.position = self.goal;
            return;
        }
        self.goal = std.math.clamp(self.goal, 0, last);
        const rest = self.goal - self.position;
        if (@abs(rest) < 0.5) {
            self.position = self.goal;
            return;
        }
        self.position += rest * (1 - @exp(-16 * seconds));
        moving = true;
    }

    pub fn by(self: *Scroll, distance: f32) void {
        self.pinned = true;
        self.goal = std.math.clamp(self.goal + distance, 0, self.last);
    }

    /// For a list with entries of equal length: those that are at least partly
    /// visible, and how far the first one sticks out.
    pub fn window(self: Scroll, size: f32, view: f32, len: usize) struct { first: usize, end: usize, hidden: f32 } {
        const first = @min(@as(usize, @intFromFloat(self.position / size)), len);
        const hidden = self.position - @as(f32, @floatFromInt(first)) * size;
        // A hair less, so rounding does not add an entry.
        const count: usize = @intFromFloat(@ceil((view + hidden) / size - 0.001));
        return .{ .first = first, .end = @min(first + count, len), .hidden = hidden };
    }
};

test Scroll {
    const expect = std.testing.expectEqual;
    seconds = 10; // arrives at once
    var scroll: Scroll = .{};
    scroll.update(40, 100);
    try expect(40, scroll.position);
    var w = scroll.window(10, 50, 15);
    try expect(4, w.first);
    try expect(9, w.end);
    scroll.by(15);
    scroll.update(40, 100); // no longer follows
    try std.testing.expectApproxEqAbs(55, scroll.position, 0.01);
    scroll.update(40, 100);
    w = scroll.window(10, 50, 15);
    try expect(5, w.first);
    try expect(11, w.end);
    try expect(5, w.hidden);
    scroll.by(500);
    try expect(100, scroll.goal);
    scroll.update(40, 30); // the list got shorter
    try expect(30, scroll.goal);
    scroll.pinned = false;
    scroll.update(20, 30);
    try expect(20, scroll.position);
}
