//! Volume control with a small indicator in the top right corner. It sets the
//! volume of the system (PipeWire's default output, through `wpctl`), so apps
//! started from Clayfin play at the same volume and the system keeps it. Without
//! PipeWire it falls back to mpv's own volume, remembered in
//! ~/.local/state/clayfin/volume.
const std = @import("std");
const c = @import("c");
const ui = @import("ui.zig");
const state = @import("state.zig");
const Action = @import("keymap.zig").Action;

const visible_ms = 1500;
const file = "volume";
const step = 5;
const sink = "@DEFAULT_AUDIO_SINK@";

pub var level: f64 = 100; // percent
pub var muted = false;
/// Whether the system's volume is used, or mpv's.
pub var system = false;
var changed = false; // by the user, not saved yet
/// When the indicator disappears, in SDL ticks. 0: not visible.
pub var hide_at: u64 = 0;

var triangle_left: f32 = -1; // direction for the renderer's triangle
var label: [8]u8 = undefined;
var saved: ?f64 = null;

/// What the system should get: the level, and 0x100 for muted. The worker
/// applies the latest one; key repeats may skip values in between.
var wanted: std.atomic.Value(u16) = .init(0);
var signal_buf: [1]u8 = undefined;
var signal: std.Io.Queue(u8) = .init(&signal_buf);
var worker: ?std.Io.Future(void) = null;

/// Takes the system's volume, or else continues with mpv's volume of the last
/// run. Call after mpv's config file is loaded, so this wins over a `volume`
/// in there.
pub fn init(io: std.Io, gpa: std.mem.Allocator, mpv: *c.mpv_handle) void {
    if (initSystem(io, gpa)) {
        // The system does the work, mpv stays at full volume.
        var full: f64 = 100;
        _ = c.mpv_set_property(mpv, "volume", c.MPV_FORMAT_DOUBLE, &full);
        migrate(io);
    } else {
        std.log.warn("volume: using mpv's", .{});
        restore(io, mpv);
    }
}

/// Takes the system's volume and from now on changes that one. Returns false
/// without PipeWire.
pub fn initSystem(io: std.Io, gpa: std.mem.Allocator) bool {
    const now = readSystem(io, gpa) catch |err| {
        std.log.warn("volume: no system volume ({t})", .{err});
        return false;
    };
    level = now.level;
    muted = now.muted;
    wanted.raw = encode(level, muted);
    worker = io.concurrent(work, .{ io, wanted.raw }) catch |err| {
        std.log.warn("volume: {t}", .{err});
        return false;
    };
    system = true;
    std.log.info("volume: system, {d:.0}%{s}", .{ level, if (muted) " (muted)" else "" });
    return true;
}

/// Waits until the system has the last volume set. Call before quitting, so an
/// app started next plays at that volume.
pub fn deinit(io: std.Io) void {
    if (worker) |*w| {
        signal.close(io);
        w.await(io);
        worker = null;
    }
    save(io);
}

/// The volume Clayfin remembered before it used the system's: the system gets
/// it once, so the sound is as loud as before.
fn migrate(io: std.Io) void {
    var buf: [32]u8 = undefined;
    const content = state.read(io, file, &buf) orelse return;
    if (parse(content)) |value| {
        level = value;
        changed = true;
        apply(io);
        std.log.info("volume: took over {d:.0}% from {s}", .{ value, file });
    }
    state.remove(io, file);
}

