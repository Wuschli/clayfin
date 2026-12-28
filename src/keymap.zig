// SPDX-License-Identifier: GPL-3.0-or-later
//! Key bindings with a small YAML subset: sections with `action: [Key, Key]`.
//! Keys have SDL names. Those SDL does not know are bound by the code of the
//! system: `KEY_SEARCH` as in Linux, or `raw 217` everywhere. `hold Key` is
//! the key held down for `hold_ms`; a key may have one action for each.
//! The section `apps` belongs to deploy/session.sh and is skipped here.
const std = @import("std");
const c = @import("c");

pub const Action = enum { up, down, left, right, select, back, menu, search, fullscreen, play_pause, previous, next, volume_up, volume_down, mute, stats, quit, quit_menu };
const Key = struct {
    /// `raw` is the code of the system, the others belong to SDL.
    kind: enum { key, raw, button },
    code: u32,
};
const Binding = struct { key: Key, hold: bool, action: Action };

/// How long a key has to be held for its `hold` binding.
pub const hold_ms = 500;

/// What a key does when tapped and when held.
pub const Found = struct {
    tap: ?Action = null,
    hold: ?Action = null,

    pub fn any(self: Found) bool {
        return self.tap != null or self.hold != null;
    }
};

const defaults =
    \\keyboard:
    \\  up: [Up]
    \\  down: [Down]
    \\  left: [Left]
    \\  right: [Right]
    \\  select: [Return, Select]
    \\  back: [Escape, Backspace, AC Back]
    \\  menu: [Application, Menu, hold Return, hold Select]
    \\  search: [S, AC Search]
    \\  fullscreen: [F]
    \\  play_pause: [Space, MediaPlayPause]
    \\  previous: [MediaTrackPrevious]
    \\  next: [MediaTrackNext]
    \\  volume_up: [VolumeUp]
    \\  volume_down: [VolumeDown]
    \\  mute: [Mute]
    \\  stats: [I]
    \\  quit: [Q]
    \\gamepad:
    \\  up: [dpup]
    \\  down: [dpdown]
    \\  left: [dpleft]
    \\  right: [dpright]
    \\  select: [a]
    \\  back: [b]
    \\  menu: [y, hold a]
    \\  search: [x]
    \\  quit_menu: [guide]
;

var bindings: [128]Binding = undefined;
var count: usize = 0;

fn find(key: Key) Found {
    var found: Found = .{};
    for (bindings[0..count]) |b| {
        if (!std.meta.eql(b.key, key)) continue;
        if (b.hold) found.hold = b.action else found.tap = b.action;
    }
    return found;
}

pub fn findButton(button: u8) Found {
    return find(.{ .kind = .button, .code = button });
}

/// The code of the system comes first, because it is more specific.
pub fn findKey(event: c.SDL_KeyboardEvent) Found {
    const raw = find(.{ .kind = .raw, .code = event.raw });
    const key = find(.{ .kind = .key, .code = event.key });
    return .{ .tap = raw.tap orelse key.tap, .hold = raw.hold orelse key.hold };
}

/// Tells the user how to bind a key that does nothing yet.
pub fn logUnbound(event: c.SDL_KeyboardEvent) void {
    const name = std.mem.span(c.SDL_GetKeyName(event.key));
    if (name.len > 0) return std.log.info("no action for key '{s}'", .{name});
    for (linux_keys) |key| {
        if (key.code + linuxOffset() == event.raw) return std.log.info("no action for key '{s}' (raw {d})", .{ key.name, event.raw });
    }
    std.log.info("no action for key 'raw {d}'", .{event.raw});
}

const LinuxKey = struct { name: []const u8, code: u32 };
/// Empty on other systems.
const linux_keys = blk: {
    @setEvalBranchQuota(10_000_000);
    var keys: []const LinuxKey = &.{};
    for (@typeInfo(c).@"struct".decls) |decl| {
        if (!std.mem.startsWith(u8, decl.name, "KEY_")) continue;
        if (std.mem.eql(u8, decl.name, "KEY_MAX") or std.mem.eql(u8, decl.name, "KEY_CNT")) continue;
        keys = keys ++ .{LinuxKey{ .name = decl.name, .code = @field(c, decl.name) }};
    }
    break :blk keys;
};

/// The buttons of controllers, for apps; Clayfin's own come from SDL.
const linux_buttons = blk: {
    @setEvalBranchQuota(10_000_000);
    var keys: []const LinuxKey = &.{};
    for (@typeInfo(c).@"struct".decls) |decl| {
        if (!std.mem.startsWith(u8, decl.name, "BTN_")) continue;
        keys = keys ++ .{LinuxKey{ .name = decl.name, .code = @field(c, decl.name) }};
    }
    break :blk keys;
};

