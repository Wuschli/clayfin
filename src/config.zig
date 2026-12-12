//! Jellyfin login from a flat `key: value` file.
const std = @import("std");

pub const Config = struct {
    server: []const u8 = "",
    username: []const u8 = "",
    password: []const u8 = "",
};

fn value(raw: []const u8) []const u8 {
    const v = std.mem.trim(u8, raw, " \t\r");
    // Quoted values are taken literally, so passwords may contain anything.
    if (v.len > 0 and (v[0] == '"' or v[0] == '\'')) {
        const end = std.mem.lastIndexOfScalar(u8, v, v[0]).?;
        if (end > 0) return v[1..end];
    }
    if (v.len > 0 and v[0] == '#') return "";
    const end = std.mem.indexOf(u8, v, " #") orelse v.len;
    return std.mem.trim(u8, v[0..end], " \t");
}

/// The returned strings point into `text`.
fn parse(text: []const u8) !Config {
    var config: Config = .{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    var number: usize = 0;
    while (lines.next()) |raw| {
        number += 1;
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse {
            // Never print the line itself, it may hold the password.
            std.log.err("config line {d}: missing ':'", .{number});
            return error.InvalidConfig;
        };
        const key = std.mem.trim(u8, line[0..colon], " \t");
        const v = value(line[colon + 1 ..]);
        if (std.mem.eql(u8, key, "server")) {
            config.server = std.mem.trimEnd(u8, v, "/");
        } else if (std.mem.eql(u8, key, "username")) {
            config.username = v;
        } else if (std.mem.eql(u8, key, "password")) {
            config.password = v;
        } else std.log.warn("config line {d}: unknown key", .{number});
    }
    if (!std.mem.startsWith(u8, config.server, "http://") and !std.mem.startsWith(u8, config.server, "https://")) {
        std.log.err("config: 'server' must start with http:// or https://", .{});
        return error.InvalidConfig;
    }
    if (config.username.len == 0) {
        std.log.err("config: 'username' is missing", .{});
        return error.InvalidConfig;
    }
    return config;
}

pub fn load(io: std.Io, arena: std.mem.Allocator, path: []const u8) !Config {
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(64 * 1024)) catch |err| {
        std.log.err("config {s}: {t}", .{ path, err });
        return err;
    };
    return parse(text);
}

test parse {
    const config = try parse(
        \\# comment
        \\server: https://tv.example:8920/jf/  # trailing
        \\username: john-doe
        \\password: "a: #b"c"
    );
    try std.testing.expectEqualStrings("https://tv.example:8920/jf", config.server);
    try std.testing.expectEqualStrings("john-doe", config.username);
    try std.testing.expectEqualStrings("a: #b\"c", config.password);
    try std.testing.expectEqualStrings("x#y", value(" x#y # z"));
    try std.testing.expectEqualStrings("", value(" # only a comment"));
}
