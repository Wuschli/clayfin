//! Jellyfin server, login and preferred languages from a `key: value` file.
const std = @import("std");
const language = @import("language.zig");
const wol = @import("wol.zig");

pub const Config = struct {
    server: []const u8 = "",
    /// Empty: log in with Quick Connect.
    username: []const u8 = "",
    password: []const u8 = "",
    /// Preferred languages of the audio track, the first available wins.
    audio: []const []const u8 = &.{},
    /// The same for subtitles; `none` means without.
    subtitles: []const []const u8 = &.{},
    /// Replaces `subtitles` for audio in a language.
    subtitles_for: []const SubtitlesFor = &.{},
    /// Paused or on the start page, the picture dims after this many minutes
    /// without a key. 0: never.
    dim_after: u32 = 5,
    /// Woken with Wake-on-LAN when it does not answer.
    server_mac: ?wol.Mac = null,
    /// Woken with Wake-on-LAN when Clayfin starts.
    tv_mac: ?wol.Mac = null,
    /// `refresh_rate: match`: with --drm, the display switches to a refresh
    /// rate that fits the video while it plays. `fixed`: it keeps its mode.
    match_refresh_rate: bool = false,
    /// Seconds the video waits after such a switch, until the TV shows a picture.
    refresh_rate_wait: u32 = 3,

    /// The subtitle languages for an audio track in `audio_language`.
    pub fn subtitlesFor(self: *const Config, audio_language: []const u8) []const []const u8 {
        for (self.subtitles_for) |rule| {
            if (language.same(rule.audio, audio_language)) return rule.subtitles;
        }
        return self.subtitles;
    }
};

pub const SubtitlesFor = struct { audio: []const u8, subtitles: []const []const u8 };

/// Longer lists make no sense, and the choice joins them with others on the stack.
pub const max_languages = 32;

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

/// `[de, en]`, also without brackets or with spaces only.
fn list(arena: std.mem.Allocator, v: []const u8, number: usize) ![]const []const u8 {
    var items: std.ArrayList([]const u8) = .empty;
    var parts = std.mem.tokenizeAny(u8, std.mem.trim(u8, v, "[] "), ", \t\"'");
    while (parts.next()) |part| {
        if (items.items.len == max_languages) {
            std.log.warn("config line {d}: only the first {d} languages count", .{ number, max_languages });
            break;
        }
        try items.append(arena, part);
    }
    return items.items;
}

/// The returned strings point into `text`.
fn parse(arena: std.mem.Allocator, text: []const u8) !Config {
    var config: Config = .{};
    var rules: std.ArrayList(SubtitlesFor) = .empty;
    var in_rules = false; // below `subtitles_for:`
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
        const indented = raw[0] == ' ' or raw[0] == '\t';
        if (in_rules and indented) {
            try rules.append(arena, .{ .audio = key, .subtitles = try list(arena, v, number) });
            continue;
        }
        in_rules = false;
        if (std.mem.eql(u8, key, "server")) {
            config.server = std.mem.trimEnd(u8, v, "/");
        } else if (std.mem.eql(u8, key, "username")) {
            config.username = v;
        } else if (std.mem.eql(u8, key, "password")) {
            config.password = v;
        } else if (std.mem.eql(u8, key, "audio")) {
            config.audio = try list(arena, v, number);
        } else if (std.mem.eql(u8, key, "subtitles")) {
            config.subtitles = try list(arena, v, number);
        } else if (std.mem.eql(u8, key, "subtitles_for")) {
            in_rules = true;
        } else if (std.mem.eql(u8, key, "dim_after")) {
            const minutes = if (std.mem.eql(u8, v, "off") or std.mem.eql(u8, v, "never")) 0 else std.fmt.parseInt(u32, std.mem.trimEnd(u8, std.mem.trimEnd(u8, v, "min"), " "), 10) catch {
                std.log.err("config line {d}: 'dim_after' takes minutes, e.g. 5, or off", .{number});
                return error.InvalidConfig;
            };
            config.dim_after = minutes;
        } else if (std.mem.eql(u8, key, "server_mac") or std.mem.eql(u8, key, "tv_mac")) {
            const mac = wol.parseMac(v) orelse {
                std.log.err("config line {d}: '{s}' takes a MAC address, e.g. aa:bb:cc:dd:ee:ff", .{ number, key });
                return error.InvalidConfig;
            };
            if (key[0] == 's') config.server_mac = mac else config.tv_mac = mac;
        } else if (std.mem.eql(u8, key, "refresh_rate")) {
            if (std.mem.eql(u8, v, "match")) {
                config.match_refresh_rate = true;
            } else if (std.mem.eql(u8, v, "fixed")) {
                config.match_refresh_rate = false;
            } else {
                std.log.err("config line {d}: 'refresh_rate' takes match or fixed", .{number});
                return error.InvalidConfig;
            }
        } else if (std.mem.eql(u8, key, "refresh_rate_wait")) {
            config.refresh_rate_wait = std.fmt.parseInt(u32, std.mem.trimEnd(u8, std.mem.trimEnd(u8, v, "s"), " "), 10) catch {
                std.log.err("config line {d}: 'refresh_rate_wait' takes seconds, e.g. 3", .{number});
                return error.InvalidConfig;
            };
        } else std.log.warn("config line {d}: unknown key", .{number});
    }
    config.subtitles_for = rules.items;
    if (!std.mem.startsWith(u8, config.server, "http://") and !std.mem.startsWith(u8, config.server, "https://")) {
        std.log.err("config: 'server' must start with http:// or https://", .{});
        return error.InvalidConfig;
    }
    if (config.username.len == 0 and config.password.len > 0) {
        std.log.err("config: 'password' without 'username'", .{});
        return error.InvalidConfig;
    }
    return config;
}

