//! Key bindings with a small YAML subset: two sections, `action: [Key, Key]`.
const std = @import("std");
const c = @import("c");

pub const Action = enum { up, down, left, right, select, back, menu, search, fullscreen, play_pause, previous, next, volume_up, volume_down, mute, stats, quit };
const Binding = struct { pad: bool, code: u32, action: Action };

const defaults =
    \\keyboard:
    \\  up: [Up]
    \\  down: [Down]
    \\  left: [Left]
    \\  right: [Right]
    \\  select: [Return, Select]
    \\  back: [Escape, Backspace, AC Back]
    \\  menu: [Application, Menu]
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
    \\  menu: [y]
    \\  search: [x]
    \\  quit: [start]
;

var bindings: [128]Binding = undefined;
var count: usize = 0;

pub fn find(pad: bool, code: u32) ?Action {
    for (bindings[0..count]) |b| {
        if (b.pad == pad and b.code == code) return b.action;
    }
    return null;
}

fn remove(pad: bool, action: ?Action, code: ?u32) void {
    var n: usize = 0;
    for (bindings[0..count]) |b| {
        if (b.pad == pad and (b.action == action or b.code == code)) continue;
        bindings[n] = b;
        n += 1;
    }
    count = n;
}

fn codeFor(pad: bool, name: []const u8) ?u32 {
    var buf: [64]u8 = undefined;
    const z = std.fmt.bufPrintZ(&buf, "{s}", .{name}) catch return null;
    if (pad) {
        const button = c.SDL_GetGamepadButtonFromString(z.ptr);
        return if (button < 0) null else @intCast(button);
    }
    const key = c.SDL_GetKeyFromName(z.ptr);
    return if (key == 0) null else key;
}

/// Later calls override earlier bindings per action.
pub fn parse(text: []const u8) void {
    var pad = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var number: usize = 0;
    while (lines.next()) |raw| {
        number += 1;
        const end = std.mem.indexOf(u8, raw, " #") orelse raw.len;
        const line = std.mem.trim(u8, raw[0..end], " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (std.mem.eql(u8, line, "keyboard:")) {
            pad = false;
        } else if (std.mem.eql(u8, line, "gamepad:")) {
            pad = true;
        } else {
            const colon = std.mem.indexOfScalar(u8, line, ':') orelse {
                std.log.warn("keys line {d}: missing ':'", .{number});
                continue;
            };
            const action = std.meta.stringToEnum(Action, line[0..colon]) orelse {
                std.log.warn("keys line {d}: unknown action", .{number});
                continue;
            };
            remove(pad, action, null);
            var names = std.mem.splitScalar(u8, std.mem.trim(u8, line[colon + 1 ..], " []"), ',');
            while (names.next()) |item| {
                const name = std.mem.trim(u8, item, " \"'");
                if (name.len == 0) continue;
                const code = codeFor(pad, name) orelse {
                    std.log.warn("keys line {d}: unknown key '{s}'", .{ number, name });
                    continue;
                };
                remove(pad, null, code);
                if (count == bindings.len) return;
                bindings[count] = .{ .pad = pad, .code = code, .action = action };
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
