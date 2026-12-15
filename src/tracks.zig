// SPDX-License-Identifier: GPL-3.0-or-later
//! Audio and subtitle tracks of the current video, and the menu to choose one.
//! At the start the menu can also ask, when no preferred language fits.
const std = @import("std");
const c = @import("c");
const ui = @import("ui.zig");
const fit = @import("text.zig").fit;
const mouse = @import("mouse.zig");
const Scroll = @import("scroll.zig").Scroll;
const Action = @import("keymap.zig").Action;
const language = @import("language.zig");

pub const Kind = enum { audio, sub };

const Track = struct {
    id: i64,
    selected: bool,
    default: bool,
    forced: bool,
    lang_buf: [16]u8,
    lang_len: usize,
    label_buf: [160]u8,
    label_len: usize,

    fn label(self: *const Track) []const u8 {
        return self.label_buf[0..self.label_len];
    }

    fn lang(self: *const Track) []const u8 {
        return self.lang_buf[0..self.lang_len];
    }
};

const List = struct {
    items: [64]Track = undefined,
    count: usize = 0,

    fn slice(self: *const List) []const Track {
        return self.items[0..self.count];
    }
};

var lists: std.EnumArray(Kind, List) = .initFill(.{});
/// Bit n: the n-th subtitle added from outside only translates foreign parts.
/// Jellyfin knows it (`.forced.srt`), mpv's sub-add takes no such flag.
pub var forced_external: u64 = 0;
/// Which menu is open.
var menu: ?Kind = null;
/// Highlighted entry; for subtitles 0 is "Off", then come the tracks.
var entry: usize = 0;
/// The menu was opened by the start of the video, which waits for an answer.
var asking = false;
var scroll: Scroll = .{};
/// Shortened labels of the current frame.
var frame_buf: [16 * 1024]u8 = undefined;

pub fn reset() void {
    forced_external = 0;
    lists.getPtr(.audio).count = 0;
    lists.getPtr(.sub).count = 0;
    close();
}

pub fn count(kind: Kind) usize {
    return lists.get(kind).count;
}

/// Whether subtitles are on.
pub fn active() bool {
    return current(.sub) != 0;
}

/// Entries before the first track.
fn first(kind: Kind) usize {
    return if (kind == .sub) 1 else 0;
}

fn entries(kind: Kind) usize {
    return count(kind) + first(kind);
}

fn current(kind: Kind) usize {
    for (lists.getPtr(kind).slice(), first(kind)..) |track, i| {
        if (track.selected) return i;
    }
    return 0;
}

pub fn isOpen() bool {
    return menu != null;
}

pub fn openKind() ?Kind {
    return menu;
}

pub fn isAsking() bool {
    return asking;
}

pub fn close() void {
    menu = null;
    asking = false;
}

pub fn open(kind: Kind) void {
    menu = kind;
    entry = current(kind);
    asking = false;
    scroll = .{};
}

/// Opens the menu at the start; it stays until it is answered.
pub fn ask(kind: Kind) void {
    open(kind);
    asking = true;
}

/// For the mouse wheel.
pub fn scrollBy(distance: f32) void {
    scroll.by(distance);
}

/// A click on an entry.
pub fn choose(i: usize) Choice {
    entry = i;
    return handle(.select);
}

pub const Choice = union(enum) {
    none,
    /// Subtitles off.
    off,
    track: struct { kind: Kind, id: i64 },
};

pub fn handle(action: Action) Choice {
    const kind = menu orelse return .none;
    if (entries(kind) == 0) { // a video without sound
        if (action == .back or action == .select) close();
        return .none;
    }
    const last = entries(kind) - 1;
    scroll.pinned = false;
    switch (action) {
        // At either end, jump to the other one.
        .up => entry = if (entry == 0) last else entry - 1,
        .down => entry = if (entry >= last) 0 else entry + 1,
        .back => close(),
        .select => {
            close();
            if (entry < first(kind) or entry > last) return .off;
            return .{ .track = .{ .kind = kind, .id = lists.get(kind).items[entry - first(kind)].id } };
        },
        else => {},
    }
    return .none;
}

