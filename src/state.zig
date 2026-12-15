// SPDX-License-Identifier: GPL-3.0-or-later
//! Small files in ~/.local/state/clayfin that outlive a restart.
const std = @import("std");

var directory: ?[]const u8 = null;

/// Call once before anything else in here.
pub fn init(arena: std.mem.Allocator, env: *const std.process.Environ.Map) !void {
    directory = if (env.get("XDG_STATE_HOME")) |dir|
        try std.fs.path.join(arena, &.{ dir, "clayfin" })
    else if (env.get("HOME")) |dir|
        try std.fs.path.join(arena, &.{ dir, ".local/state/clayfin" })
    else
        null;
    if (directory == null) std.log.warn("no home directory, nothing will be remembered", .{});
}

/// Null if there is nothing (readable).
pub fn read(io: std.Io, name: []const u8, buf: []u8) ?[]const u8 {
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "{s}/{s}", .{ directory orelse return null, name }) catch return null;
    return std.Io.Dir.cwd().readFile(io, path, buf) catch |err| {
        if (err != error.FileNotFound) std.log.warn("{s}: {t}", .{ path, err });
        return null;
    };
}

/// Replaces the file in one step, so it is never half written. Returns false
/// if that failed.
pub fn write(io: std.Io, name: []const u8, data: []const u8) bool {
    return writeAs(io, name, data, .default_file);
}

/// Like `write`, for a file that only the user may read.
pub fn writeSecret(io: std.Io, name: []const u8, data: []const u8) bool {
    return writeAs(io, name, data, .fromMode(0o600));
}

fn writeAs(io: std.Io, name: []const u8, data: []const u8, permissions: std.Io.File.Permissions) bool {
    const dir = directory orelse return false;
    tryWrite(io, dir, name, data, permissions) catch |err| {
        std.log.warn("{s}/{s}: {t}", .{ dir, name, err });
        return false;
    };
    return true;
}

/// Gives the file another name, if there is one.
pub fn rename(io: std.Io, from: []const u8, to: []const u8) void {
    const dir = directory orelse return;
    var from_buf: [std.fs.max_path_bytes]u8 = undefined;
    var to_buf: [std.fs.max_path_bytes]u8 = undefined;
    const old = std.fmt.bufPrint(&from_buf, "{s}/{s}", .{ dir, from }) catch return;
    const new = std.fmt.bufPrint(&to_buf, "{s}/{s}", .{ dir, to }) catch return;
    const cwd = std.Io.Dir.cwd();
    cwd.rename(old, cwd, new, io) catch |err| {
        if (err != error.FileNotFound) std.log.warn("{s}: {t}", .{ old, err });
    };
}

/// Deletes the file, if there is one.
pub fn remove(io: std.Io, name: []const u8) void {
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "{s}/{s}", .{ directory orelse return, name }) catch return;
    std.Io.Dir.cwd().deleteFile(io, path) catch |err| {
        if (err != error.FileNotFound) std.log.warn("{s}: {t}", .{ path, err });
    };
}

fn tryWrite(io: std.Io, dir: []const u8, name: []const u8, data: []const u8, permissions: std.Io.File.Permissions) !void {
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, dir);
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    var new_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buf, "{s}/{s}", .{ dir, name });
    const new = try std.fmt.bufPrint(&new_buf, "{s}.new", .{path});
    // A leftover would keep its permissions.
    cwd.deleteFile(io, new) catch |err| if (err != error.FileNotFound) return err;
    try cwd.writeFile(io, .{ .sub_path = new, .data = data, .flags = .{ .permissions = permissions } });
    try cwd.rename(new, cwd, path, io);
}
