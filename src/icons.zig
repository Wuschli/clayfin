// SPDX-License-Identifier: GPL-3.0-or-later
//! The icons Clayfin shows, and which glyph of the icon font draws each of
//! them. The font is Lucide (built in) unless `icon_font` in config.yml names
//! another one; `icons:` there picks other glyphs. Drawn by text.zig.
const std = @import("std");

pub const Icon = enum {
    play,
    pause,
    /// Previous and next chapter (or episode without chapters).
    previous,
    next,
    audio,
    subtitles,
    previous_episode,
    next_episode,
    /// The mouse's way back to the previous page.
    back,
    /// Arrows beside a row's title, for the mouse.
    scroll_left,
    scroll_right,
    search,
    /// On the start page, without a picture of the user.
    profile,
    /// On the page "Who is watching?".
    add_profile,
    volume_muted,
    volume_zero,
    volume_low,
    volume_high,
};

/// Glyph names in Lucide (lucide.dev/icons).
pub const lucide = std.enums.EnumArray(Icon, []const u8).init(.{
    .play = "play",
    .pause = "pause",
    .previous = "skip-back",
    .next = "skip-forward",
    .audio = "music",
    .subtitles = "captions",
    .previous_episode = "chevron-left",
    .next_episode = "chevron-right",
    .back = "arrow-left",
    .scroll_left = "chevron-left",
    .scroll_right = "chevron-right",
    .search = "search",
    .profile = "user",
    .add_profile = "plus",
    .volume_muted = "volume-x",
    .volume_zero = "volume",
    .volume_low = "volume-1",
    .volume_high = "volume-2",
});

/// How config.yml names a glyph: `U+E13C` or `0xe13c`, a single character, or
/// else the glyph's name in the font.
pub const Glyph = union(enum) {
    codepoint: u21,
    name: []const u8,

    pub fn parse(spec: []const u8) Glyph {
        const hex = if (std.ascii.startsWithIgnoreCase(spec, "u+") or std.ascii.startsWithIgnoreCase(spec, "0x")) spec[2..] else "";
        if (hex.len > 0) if (std.fmt.parseInt(u21, hex, 16)) |cp| return .{ .codepoint = cp } else |_| {};
        if (std.unicode.utf8ByteSequenceLength(if (spec.len > 0) spec[0] else 0)) |n| {
            if (n == spec.len and n > 1) if (std.unicode.utf8Decode(spec)) |cp| return .{ .codepoint = cp } else |_| {};
        } else |_| {}
        return .{ .name = spec };
    }
};

/// One line below `icons:` in config.yml.
pub const Choice = struct { icon: Icon, glyph: Glyph };

/// Looks `name` up in lines of "name codepoint" (hexadecimal).
pub fn codepointIn(table: []const u8, name: []const u8) ?u21 {
    var lines = std.mem.splitScalar(u8, table, '\n');
    while (lines.next()) |line| {
        const space = std.mem.indexOfScalar(u8, line, ' ') orelse continue;
        if (!std.mem.eql(u8, line[0..space], name)) continue;
        return std.fmt.parseInt(u21, std.mem.trim(u8, line[space + 1 ..], " \r"), 16) catch null;
    }
    return null;
}

pub fn byName(name: []const u8) ?Icon {
    return std.meta.stringToEnum(Icon, name);
}

/// The volume indicator's loudspeaker.
pub fn volume(level: f64, muted: bool) Icon {
    if (muted) return .volume_muted;
    if (level < 0.5) return .volume_zero;
    return if (level < 50) .volume_low else .volume_high;
}

test "Glyph.parse" {
    try std.testing.expectEqual(Glyph{ .codepoint = 0xe13c }, Glyph.parse("U+E13C"));
    try std.testing.expectEqual(Glyph{ .codepoint = 0xe13c }, Glyph.parse("0xe13c"));
    try std.testing.expectEqual(Glyph{ .codepoint = '▶' }, Glyph.parse("▶"));
    try std.testing.expectEqualStrings("play_arrow", Glyph.parse("play_arrow").name);
    try std.testing.expectEqualStrings("x", Glyph.parse("x").name);
    try std.testing.expectEqualStrings("U+xyz", Glyph.parse("U+xyz").name);
}

test codepointIn {
    const table = "music e122\nplay e13c\n";
    try std.testing.expectEqual(0xe122, codepointIn(table, "music"));
    try std.testing.expectEqual(0xe13c, codepointIn(table, "play"));
    try std.testing.expectEqual(null, codepointIn(table, "pla"));
}

test volume {
    try std.testing.expectEqual(.volume_muted, volume(80, true));
    try std.testing.expectEqual(.volume_zero, volume(0, false));
    try std.testing.expectEqual(.volume_low, volume(30, false));
    try std.testing.expectEqual(.volume_high, volume(50, false));
}