/// The language of a track, or "" if it has none or is unknown.
pub fn languageOf(kind: Kind, id: i64) []const u8 {
    for (lists.getPtr(kind).slice()) |*track| {
        if (track.id == id) return track.lang();
    }
    return "";
}

/// The language of the audio track that plays.
pub fn audioLanguage() []const u8 {
    for (lists.getPtr(.audio).slice()) |*track| {
        if (track.selected) return track.lang();
    }
    return "";
}

/// The track for the first of the `wanted` languages that is there.
pub fn pick(kind: Kind, wanted: []const []const u8) language.Pick {
    const list = lists.getPtr(kind);
    var candidates: [64]language.Candidate = undefined;
    for (list.slice(), 0..) |*track, i| {
        candidates[i] = .{ .lang = track.lang(), .default = track.default, .forced = track.forced };
    }
    return language.pick(candidates[0..list.count], wanted, kind == .sub);
}

pub fn has(kind: Kind, id: i64) bool {
    for (lists.getPtr(kind).slice()) |track| {
        if (track.id == id) return true;
    }
    return false;
}

/// The forced subtitles for audio in `audio_lang`, if there are any.
pub fn forcedFor(audio_lang: []const u8) ?i64 {
    const list = lists.getPtr(.sub);
    var candidates: [64]language.Candidate = undefined;
    for (list.slice(), 0..) |*track, i| {
        candidates[i] = .{ .lang = track.lang(), .default = track.default, .forced = track.forced };
    }
    const i = language.forcedFor(candidates[0..list.count], audio_lang) orelse return null;
    return list.items[i].id;
}

/// mpv's id of the track that plays, if one does.
pub fn selected(kind: Kind) ?i64 {
    for (lists.getPtr(kind).slice()) |track| {
        if (track.selected) return track.id;
    }
    return null;
}

pub fn idAt(kind: Kind, index: usize) i64 {
    return lists.get(kind).items[index].id;
}

fn field(map: *const c.mpv_node_list, name: []const u8) ?c.mpv_node {
    for (0..@intCast(map.num)) |i| {
        if (std.mem.eql(u8, std.mem.span(map.keys[i]), name)) return map.values[i];
    }
    return null;
}

fn string(map: *const c.mpv_node_list, name: []const u8) ?[]const u8 {
    const node = field(map, name) orelse return null;
    if (node.format != c.MPV_FORMAT_STRING) return null;
    const s = std.mem.span(node.u.string);
    return if (s.len > 0) s else null;
}

fn flag(map: *const c.mpv_node_list, name: []const u8) bool {
    const node = field(map, name) orelse return false;
    return node.format == c.MPV_FORMAT_FLAG and node.u.flag != 0;
}

fn int(map: *const c.mpv_node_list, name: []const u8) ?i64 {
    const node = field(map, name) orelse return null;
    return if (node.format == c.MPV_FORMAT_INT64) node.u.int64 else null;
}

/// Takes over mpv's "track-list" property.
pub fn update(node: *const c.mpv_node) void {
    lists.getPtr(.audio).count = 0;
    lists.getPtr(.sub).count = 0;
    defer if (menu) |kind| {
        entry = @min(entry, entries(kind) -| 1);
    };
    if (node.format != c.MPV_FORMAT_NODE_ARRAY) return;
    const array = node.u.list;
    var external: u6 = 0; // subtitles added from outside so far
    for (0..@intCast(array.*.num)) |i| {
        const item = array.*.values[i];
        if (item.format != c.MPV_FORMAT_NODE_MAP) continue;
        const map: *const c.mpv_node_list = item.u.list;
        const kind = std.meta.stringToEnum(Kind, string(map, "type") orelse "") orelse continue;
        const list = lists.getPtr(kind);
        if (list.count == list.items.len) continue;
        const id = int(map, "id") orelse continue;

        const track = &list.items[list.count];
        track.id = id;
        track.selected = flag(map, "selected");
        track.default = flag(map, "default");
        track.forced = flag(map, "forced");
        if (kind == .sub and flag(map, "external")) {
            if (forced_external >> external & 1 != 0) track.forced = true;
            external +|= 1;
        }
        const lang = string(map, "lang") orelse "";
        track.lang_len = if (lang.len <= track.lang_buf.len) lang.len else 0;
        @memcpy(track.lang_buf[0..track.lang_len], lang[0..track.lang_len]);
        var writer = std.Io.Writer.fixed(&track.label_buf);
        writeLabel(&writer, map, kind, id, track.forced) catch {}; // too long: cut off
        track.label_len = validLength(writer.buffered());
        list.count += 1;
    }
}