pub fn load(io: std.Io, arena: std.mem.Allocator, path: []const u8) !Config {
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(64 * 1024)) catch |err| {
        std.log.err("config {s}: {t}", .{ path, err });
        return err;
    };
    return parse(arena, text);
}

test parse {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const config = try parse(arena.allocator(),
        \\# comment
        \\server: https://tv.example:8920/jf/  # trailing
        \\username: john-doe
        \\password: "a: #b"c"
        \\audio: [de, en]   # German, else English
        \\subtitles: none
        \\subtitles_for:
        \\  ja: [en]
        \\  zh: [de, en, none]
        \\dim_after: 10 min
        \\server_mac: aa:bb:cc:dd:ee:ff  # NAS
        \\refresh_rate: match
        \\refresh_rate_wait: 5 s
    );
    try std.testing.expectEqualStrings("https://tv.example:8920/jf", config.server);
    try std.testing.expectEqualStrings("john-doe", config.username);
    try std.testing.expectEqualStrings("a: #b\"c", config.password);
    try std.testing.expectEqual(2, config.audio.len);
    try std.testing.expectEqualStrings("en", config.audio[1]);
    try std.testing.expectEqual(1, config.subtitles.len);
    try std.testing.expectEqual(2, config.subtitles_for.len);
    try std.testing.expectEqualStrings("en", config.subtitlesFor("jpn")[0]);
    try std.testing.expectEqual(3, config.subtitlesFor("chi").len);
    try std.testing.expectEqualStrings("none", config.subtitlesFor("ger")[0]);
    try std.testing.expectEqualStrings("none", config.subtitlesFor("")[0]);
    try std.testing.expectEqualStrings("x#y", value(" x#y # z"));
    try std.testing.expectEqual(10, config.dim_after);
    try std.testing.expectEqual(0xff, config.server_mac.?[5]);
    try std.testing.expect(config.tv_mac == null);
    try std.testing.expect(config.match_refresh_rate);
    try std.testing.expectEqual(5, config.refresh_rate_wait);

    const quick = try parse(arena.allocator(), "server: http://jf:8096\n");
    try std.testing.expectEqualStrings("", quick.username);
    try std.testing.expectEqual(5, quick.dim_after);
    try std.testing.expect(!quick.match_refresh_rate);
    try std.testing.expect(!(try parse(arena.allocator(), "server: http://jf\nrefresh_rate: fixed\n")).match_refresh_rate);
    try std.testing.expectEqual(0, (try parse(arena.allocator(), "server: http://jf\ndim_after: off\n")).dim_after);
    try std.testing.expectEqualStrings("", value(" # only a comment"));
}
