// SPDX-License-Identifier: GPL-3.0-or-later
//! Times of day and lengths as they are shown: "22:41", "1 h 52 min".
const std = @import("std");

pub const minutes_per_day = 24 * 60;

/// `minute` counts from midnight and may lie beyond the day.
pub fn timeOfDay(buf: []u8, minute: i64) []const u8 {
    const m: u64 = @intCast(@mod(minute, minutes_per_day));
    return std.fmt.bufPrint(buf, "{d:0>2}:{d:0>2}", .{ m / 60, m % 60 }) catch "";
}

/// Whole minutes, rounded up, so a few seconds still count as "1 min".
pub fn wholeMinutes(seconds: f64) i64 {
    if (!(seconds > 0)) return 0;
    return @intFromFloat(@ceil(@min(seconds, 1e9) / 60));
}

pub fn length(buf: []u8, minutes: i64) []const u8 {
    if (minutes < 60) return std.fmt.bufPrint(buf, "{d} min", .{minutes}) catch "";
    const rest = @mod(minutes, 60);
    if (rest == 0) return std.fmt.bufPrint(buf, "{d} h", .{@divTrunc(minutes, 60)}) catch "";
    return std.fmt.bufPrint(buf, "{d} h {d} min", .{ @divTrunc(minutes, 60), rest }) catch "";
}

/// When something that takes `seconds` from `now` (a minute of the day, with
/// its seconds) is over. The minute it ends in, as a clock shows it then.
pub fn endsAt(now_minute: i64, now_second: i64, seconds: f64) i64 {
    const total = now_second + @as(i64, @intFromFloat(@max(@round(@min(seconds, 1e9)), 0)));
    return now_minute + @divTrunc(total, 60);
}

/// What a video before its start takes and when it would end:
/// "1 h 52 min  ·  ends at 22:41", or "34 min left  ·  ends at 22:41" when it
/// was stopped `position` seconds in.
pub fn untilEnd(buf: []u8, now_minute: i64, now_second: i64, duration: f64, position: f64) []const u8 {
    const left = @max(duration - @max(position, 0), 0);
    var len_buf: [24]u8 = undefined;
    var end_buf: [8]u8 = undefined;
    const rest = length(&len_buf, wholeMinutes(left));
    const end = timeOfDay(&end_buf, endsAt(now_minute, now_second, left));
    const suffix = if (position > 0) " left" else "";
    return std.fmt.bufPrint(buf, "{s}{s}  ·  ends at {s}", .{ rest, suffix, end }) catch "";
}

test timeOfDay {
    var buf: [8]u8 = undefined;
    try std.testing.expectEqualStrings("22:41", timeOfDay(&buf, 22 * 60 + 41));
    try std.testing.expectEqualStrings("00:05", timeOfDay(&buf, 5));
    try std.testing.expectEqualStrings("01:10", timeOfDay(&buf, minutes_per_day + 70));
}

test length {
    var buf: [16]u8 = undefined;
    try std.testing.expectEqualStrings("0 min", length(&buf, 0));
    try std.testing.expectEqualStrings("34 min", length(&buf, 34));
    try std.testing.expectEqualStrings("2 h", length(&buf, 120));
    try std.testing.expectEqualStrings("1 h 52 min", length(&buf, 112));
    try std.testing.expectEqual(1, wholeMinutes(3));
    try std.testing.expectEqual(2, wholeMinutes(61));
    try std.testing.expectEqual(0, wholeMinutes(-1));
    try std.testing.expectEqual(0, wholeMinutes(std.math.nan(f64)));
}

test endsAt {
    // 22:40:50 plus 15 s is 22:41:05.
    try std.testing.expectEqual(22 * 60 + 41, endsAt(22 * 60 + 40, 50, 15));
    try std.testing.expectEqual(22 * 60 + 40, endsAt(22 * 60 + 40, 50, 9));
    try std.testing.expectEqual(23 * 60 + 40, endsAt(22 * 60 + 40, 0, 3600));
}

test untilEnd {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("1 h 52 min  ·  ends at 22:41", untilEnd(&buf, 20 * 60 + 49, 0, 112 * 60, 0));
    try std.testing.expectEqualStrings("34 min left  ·  ends at 23:55", untilEnd(&buf, 23 * 60 + 21, 0, 60 * 60, 26 * 60));
    // Past midnight.
    try std.testing.expectEqualStrings("2 h  ·  ends at 01:00", untilEnd(&buf, 23 * 60, 0, 2 * 3600, 0));
}
