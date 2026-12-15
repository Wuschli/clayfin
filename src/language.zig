// SPDX-License-Identifier: GPL-3.0-or-later
//! Languages of audio and subtitle tracks, and the choice of a track by a list
//! of preferred languages. The config takes short codes (`de`), files and
//! Jellyfin use ISO 639-2 (`ger`, `deu`) or tags with a region (`de-DE`).
const std = @import("std");

const Language = struct { short: []const u8, codes: []const []const u8, name: []const u8 };

const languages = [_]Language{
    .{ .short = "de", .codes = &.{ "ger", "deu" }, .name = "German" },
    .{ .short = "en", .codes = &.{"eng"}, .name = "English" },
    .{ .short = "ja", .codes = &.{"jpn"}, .name = "Japanese" },
    .{ .short = "fr", .codes = &.{ "fre", "fra" }, .name = "French" },
    .{ .short = "es", .codes = &.{"spa"}, .name = "Spanish" },
    .{ .short = "it", .codes = &.{"ita"}, .name = "Italian" },
    .{ .short = "nl", .codes = &.{ "dut", "nld" }, .name = "Dutch" },
    .{ .short = "pt", .codes = &.{"por"}, .name = "Portuguese" },
    .{ .short = "ru", .codes = &.{"rus"}, .name = "Russian" },
    .{ .short = "zh", .codes = &.{ "chi", "zho", "cmn" }, .name = "Chinese" },
    .{ .short = "ko", .codes = &.{"kor"}, .name = "Korean" },
    .{ .short = "pl", .codes = &.{"pol"}, .name = "Polish" },
    .{ .short = "sv", .codes = &.{"swe"}, .name = "Swedish" },
    .{ .short = "da", .codes = &.{"dan"}, .name = "Danish" },
    .{ .short = "no", .codes = &.{ "nor", "nob", "nno", "nb", "nn" }, .name = "Norwegian" },
    .{ .short = "fi", .codes = &.{"fin"}, .name = "Finnish" },
    .{ .short = "is", .codes = &.{ "ice", "isl" }, .name = "Icelandic" },
    .{ .short = "cs", .codes = &.{ "cze", "ces" }, .name = "Czech" },
    .{ .short = "sk", .codes = &.{ "slo", "slk" }, .name = "Slovak" },
    .{ .short = "hu", .codes = &.{"hun"}, .name = "Hungarian" },
    .{ .short = "ro", .codes = &.{ "rum", "ron" }, .name = "Romanian" },
    .{ .short = "bg", .codes = &.{"bul"}, .name = "Bulgarian" },
    .{ .short = "hr", .codes = &.{"hrv"}, .name = "Croatian" },
    .{ .short = "sr", .codes = &.{"srp"}, .name = "Serbian" },
    .{ .short = "sl", .codes = &.{"slv"}, .name = "Slovenian" },
    .{ .short = "el", .codes = &.{ "gre", "ell" }, .name = "Greek" },
    .{ .short = "tr", .codes = &.{"tur"}, .name = "Turkish" },
    .{ .short = "uk", .codes = &.{"ukr"}, .name = "Ukrainian" },
    .{ .short = "et", .codes = &.{"est"}, .name = "Estonian" },
    .{ .short = "lv", .codes = &.{"lav"}, .name = "Latvian" },
    .{ .short = "lt", .codes = &.{"lit"}, .name = "Lithuanian" },
    .{ .short = "ar", .codes = &.{"ara"}, .name = "Arabic" },
    .{ .short = "he", .codes = &.{"heb"}, .name = "Hebrew" },
    .{ .short = "fa", .codes = &.{ "per", "fas" }, .name = "Persian" },
    .{ .short = "hi", .codes = &.{"hin"}, .name = "Hindi" },
    .{ .short = "ta", .codes = &.{"tam"}, .name = "Tamil" },
    .{ .short = "te", .codes = &.{"tel"}, .name = "Telugu" },
    .{ .short = "th", .codes = &.{"tha"}, .name = "Thai" },
    .{ .short = "vi", .codes = &.{"vie"}, .name = "Vietnamese" },
    .{ .short = "id", .codes = &.{"ind"}, .name = "Indonesian" },
    .{ .short = "ms", .codes = &.{ "may", "msa" }, .name = "Malay" },
    .{ .short = "ca", .codes = &.{"cat"}, .name = "Catalan" },
    .{ .short = "eu", .codes = &.{ "baq", "eus" }, .name = "Basque" },
    .{ .short = "gl", .codes = &.{"glg"}, .name = "Galician" },
};

