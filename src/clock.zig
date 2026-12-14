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