fn writeLabel(w: *std.Io.Writer, map: *const c.mpv_node_list, kind: Kind, id: i64, forced: bool) !void {
    const audio = kind == .audio;
    try language.writeLabel(w, .{
        .title = string(map, "title"),
        .lang = string(map, "lang"),
        .forced = forced,
        .codec = if (audio) string(map, "codec") else null,
        .channels = if (audio) int(map, "demux-channel-count") else null,
    }, id);
}

/// Drops a character that was cut in half at the end.
fn validLength(s: []const u8) usize {
    var n = s.len;
    while (n > 0 and n + 4 > s.len) : (n -= 1) {
        if (std.unicode.utf8ValidateSlice(s[0..n])) return n;
    }
    return if (std.unicode.utf8ValidateSlice(s[0..n])) n else 0;
}

/// `height` is the space above the controls, `s` the size of a unit.
pub fn layout(w: f32, height: f32, s: f32) void {
    const kind = menu orelse return;
    const row_u = 44;
    const title_u = 40;
    const row_h = row_u * s;
    const pad = 8 * s;
    const p: u16 = @intFromFloat(pad);
    const panel_w = @min(w, 640 * s);
    const total = @max(entries(kind), 1); // with a line that says there is none
    const fits: usize = @intFromFloat(@max((height - 2 * pad - title_u * s) / row_h, 1));
    const visible = @min(fits, total);
    const list_u: f32 = @floatFromInt(visible * row_u);
    scroll.update(@floatFromInt((entry -| visible / 2) * row_u), @floatFromInt((total - visible) * row_u));
    const window = scroll.window(row_u, list_u, total);

    var fba = std.heap.FixedBufferAllocator.init(&frame_buf);
    const chosen = if (entries(kind) == 0) total else current(kind); // no dot
    var panel = ui.box(panel_w, (list_u + title_u) * s + 2 * pad, ui.panel, 12 * s);
    panel.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
    panel.layout.padding = .{ .left = p, .right = p, .top = p, .bottom = p };
    mouse.spot(&panel, .panel);
    ui.open(panel);
    const inner = panel_w - 2 * pad;
    var title = ui.box(inner, title_u * s, ui.none, 0);
    title.layout.childAlignment.y = c.CLAY_ALIGN_Y_CENTER;
    title.layout.padding.left = @intFromFloat(16 * s);
    ui.open(title);
    ui.text(switch (kind) {
        .audio => if (asking) "No preferred language. Audio track:" else "Audio track",
        .sub => if (asking) "No preferred language. Subtitles:" else "Subtitles",
    }, 18 * s, ui.grey);
    ui.close();
    var list = ui.box(inner, list_u * s, ui.none, 0);
    list.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
    ui.openClip(list, 0, -window.hidden * s);
    for (window.first..window.end) |i| {
        var row = ui.box(inner, row_h, if (i == entry) ui.accent else if (mouse.over(.{ .track = i })) ui.dim else ui.none, 8 * s);
        mouse.spot(&row, .{ .track = i });
        row.layout.childAlignment.y = c.CLAY_ALIGN_Y_CENTER;
        row.layout.padding.left = @intFromFloat(16 * s);
        row.layout.childGap = @intFromFloat(14 * s);
        ui.open(row);
        // A dot marks the current choice.
        ui.leaf(ui.box(10 * s, 10 * s, if (i == chosen) ui.white else ui.none, 5 * s));
        const label = if (entries(kind) == 0) "No audio track" else if (i < first(kind)) "Off" else lists.getPtr(kind).items[i - first(kind)].label();
        ui.text(fit(fba.allocator(), label, 20 * s, inner - 56 * s), 20 * s, ui.white);
        ui.close();
    }
    ui.closeClip();
    ui.close();
}

test validLength {
    try std.testing.expectEqual(3, validLength("abc"));
    try std.testing.expectEqual(1, validLength("a\xe6\x9d"));
    try std.testing.expectEqual(0, validLength(""));
}