/// The language without a region: `de` of `de-DE`.
fn base(code: []const u8) []const u8 {
    const end = std.mem.indexOfAny(u8, code, "-_") orelse code.len;
    return std.mem.trim(u8, code[0..end], " ");
}

fn find(code: []const u8) ?*const Language {
    const b = base(code);
    for (&languages) |*l| {
        if (std.ascii.eqlIgnoreCase(b, l.short) or std.ascii.eqlIgnoreCase(code, l.name)) return l;
        for (l.codes) |other| if (std.ascii.eqlIgnoreCase(b, other)) return l;
    }
    return null;
}

/// Whether two codes name the same language. An empty code or `und` is no language.
pub fn same(a: []const u8, b: []const u8) bool {
    if (unknown(a) or unknown(b)) return false;
    if (find(a)) |la| return la == find(b);
    if (find(b) != null) return false;
    return std.ascii.eqlIgnoreCase(base(a), base(b));
}

fn unknown(code: []const u8) bool {
    const b = base(code);
    return b.len == 0 or std.ascii.eqlIgnoreCase(b, "und");
}

/// For the menu: "German" for `ger`, or the code itself.
pub fn name(code: []const u8) []const u8 {
    return if (find(code)) |l| l.name else code;
}

/// In a list of subtitle languages: no subtitles.
pub fn isNone(entry: []const u8) bool {
    return std.ascii.eqlIgnoreCase(entry, "none");
}

/// What a track menu shows of a track. Codec and channels only for audio.
pub const Label = struct {
    title: ?[]const u8 = null,
    lang: ?[]const u8 = null,
    forced: bool = false,
    codec: ?[]const u8 = null,
    channels: ?i64 = null,
};

/// E.g. "Director's commentary (English) · AC3 stereo". `number` names a
/// track that has neither title nor language.
pub fn writeLabel(w: *std.Io.Writer, label: Label, number: i64) !void {
    const lang = if (nonEmpty(label.lang)) |l| name(l) else null;
    if (nonEmpty(label.title)) |title| {
        try w.writeAll(title);
        // Titles such as "Deutsch" already say it.
        if (lang) |l| if (std.ascii.indexOfIgnoreCase(title, l) == null) try w.print(" ({s})", .{l});
    } else if (lang) |l| {
        try w.writeAll(l);
    } else try w.print("Track {d}", .{number});
    const says_forced = if (nonEmpty(label.title)) |title| std.ascii.indexOfIgnoreCase(title, "forced") != null else false;
    if (label.forced and !says_forced) try w.writeAll(" [forced]");
    if (nonEmpty(label.codec)) |codec| {
        try w.writeAll(" · ");
        for (codec) |ch| try w.writeByte(std.ascii.toUpper(ch));
    }
    if (label.channels) |n| switch (n) {
        1 => try w.writeAll(" mono"),
        2 => try w.writeAll(" stereo"),
        3...12 => try w.print(" {d}.1", .{n - 1}),
        else => {},
    };
}

fn nonEmpty(s: ?[]const u8) ?[]const u8 {
    const v = s orelse return null;
    return if (v.len > 0) v else null;
}

pub const Candidate = struct { lang: []const u8 = "", default: bool = false, forced: bool = false };

pub const Pick = union(enum) {
    /// No entry of the list fits.
    nothing,
    /// `none` came first.
    off,
    index: usize,
};

/// The first language of `wanted` that one of the tracks has. Of several in that
/// language the one marked as default; subtitles that only translate foreign
/// parts (forced) only if there are no others.
pub fn pick(tracks: []const Candidate, wanted: []const []const u8, subtitles: bool) Pick {
    for (wanted) |entry| {
        if (isNone(entry)) {
            if (subtitles) return .off;
            continue;
        }
        var best: ?usize = null;
        var best_score: u8 = 0;
        for (tracks, 0..) |track, i| {
            if (!same(track.lang, entry)) continue;
            var score: u8 = 1;
            if (track.default) score += 1;
            if (!(subtitles and track.forced)) score += 2;
            if (score > best_score) {
                best = i;
                best_score = score;
            }
        }
        if (best) |i| return .{ .index = i };
    }
    return .nothing;
}

/// Without full subtitles: the subtitles that only translate foreign parts
/// (signs, a language the characters switch to) for audio in `audio_lang`, the
/// one marked as default first.
pub fn forcedFor(tracks: []const Candidate, audio_lang: []const u8) ?usize {
    var found: ?usize = null;
    for (tracks, 0..) |track, i| {
        if (!track.forced or !same(track.lang, audio_lang)) continue;
        if (track.default) return i;
        if (found == null) found = i;
    }
    return found;
}

