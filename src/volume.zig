//! Volume control with a small indicator in the top right corner. The volume is
//! remembered in ~/.local/state/clayfin/volume.
const std = @import("std");
const c = @import("c");
const ui = @import("ui.zig");
const Action = @import("keymap.zig").Action;

const visible_ms = 1500;

pub var level: f64 = 100; // percent, as reported by mpv
pub var muted = false;
var changed = false; // by the user, not saved yet
/// When the indicator disappears, in SDL ticks. 0: not visible.
pub var hide_at: u64 = 0;

var triangle_left: f32 = -1; // direction for the renderer's triangle
var label: [8]u8 = undefined;
var path: ?[]const u8 = null; // where the volume is remembered
var saved: ?f64 = null;

/// Continues with the volume of the last run. Call after mpv's config file is
/// loaded, so this wins over a `volume` in there.
pub fn restore(io: std.Io, arena: std.mem.Allocator, env: *const std.process.Environ.Map, mpv: *c.mpv_handle) !void {
    path = if (env.get("XDG_STATE_HOME")) |dir|
        try std.fs.path.join(arena, &.{ dir, "clayfin/volume" })
    else if (env.get("HOME")) |dir|
        try std.fs.path.join(arena, &.{ dir, ".local/state/clayfin/volume" })
    else {
        std.log.warn("no home directory, the volume will not be remembered", .{});
        return;
    };
    var buf: [32]u8 = undefined;
    const content = std.Io.Dir.cwd().readFile(io, path.?, &buf) catch |err| {
        if (err != error.FileNotFound) std.log.warn("{s}: {t}", .{ path.?, err });
        return;
    };
    const value = parse(content) orelse {
        std.log.warn("{s}: not a volume", .{path.?});
        return;
    };
    saved = value;
    var volume = value;
    _ = c.mpv_set_property(mpv, "volume", c.MPV_FORMAT_DOUBLE, &volume);
}

fn parse(content: []const u8) ?f64 {
    const value = std.fmt.parseFloat(f64, std.mem.trim(u8, content, " \t\r\n")) catch return null;
    return if (value >= 0 and value <= 100) value else null;
}

/// Writes the volume if it was changed with the keys. Muting is not remembered.
pub fn save(io: std.Io) void {
    const file = path orelse return;
    if (!changed or saved == level) return;
    changed = false;
    write(io, file) catch |err| {
        std.log.warn("{s}: {t}", .{ file, err });
        return;
    };
    saved = level;
}

fn write(io: std.Io, file: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, std.fs.path.dirname(file).?);
    var buf: [32]u8 = undefined;
    // Replaced in one step, so the file is never half written.
    var temp: [std.fs.max_path_bytes]u8 = undefined;
    const new = try std.fmt.bufPrint(&temp, "{s}.new", .{file});
    try cwd.writeFile(io, .{ .sub_path = new, .data = try std.fmt.bufPrint(&buf, "{d:.0}\n", .{level}) });
    try cwd.rename(new, cwd, file, io);
}

/// Takes care of the volume keys. Returns false for all others.
pub fn handle(mpv: *c.mpv_handle, action: Action) bool {
    switch (action) {
        .volume_up, .volume_down => {
            run(mpv, &.{ "set", "mute", "no", null });
            run(mpv, &.{ "add", "volume", if (action == .volume_up) "5" else "-5", null });
            changed = true;
        },
        .mute => run(mpv, &.{ "cycle", "mute", null }),
        else => return false,
    }
    hide_at = c.SDL_GetTicks() + visible_ms;
    return true;
}

fn run(mpv: *c.mpv_handle, args: []const [*c]const u8) void {
    _ = c.mpv_command_async(mpv, 0, @constCast(args.ptr));
}

/// Returns true once when the indicator has to go.
pub fn expired() bool {
    if (hide_at == 0 or c.SDL_GetTicks() < hide_at) return false;
    hide_at = 0;
    return true;
}

pub fn layout(width: f32, s: f32) void {
    if (hide_at == 0) return;
    const panel_w = 190 * s;
    var panel = ui.box(panel_w, 36 * s, ui.panel, 18 * s);
    panel.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
    panel.layout.childGap = @intFromFloat(10 * s);
    panel.floating.attachTo = c.CLAY_ATTACH_TO_ROOT;
    panel.floating.offset = .{ .x = width - panel_w - 24 * s, .y = 24 * s };
    ui.open(panel);

    // A loudspeaker: a small box in front of a cone.
    const color = if (muted) ui.grey else ui.white;
    ui.open(ui.box(15 * s, 16 * s, ui.none, 0));
    var magnet = ui.box(5 * s, 8 * s, color, s);
    magnet.floating.attachTo = c.CLAY_ATTACH_TO_PARENT;
    magnet.floating.offset = .{ .x = 0, .y = 4 * s };
    ui.leaf(magnet);
    var cone = ui.box(13 * s, 16 * s, color, 0);
    cone.floating.attachTo = c.CLAY_ATTACH_TO_PARENT;
    cone.floating.offset = .{ .x = 2 * s, .y = 0 };
    cone.custom.customData = &triangle_left;
    ui.leaf(cone);
    ui.close();

    const track = 90 * s;
    ui.open(ui.box(track, 4 * s, ui.dim, 2 * s));
    const part: f32 = @floatCast(std.math.clamp(level / 100, 0, 1));
    if (part > 0) ui.leaf(ui.box(track * part, 4 * s, if (muted) ui.grey else ui.accent, 2 * s));
    ui.close();

    var number = ui.box(30 * s, 16 * s, ui.none, 0);
    number.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_RIGHT, .y = c.CLAY_ALIGN_Y_CENTER };
    ui.open(number);
    ui.text(if (muted) "Off" else std.fmt.bufPrint(&label, "{d:.0}", .{level}) catch "", 14 * s, color);
    ui.close();
    ui.close();
}

test parse {
    try std.testing.expectEqual(65, parse("65\n"));
    try std.testing.expectEqual(null, parse(""));
    try std.testing.expectEqual(null, parse("loud"));
    try std.testing.expectEqual(null, parse("130"));
    try std.testing.expectEqual(null, parse("nan"));
}