/// The code of a Linux key name such as `KEY_SELECT`, or of a button such as
/// `BTN_SOUTH`, as evdev counts.
pub fn linuxCode(name: []const u8) ?u32 {
    for (linux_keys) |key| {
        if (std.mem.eql(u8, key.name, name)) return key.code;
    }
    for (linux_buttons) |key| {
        if (std.mem.eql(u8, key.name, name)) return key.code;
    }
    return null;
}

/// The Linux name of a key code, the first one if it has several.
pub fn linuxName(code: u32) ?[]const u8 {
    for (linux_keys) |key| {
        if (key.code == code) return key.name;
    }
    return null;
}

/// X11 counts differently.
fn linuxOffset() u32 {
    const driver = c.SDL_GetCurrentVideoDriver() orelse return 0;
    return if (std.mem.eql(u8, std.mem.span(driver), "x11")) 8 else 0;
}

/// All bindings of an action in this section.
fn removeAction(pad: bool, action: Action) void {
    var n: usize = 0;
    for (bindings[0..count]) |b| {
        if ((b.key.kind == .button) == pad and b.action == action) continue;
        bindings[n] = b;
        n += 1;
    }
    count = n;
}

fn removeKey(key: Key, hold: bool) void {
    for (bindings[0..count], 0..) |b, i| {
        if (!std.meta.eql(b.key, key) or b.hold != hold) continue;
        count -= 1;
        bindings[i] = bindings[count];
        return;
    }
}

fn keyFor(pad: bool, name: []const u8) ?Key {
    var buf: [64]u8 = undefined;
    const z = std.fmt.bufPrintZ(&buf, "{s}", .{name}) catch return null;
    if (pad) {
        const button = c.SDL_GetGamepadButtonFromString(z.ptr);
        return if (button < 0) null else .{ .kind = .button, .code = @intCast(button) };
    }
    if (std.mem.startsWith(u8, name, "raw ")) {
        const raw = std.fmt.parseInt(u16, std.mem.trim(u8, name[4..], " "), 0) catch return null;
        return if (raw == 0) null else .{ .kind = .raw, .code = raw };
    }
    for (linux_keys) |key| {
        if (std.mem.eql(u8, key.name, name)) return .{ .kind = .raw, .code = key.code + linuxOffset() };
    }
    const key = c.SDL_GetKeyFromName(z.ptr);
    return if (key == 0) null else .{ .kind = .key, .code = key };
}

/// Later calls override earlier bindings per action.
pub fn parse(text: []const u8) void {
    var pad = false;
    var skip = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var number: usize = 0;
    while (lines.next()) |raw| {
        number += 1;
        const end = std.mem.indexOf(u8, raw, " #") orelse raw.len;
        const line = std.mem.trim(u8, raw[0..end], " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const indented = raw[0] == ' ' or raw[0] == '\t';
        if (std.mem.eql(u8, line, "keyboard:")) {
            pad = false;
            skip = false;
        } else if (std.mem.eql(u8, line, "gamepad:")) {
            pad = true;
            skip = false;
        } else if (!indented and std.mem.eql(u8, line, "apps:")) {
            skip = true;
        } else if (skip and indented) {
            continue;
        } else {
            const colon = std.mem.indexOfScalar(u8, line, ':') orelse {
                std.log.warn("keys line {d}: missing ':'", .{number});
                continue;
            };
            const action = std.meta.stringToEnum(Action, line[0..colon]) orelse {
                std.log.warn("keys line {d}: unknown action", .{number});
                continue;
            };
            removeAction(pad, action);
            var names = std.mem.splitScalar(u8, std.mem.trim(u8, line[colon + 1 ..], " []"), ',');
            while (names.next()) |item| {
                var name = std.mem.trim(u8, item, " \"'");
                if (name.len == 0) continue;
                const hold = std.mem.startsWith(u8, name, "hold ");
                if (hold) name = std.mem.trim(u8, name["hold ".len..], " ");
                const key = keyFor(pad, name) orelse {
                    std.log.warn("keys line {d}: unknown key '{s}'", .{ number, name });
                    continue;
                };
                removeKey(key, hold);
                if (count == bindings.len) return;
                bindings[count] = .{ .key = key, .hold = hold, .action = action };
                count += 1;
            }
        }
    }
}

pub fn load(io: std.Io, gpa: std.mem.Allocator, path: []const u8) void {
    parse(defaults);
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(64 * 1024)) catch |err| {
        if (err != error.FileNotFound) std.log.warn("{s}: {t}", .{ path, err });
        return;
    };
    defer gpa.free(text);
    parse(text);
}