/// The audio track the `wanted` languages choose, else the default one or the
/// first, as mpv would.
pub fn preferredAudio(tracks: []const Candidate, wanted: []const []const u8) usize {
    switch (pick(tracks, wanted, false)) {
        .index => |i| return i,
        .off, .nothing => {},
    }
    for (tracks, 0..) |track, i| if (track.default) return i;
    return 0;
}

test same {
    try std.testing.expect(same("de", "ger"));
    try std.testing.expect(same("deu", "GER"));
    try std.testing.expect(same("de-DE", "de"));
    try std.testing.expect(same("en", "English"));
    try std.testing.expect(same("pt-BR", "por"));
    try std.testing.expect(same("gsw", "gsw")); // not in the table
    try std.testing.expect(!same("de", "eng"));
    try std.testing.expect(!same("gsw", "de"));
    try std.testing.expect(!same("", ""));
    try std.testing.expect(!same("und", "und"));
    try std.testing.expectEqualStrings("Japanese", name("jpn"));
    try std.testing.expectEqualStrings("gsw", name("gsw"));
}

test writeLabel {
    var buf: [128]u8 = undefined;
    const cases = [_]struct { Label, []const u8 }{
        .{ .{ .title = "Commentary", .lang = "eng", .codec = "ac3", .channels = 2 }, "Commentary (English) · AC3 stereo" },
        .{ .{ .title = "Deutsch", .lang = "ger", .codec = "eac3", .channels = 6 }, "Deutsch (German) · EAC3 5.1" },
        .{ .{ .title = "English", .lang = "eng" }, "English" },
        .{ .{ .lang = "jpn", .forced = true }, "Japanese [forced]" },
        .{ .{ .title = "German - Forced - SUBRIP", .lang = "ger", .forced = true }, "German - Forced - SUBRIP" },
        .{ .{ .title = "", .lang = "" }, "Track 3" },
        .{ .{ .codec = "aac", .channels = 1 }, "Track 3 · AAC mono" },
    };
    for (cases) |case| {
        var w = std.Io.Writer.fixed(&buf);
        try writeLabel(&w, case[0], 3);
        try std.testing.expectEqualStrings(case[1], w.buffered());
    }
}

test pick {
    const tracks = [_]Candidate{
        .{ .lang = "eng", .forced = true },
        .{ .lang = "jpn" },
        .{ .lang = "eng" },
        .{ .lang = "ger", .default = true },
        .{ .lang = "ger" },
    };
    try std.testing.expectEqual(Pick{ .index = 3 }, pick(&tracks, &.{ "de", "en" }, false));
    try std.testing.expectEqual(Pick{ .index = 2 }, pick(&tracks, &.{ "fr", "en" }, true));
    try std.testing.expectEqual(Pick{ .index = 0 }, pick(&tracks, &.{"en"}, false));
    try std.testing.expectEqual(Pick.off, pick(&tracks, &.{ "fr", "none", "en" }, true));
    try std.testing.expectEqual(Pick.nothing, pick(&tracks, &.{ "none", "fr" }, false));
    try std.testing.expectEqual(Pick.nothing, pick(&tracks, &.{}, true));
    const only_forced = [_]Candidate{.{ .lang = "eng", .forced = true }};
    try std.testing.expectEqual(Pick{ .index = 0 }, pick(&only_forced, &.{"en"}, true));
}

test forcedFor {
    const tracks = [_]Candidate{
        .{ .lang = "ger" },
        .{ .lang = "eng", .forced = true },
        .{ .lang = "ger", .forced = true },
        .{ .lang = "deu", .forced = true, .default = true },
    };
    try std.testing.expectEqual(3, forcedFor(&tracks, "de"));
    try std.testing.expectEqual(1, forcedFor(&tracks, "eng"));
    try std.testing.expectEqual(null, forcedFor(&tracks, "jpn"));
    try std.testing.expectEqual(null, forcedFor(&tracks, ""));
    try std.testing.expectEqual(2, forcedFor(tracks[0..3], "ger"));
}

test preferredAudio {
    const tracks = [_]Candidate{ .{ .lang = "eng" }, .{ .lang = "jpn", .default = true }, .{ .lang = "ger" } };
    try std.testing.expectEqual(2, preferredAudio(&tracks, &.{ "de", "en" }));
    try std.testing.expectEqual(1, preferredAudio(&tracks, &.{"fr"}));
    try std.testing.expectEqual(1, preferredAudio(&tracks, &.{}));
    try std.testing.expectEqual(0, preferredAudio(tracks[0..1], &.{}));
}
