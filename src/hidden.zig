// SPDX-License-Identifier: GPL-3.0-or-later
//! Shows removed from Next Up. Jellyfin cannot do that, so it only affects
//! Clayfin. A show is back as soon as one of its episodes is played here, or
//! if it was continued elsewhere, so that another episode is next. Each
//! profile has its own.
const std = @import("std");
const state = @import("state.zig");
const profiles = @import("profiles.zig");

var file_buf: [96]u8 = undefined;
var file: []const u8 = "hidden-next-up";
const max_count = 200;
const max_id = 64;

// One "episode series" per line, oldest first.
var buffer: [max_count * 2 * (max_id + 1)]u8 = undefined;
var len: usize = 0;

/// Those of the profile `user`; null: the one login of config.yml.
pub fn load(io: std.Io, user: ?[]const u8) void {
    file = if (user) |id| profiles.hiddenFile(&file_buf, id) catch "hidden-next-up" else "hidden-next-up";
    len = if (state.read(io, file, &buffer)) |text| text.len else 0;
    // Ignore an incomplete last line.
    len = if (std.mem.lastIndexOfScalar(u8, buffer[0..len], '\n')) |end| end + 1 else 0;
}

/// `episode` is the one that would be next.
pub fn contains(episode: []const u8) bool {
    var lines = std.mem.tokenizeScalar(u8, buffer[0..len], '\n');
    while (lines.next()) |line| {
        var ids = std.mem.splitScalar(u8, line, ' ');
        if (std.mem.eql(u8, ids.first(), episode)) return true;
    }
    return false;
}

/// Returns false if it could not be saved; it is still hidden until the end.
pub fn add(io: std.Io, episode: []const u8, series: []const u8) bool {
    if (!remember(episode, series)) return false;
    return state.write(io, file, buffer[0..len]);
}

/// Call when an episode of the series is played.
pub fn remove(io: std.Io, series: []const u8) void {
    if (forget(series)) _ = state.write(io, file, buffer[0..len]);
}

fn remember(episode: []const u8, series: []const u8) bool {
    if (episode.len == 0 or episode.len > max_id or series.len == 0 or series.len > max_id) return false;
    _ = forget(series);
    while (len + episode.len + series.len + 2 > buffer.len) cut(0);
    const line = std.fmt.bufPrint(buffer[len..], "{s} {s}\n", .{ episode, series }) catch return false;
    len += line.len;
    return true;
}

fn forget(series: []const u8) bool {
    var found = false;
    var start: usize = 0;
    while (std.mem.indexOfScalarPos(u8, buffer[0..len], start, '\n')) |end| {
        const line = buffer[start..end];
        const space = std.mem.indexOfScalar(u8, line, ' ') orelse line.len;
        if (space < line.len and std.mem.eql(u8, line[space + 1 ..], series)) {
            cut(start);
            found = true;
        } else start = end + 1;
    }
    return found;
}

/// Removes the line that begins at `start`.
fn cut(start: usize) void {
    const next = std.mem.indexOfScalarPos(u8, buffer[0..len], start, '\n').? + 1;
    std.mem.copyForwards(u8, buffer[start..], buffer[next..len]);
    len -= next - start;
}

test {
    const expect = std.testing.expect;
    _ = remember("e1", "s1");
    _ = remember("e2", "s2");
    _ = remember("e3", "s3");
    try expect(contains("e2") and !contains("s2") and !contains("e"));
    try expect(forget("s2") and !forget("s2"));
    try expect(contains("e1") and !contains("e2") and contains("e3"));
    _ = remember("e4", "s3"); // replaces the old entry
    try std.testing.expectEqualStrings("e1 s1\ne4 s3\n", buffer[0..len]);

    var id: [64]u8 = undefined;
    for (0..1000) |i| {
        const s = try std.fmt.bufPrint(&id, "{d:0>64}", .{i});
        try expect(remember(s, s));
    }
    try expect(contains(try std.fmt.bufPrint(&id, "{d:0>64}", .{999})) and !contains("e1"));
    try expect(len <= buffer.len and buffer[len - 1] == '\n');
}
