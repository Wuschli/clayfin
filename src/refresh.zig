// SPDX-License-Identifier: GPL-3.0-or-later
//! Which refresh rate of the display fits a video: one at which every frame is
//! shown equally long. Films at 23.976 fps on a 60 Hz display show every
//! other frame longer (3:2), which makes slow pans judder. Without `c`, so
//! `zig test src/refresh.zig` works; switching the mode is in display.zig.
const std = @import("std");

/// How far a rate may be from a whole multiple of the frame rate: a mode of
/// 24 Hz for a film at 23.976 fps repeats one frame every 42 s, which is far
/// better than 60 Hz. 25 fps on 24 Hz (4 %) is not.
const near = 0.0015;
/// Closer than this, a rate counts as exact.
const exact = 0.0002;
/// More frames per frame than this are no help.
const max_multiple = 10;

/// The best of `rates` (in Hz) for a video at `fps`, or null if none fits.
/// Exact multiples win over near ones. Of equally good ones, `current` wins,
/// so the display does not go black for nothing, else the highest rate:
/// 25 fps then plays at 50 Hz rather than 25 Hz, where the controls would
/// move slowly.
pub fn choose(fps: f64, rates: []const f64, current: f64) ?usize {
    if (!(fps >= 1 and fps <= 300)) return null; // also NaN
    var best: ?usize = null;
    var best_exact = false;
    for (rates, 0..) |rate, i| {
        const fit = errorOf(fps, rate) orelse continue;
        const is_exact = fit < exact;
        if (best) |b| {
            if (best_exact and !is_exact) continue;
            if (best_exact == is_exact) {
                if (same(rates[b], current)) continue;
                if (!same(rate, current) and rate <= rates[b]) continue;
            }
        }
        best = i;
        best_exact = is_exact;
    }
    return best;
}

/// How far `rate` is from the nearest whole multiple of `fps`, relatively;
/// null if too far.
fn errorOf(fps: f64, rate: f64) ?f64 {
    if (!(rate > 0)) return null;
    const multiple = @round(rate / fps);
    if (multiple < 1 or multiple > max_multiple) return null;
    const fit = @abs(rate / multiple - fps) / fps;
    return if (fit < near) fit else null;
}

pub fn same(a: f64, b: f64) bool {
    return @abs(a - b) < 0.001;
}

test choose {
    const ntsc = 24000.0 / 1001.0;
    const tv = [_]f64{ 60, 59.94, 50, 30, 29.97, 25, 24, ntsc };
    try std.testing.expectEqual(7, choose(23.976025, &tv, 60).?);
    try std.testing.expectEqual(6, choose(24, &tv, 60).?);
    // 25 Hz and 50 Hz are both exact: the higher one.
    try std.testing.expectEqual(2, choose(25, &tv, 60).?);
    // 60 Hz already fits 30 fps exactly: no switch, although 30 Hz would as well.
    try std.testing.expectEqual(0, choose(30, &tv, 60).?);
    try std.testing.expectEqual(1, choose(30000.0 / 1001.0, &tv, 60).?);
    try std.testing.expectEqual(1, choose(59.94, &tv, 60).?);

    // Without 23.976 Hz, 24 Hz is near enough; 60 Hz is not.
    const plain = [_]f64{ 60, 50, 24 };
    try std.testing.expectEqual(2, choose(ntsc, &plain, 60).?);
    try std.testing.expectEqual(null, choose(ntsc, &.{ 60, 50 }, 60));
    // 24 fps on a display with only 60 and 59.94: nothing fits.
    try std.testing.expectEqual(null, choose(24, &.{ 60, 59.94 }, 60));
    // Exact beats near, even below the current rate.
    try std.testing.expectEqual(1, choose(24, &.{ ntsc, 24 }, ntsc).?);
    // Near, and the current one is as good: stay.
    try std.testing.expectEqual(0, choose(24, &.{ 23.98, 23.98 }, 23.98).?);
    // 120 Hz is an exact multiple of 24 fps, higher than 24 Hz.
    try std.testing.expectEqual(2, choose(24, &.{ 60, 24, 120 }, 60).?);
    // A rate the video cannot fit in whole frames.
    try std.testing.expectEqual(null, choose(25, &.{ 60, 24 }, 60));
    // Unknown or nonsense frame rates.
    try std.testing.expectEqual(null, choose(0, &tv, 60));
    try std.testing.expectEqual(null, choose(std.math.nan(f64), &tv, 60));
    try std.testing.expectEqual(1, choose(25, &.{ 0, 50 }, 60).?);
}