fn restore(io: std.Io, mpv: *c.mpv_handle) void {
    var buf: [32]u8 = undefined;
    const content = state.read(io, file, &buf) orelse return;
    const value = parse(content) orelse {
        std.log.warn("saved volume: not a number from 0 to 100", .{});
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

/// Writes mpv's volume if it was changed with the keys. Muting is not remembered.
/// The system keeps its volume itself.
pub fn save(io: std.Io) void {
    if (system or !changed or saved == level) return;
    changed = false;
    var buf: [32]u8 = undefined;
    const data = std.fmt.bufPrint(&buf, "{d:.0}\n", .{level}) catch return;
    if (state.write(io, file, data)) saved = level;
}

/// Takes care of the volume keys. Returns false for all others. Without mpv,
/// only the system's volume changes.
pub fn handle(io: std.Io, mpv: ?*c.mpv_handle, action: Action) bool {
    switch (action) {
        .volume_up, .volume_down => {
            changed = true;
            if (system) {
                const delta: f64 = if (action == .volume_up) step else -step;
                level = std.math.clamp(@round(level + delta), 0, 100);
                muted = false;
                apply(io);
            } else if (mpv) |m| {
                run(m, &.{ "set", "mute", "no", null });
                run(m, &.{ "add", "volume", if (action == .volume_up) "5" else "-5", null });
            }
        },
        .mute => if (system) {
            muted = !muted;
            apply(io);
        } else if (mpv) |m| run(m, &.{ "cycle", "mute", null }),
        else => return false,
    }
    hide_at = c.SDL_GetTicks() + visible_ms;
    return true;
}

/// Sets the volume or mute from another device; null keeps it, `toggle`
/// switches muting. Shows the indicator like the keys.
pub fn set(io: std.Io, mpv: *c.mpv_handle, value: ?f64, mute: ?bool, toggle: bool) void {
    changed = true;
    if (system) {
        if (value) |v| level = std.math.clamp(@round(v), 0, 100);
        if (mute) |m| muted = m;
        if (toggle) muted = !muted;
        apply(io);
    } else {
        var buf: [16]u8 = undefined;
        if (value) |v| run(mpv, &.{ "set", "volume", (std.fmt.bufPrintZ(&buf, "{d:.0}", .{std.math.clamp(v, 0, 100)}) catch return).ptr, null });
        if (mute) |m| run(mpv, &.{ "set", "mute", if (m) "yes" else "no", null });
        if (toggle) run(mpv, &.{ "cycle", "mute", null });
    }
    hide_at = c.SDL_GetTicks() + visible_ms;
}

/// mpv's volume, while it is the one used.
pub fn fromMpv(volume: ?f64, mute: ?bool) void {
    if (system) return;
    if (volume) |v| level = v;
    if (mute) |m| muted = m;
}

fn run(mpv: *c.mpv_handle, args: []const [*c]const u8) void {
    _ = c.mpv_command_async(mpv, 0, @constCast(args.ptr));
}

fn encode(value: f64, mute: bool) u16 {
    return @as(u16, @intFromFloat(std.math.clamp(@round(value), 0, 100))) | @as(u16, @intFromBool(mute)) << 8;
}

/// Hands the current level to the worker.
fn apply(io: std.Io) void {
    wanted.store(encode(level, muted), .release);
    // Full: the worker has not woken up yet and will see the new value anyway.
    _ = signal.put(io, &.{0}, 0) catch {};
}

/// Runs `wpctl` for every change, until `deinit`.
fn work(io: std.Io, start: u16) void {
    var current = start;
    while (true) {
        const closed = if (signal.getOneUncancelable(io)) |_| false else |_| true;
        const next = wanted.load(.acquire);
        if (next != current) {
            setSystem(io, current, next);
            current = next;
        }
        if (closed) return;
    }
}

fn setSystem(io: std.Io, old: u16, new: u16) void {
    var buf: [16]u8 = undefined;
    if (old & 0xff != new & 0xff) {
        const value = std.fmt.bufPrint(&buf, "{d:.2}", .{@as(f64, @floatFromInt(new & 0xff)) / 100}) catch unreachable;
        wpctl(io, &.{ "wpctl", "set-volume", sink, value });
    }
    if (old >> 8 != new >> 8) wpctl(io, &.{ "wpctl", "set-mute", sink, if (new >> 8 != 0) "1" else "0" });
}

fn wpctl(io: std.Io, argv: []const []const u8) void {
    var child = std.process.spawn(io, .{ .argv = argv, .stdin = .ignore, .stdout = .ignore }) catch |err| {
        std.log.warn("volume: wpctl: {t}", .{err});
        return;
    };
    const term = child.wait(io) catch |err| {
        std.log.warn("volume: wpctl: {t}", .{err});
        return;
    };
    if (term != .exited or term.exited != 0) std.log.warn("volume: {s} failed", .{argv[1]});
}

const System = struct { level: f64, muted: bool };

fn readSystem(io: std.Io, gpa: std.mem.Allocator) !System {
    const result = try std.process.run(gpa, io, .{
        .argv = &.{ "wpctl", "get-volume", sink },
        .stdout_limit = .limited(256),
        .stderr_limit = .limited(1024),
    });
    defer gpa.free(result.stdout);
    defer gpa.free(result.stderr);
    if (result.term != .exited or result.term.exited != 0) {
        const message = std.mem.trim(u8, result.stderr, " \t\r\n");
        if (message.len > 0) std.log.warn("wpctl: {s}", .{message});
        return error.WpctlFailed;
    }
    return parseSystem(result.stdout) orelse error.UnknownAnswer;
}

/// `Volume: 0.40`, with ` [MUTED]` if muted.
fn parseSystem(out: []const u8) ?System {
    const line = std.mem.trim(u8, out, " \t\r\n");
    if (!std.mem.startsWith(u8, line, "Volume: ")) return null;
    var words = std.mem.tokenizeScalar(u8, line["Volume: ".len..], ' ');
    const value = std.fmt.parseFloat(f64, words.next() orelse return null) catch return null;
    if (!(value >= 0)) return null;
    const rest = words.rest();
    return .{ .level = @min(@round(value * 100), 100), .muted = std.mem.indexOf(u8, rest, "[MUTED]") != null };
}

/// Returns true once when the indicator has to go.
pub fn expired() bool {
    if (hide_at == 0 or c.SDL_GetTicks() < hide_at) return false;
    hide_at = 0;
    return true;
}

/// The size of the indicator, at scale `s`.
pub fn size(s: f32) [2]f32 {
    return .{ 190 * s, 36 * s };
}

/// Where the indicator goes on a screen `width` wide.
pub fn place(width: f32, s: f32) [2]f32 {
    return .{ width - size(s)[0] - 24 * s, 24 * s };
}

pub fn layout(width: f32, s: f32) void {
    if (hide_at == 0) return;
    layoutAt(place(width, s), s);
}

/// The indicator with its top left corner at `at`.
pub fn layoutAt(at: [2]f32, s: f32) void {
    const panel_w, const panel_h = size(s);
    var panel = ui.box(panel_w, panel_h, ui.panel, panel_h / 2);
    panel.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
    panel.layout.childGap = @intFromFloat(10 * s);
    panel.floating.attachTo = c.CLAY_ATTACH_TO_ROOT;
    panel.floating.offset = .{ .x = at[0], .y = at[1] };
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

test parseSystem {
    try std.testing.expectEqual(System{ .level = 40, .muted = false }, parseSystem("Volume: 0.40\n").?);
    try std.testing.expectEqual(System{ .level = 7, .muted = true }, parseSystem("Volume: 0.07 [MUTED]\n").?);
    try std.testing.expectEqual(System{ .level = 100, .muted = false }, parseSystem("Volume: 1.50").?);
    try std.testing.expectEqual(null, parseSystem("Could not connect"));
    try std.testing.expectEqual(null, parseSystem("Volume: nan"));
}

test encode {
    try std.testing.expectEqual(0x141, encode(65, true));
    try std.testing.expectEqual(0, encode(-3, false));
}

test parse {
    try std.testing.expectEqual(65, parse("65\n"));
    try std.testing.expectEqual(null, parse(""));
    try std.testing.expectEqual(null, parse("loud"));
    try std.testing.expectEqual(null, parse("130"));
    try std.testing.expectEqual(null, parse("nan"));
}
