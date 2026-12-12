//! Subtitle tracks of the current video and the menu to choose one.
const std = @import("std");
const c = @import("c");
const ui = @import("ui.zig");
const fit = @import("text.zig").fit;
const mouse = @import("mouse.zig");
const Scroll = @import("scroll.zig").Scroll;
const Action = @import("keymap.zig").Action;

const Track = struct {
    id: i64,
    selected: bool,
    label_buf: [128]u8,
    label_len: usize,

    fn label(self: *const Track) []const u8 {
        return self.label_buf[0..self.label_len];
    }
};

var tracks: [64]Track = undefined;
var count: usize = 0;
/// Highlighted menu entry; 0 is "Off", then come the tracks. Null: closed.
var menu: ?usize = null;
var scroll: Scroll = .{};
/// Shortened labels of the current frame.
var frame_buf: [16 * 1024]u8 = undefined;

pub fn reset() void {
    count = 0;
    menu = null;
}

pub fn active() bool {
    return current() != 0;
}

fn current() usize {
    for (tracks[0..count], 1..) |track, i| {
        if (track.selected) return i;
    }
    return 0;
}

pub fn isOpen() bool {
    return menu != null;
}

pub fn close() void {
    menu = null;
}

pub fn open() void {
    menu = current();
    scroll = .{};
}

/// For the mouse wheel.
pub fn scrollBy(distance: f32) void {
    scroll.by(distance);
}

/// A click on an entry.
pub fn choose(entry: usize) Choice {
    menu = entry;
    return handle(.select);
}

pub const Choice = union(enum) { none, off, track: i64 };

pub fn handle(action: Action) Choice {
    const entry = menu orelse return .none;
    scroll.pinned = false;
    switch (action) {
        // At either end, jump to the other one.
        .up => menu = if (entry == 0) count else entry - 1,
        .down => menu = if (entry >= count) 0 else entry + 1,
        .back => menu = null,
        .select => {
            menu = null;
            return if (entry == 0 or entry > count) .off else .{ .track = tracks[entry - 1].id };
        },
        else => {},
    }
    return .none;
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

/// Takes over mpv's "track-list" property.
pub fn update(node: *const c.mpv_node) void {
    count = 0;
    if (node.format != c.MPV_FORMAT_NODE_ARRAY) return;
    const list = node.u.list;
    for (0..@intCast(list.*.num)) |i| {
        if (count == tracks.len) break;
        const entry = list.*.values[i];
        if (entry.format != c.MPV_FORMAT_NODE_MAP) continue;
        const map: *const c.mpv_node_list = entry.u.list;
        if (!std.mem.eql(u8, string(map, "type") orelse "", "sub")) continue;
        const id = field(map, "id") orelse continue;
        if (id.format != c.MPV_FORMAT_INT64) continue;

        const track = &tracks[count];
        track.id = id.u.int64;
        track.selected = flag(map, "selected");
        var writer = std.Io.Writer.fixed(&track.label_buf);
        writeLabel(&writer, map, track.id) catch {}; // too long: cut off
        track.label_len = validLength(writer.buffered());
        count += 1;
    }
    if (menu) |entry| menu = @min(entry, count);
}

fn writeLabel(w: *std.Io.Writer, map: *const c.mpv_node_list, id: i64) !void {
    const lang = string(map, "lang");
    if (string(map, "title")) |title| {
        try w.writeAll(title);
        if (lang) |l| try w.print(" ({s})", .{l});
    } else if (lang) |l| {
        try w.writeAll(l);
    } else try w.print("Track {d}", .{id});
    if (flag(map, "forced")) try w.writeAll(" [forced]");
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
    const entry = menu orelse return;
    const row_u = 44;
    const row_h = row_u * s;
    const pad = 8 * s;
    const p: u16 = @intFromFloat(pad);
    const panel_w = @min(w, 560 * s);
    const total = count + 1;
    const fits: usize = @intFromFloat(@max((height - 2 * pad) / row_h, 1));
    const visible = @min(fits, total);
    const list_u: f32 = @floatFromInt(visible * row_u);
    scroll.update(@floatFromInt((entry -| visible / 2) * row_u), @floatFromInt((total - visible) * row_u));
    const window = scroll.window(row_u, list_u, total);

    var fba = std.heap.FixedBufferAllocator.init(&frame_buf);
    const chosen = current();
    var panel = ui.box(panel_w, @as(f32, @floatFromInt(visible)) * row_h + 2 * pad, ui.panel, 12 * s);
    panel.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
    panel.layout.padding = .{ .left = p, .right = p, .top = p, .bottom = p };
    mouse.spot(&panel, .panel);
    ui.open(panel);
    const inner = panel_w - 2 * pad;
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
        const label = if (i == 0) "Off" else tracks[i - 1].label();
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
