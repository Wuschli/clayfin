// SPDX-License-Identifier: GPL-3.0-or-later
//! `clayfin --key-proxy MAP`, run by deploy/session.sh while an app runs. It takes
//! the keyboards (also the remote) for itself and passes their events on
//! through a virtual keyboard each (uinput), with key codes changed as MAP
//! says: "353=28 172=0", evdev codes, 0 for nothing. A browser only reacts to
//! keys it knows by their code (it ignores the remote's OK, KEY_SELECT), so a
//! keymap (XKB) cannot do this.
//! On stdout it writes the keys as they were pressed, in the form of evtest,
//! for the script's key watcher. Keyboards that come back (a remote waking up)
//! are taken over again. Without access to /dev/uinput it only reports keys.
//! With `--no-mouse` it also takes the mice, touchpads and wheels (the remote's
//! air mouse as well) and passes on only their keys, so the app gets no pointer
//! and nothing scrolls.
//! Game controllers stay with the app; their buttons are only reported. With
//! `--pad-keys` they are taken too and become a keyboard: the D-pad and the left
//! stick are the arrow keys, the buttons as in `pad_keys`, changed by MAP.
const std = @import("std");
const linux = std.os.linux;
const stick = @import("stick.zig");
const IOCTL = linux.IOCTL;

const EV_SYN = 0;
const EV_KEY = 1;
const EV_REL = 2;
const EV_ABS = 3;
const KEY_CNT = 0x300;
const REL_CNT = 0x10;
const REL_X = 0;
const REL_Y = 1;
const REL_HWHEEL = 6;
const REL_WHEEL = 8;
const REL_WHEEL_HI_RES = 11;
const REL_HWHEEL_HI_RES = 12;
const ABS_X = 0;
const ABS_Y = 1;
const ABS_HAT0X = 0x10;
const ABS_HAT0Y = 0x11;
const BTN_LEFT = 0x110;
const BTN_TOUCH = 0x14a;
const KEY_HOMEPAGE = 172;
const KEY_RECORD = 167;
const BTN_MODE = 0x13c;
/// The buttons of a controller from 0x130 on, as evtest names them.
const pad_buttons = [_][]const u8{
    "BTN_SOUTH", "BTN_EAST", "BTN_C",      "BTN_NORTH", "BTN_WEST", "BTN_Z",      "BTN_TL",     "BTN_TR",
    "BTN_TL2",   "BTN_TR2",  "BTN_SELECT", "BTN_START", "BTN_MODE", "BTN_THUMBL", "BTN_THUMBR",
};
/// The keys of a controller with `--pad-keys`: A is Enter, B Escape, Start
/// play/pause, LB and RB rewind and fast forward; a D-pad made of buttons
/// (BTN_DPAD_UP, ...) the arrow keys. Other buttons do nothing.
const pad_keys = "304=28 305=1 315=164 310=168 311=208 544=103 545=108 546=105 547=106";
/// Up, down, left, right.
const arrow_keys = [4]u16{ 103, 108, 105, 106 };

const InputEvent = extern struct {
    sec: isize,
    usec: isize,
    type: u16,
    code: u16,
    value: i32,
};

const AbsInfo = extern struct { value: i32, minimum: i32, maximum: i32, fuzz: i32, flat: i32, resolution: i32 };
const InputId = extern struct { bustype: u16, vendor: u16, product: u16, version: u16 };
const UinputSetup = extern struct {
    id: InputId,
    name: [80]u8,
    ff_effects_max: u32,
};

const UI_DEV_CREATE = IOCTL.IO('U', 1);
const UI_DEV_SETUP = IOCTL.IOW('U', 3, UinputSetup);
const UI_SET_EVBIT = IOCTL.IOW('U', 100, c_int);
const UI_SET_KEYBIT = IOCTL.IOW('U', 101, c_int);
const UI_SET_RELBIT = IOCTL.IOW('U', 102, c_int);
const EVIOCGID = IOCTL.IOR('E', 0x02, InputId);
const EVIOCGNAME = IOCTL.IOR('E', 0x06, [80]u8);
const EVIOCGRAB = IOCTL.IOW('E', 0x90, c_int);
fn EVIOCGABS(axis: u8) u32 {
    return IOCTL.IOR('E', 0x40 + axis, AbsInfo);
}
fn EVIOCGBIT(ev: u8) u32 {
    return IOCTL.IOR('E', 0x20 + ev, [KEY_CNT / 8]u8);
}

/// The code each key sends instead, for all codes.
pub const Map = [KEY_CNT]u16;

/// Every key as itself, then the "from=to" pairs in `texts`, separated by
/// spaces; later ones win.
pub fn parseMap(texts: []const []const u8) Map {
    var map: Map = undefined;
    for (&map, 0..) |*to, from| to.* = @intCast(from);
    for (texts) |text| applyMap(&map, text);
    return map;
}

fn applyMap(map: *Map, text: []const u8) void {
    var pairs = std.mem.tokenizeAny(u8, text, " \t\n");
    while (pairs.next()) |pair| {
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        const from = std.fmt.parseInt(u16, pair[0..eq], 10) catch continue;
        const to = std.fmt.parseInt(u16, pair[eq + 1 ..], 10) catch continue;
        if (from >= KEY_CNT or to >= KEY_CNT) {
            std.log.warn("key-proxy: key code out of range in '{s}'", .{pair});
            continue;
        }
        map[from] = to;
    }
}

const by_id = "/dev/input/by-id";
const max_devices = 16;

/// The name of the virtual keyboards, which are not taken over themselves.
const label = "Clayfin keys";

/// Buttons and touches of mice, touchpads and touch screens, which only pass
/// on when the app has the mouse.
fn pointerKey(code: u16) bool {
    return (code >= 0x110 and code < 0x118) or (code >= 0x140 and code < 0x150);
}

const Device = struct {
    /// The name in /dev/input ("event5"), to notice when it is back.
    name: [32]u8 = undefined,
    name_len: usize = 0,
    fd: i32,
    /// The virtual keyboard, or -1.
    out: i32 = -1,
    /// A game controller: only watched, or with `out` passed on as keys.
    pad: bool = false,
    axes: Axes = .{},

    fn nodeName(d: *const Device) []const u8 {
        return d.name[0..d.name_len];
    }
};

/// The D-pad and left stick of a controller as arrow keys.
const Axes = struct {
    /// Each -1, 0 or 1.
    hat_x: i32 = 0,
    hat_y: i32 = 0,
    /// Within +-32767, whatever the controller's range is.
    x: i32 = 0,
    y: i32 = 0,
    x_range: AbsInfo = std.mem.zeroes(AbsInfo),
    y_range: AbsInfo = std.mem.zeroes(AbsInfo),
    direction: @TypeOf(stick.towards(0, 0, null)) = null,
    /// The arrow keys that are down, in the order of `arrow_keys`.
    down: [4]bool = @splat(false),

    fn moved(a: *Axes, axis: u16, value: i32) void {
        switch (axis) {
            ABS_X => a.x = scaled(value, a.x_range),
            ABS_Y => a.y = scaled(value, a.y_range),
            ABS_HAT0X => a.hat_x = value,
            ABS_HAT0Y => a.hat_y = value,
            else => {},
        }
    }

    /// The arrow keys to be down now. To be asked when all axes are up to date,
    /// see stick.zig.
    fn arrows(a: *Axes) [4]bool {
        a.direction = stick.towards(a.x, a.y, a.direction);
        const d = a.direction;
        return .{ a.hat_y < 0 or d == .up, a.hat_y > 0 or d == .down, a.hat_x < 0 or d == .left, a.hat_x > 0 or d == .right };
    }

    fn scaled(value: i32, range: AbsInfo) i32 {
        const min: i64 = range.minimum;
        const span = @as(i64, range.maximum) - min;
        if (span <= 0) return 0;
        const at = std.math.clamp(@as(i64, value) - min, 0, span);
        return @intCast(@divTrunc(at * 65534, span) - 32767);
    }
};

/// The key a controller's button is with `--pad-keys`, or null: only buttons the
/// map changes are keys.
fn padKey(map: *const Map, code: u16) ?u16 {
    if (code >= KEY_CNT or map[code] == 0 or map[code] == code) return null;
    return map[code];
}

pub const KeyName = *const fn (code: u32) ?[]const u8;

/// Devices in /dev/input that are not used, by name and inode, so that a scan
/// does not open them again: closing one takes 10 to 50 ms (the kernel waits
/// for RCU), and keys wait meanwhile. With 20 devices, a release of Back came
/// half a second late and counted as held.
const Skipped = struct {
    entries: [64]Entry = undefined,
    len: usize = 0,

    const Entry = struct { name: [32]u8, name_len: usize, ino: u64 };

    fn has(s: *const Skipped, name: []const u8, ino: u64) bool {
        for (s.entries[0..s.len]) |*e| {
            if (e.ino == ino and std.mem.eql(u8, e.name[0..e.name_len], name)) return true;
        }
        return false;
    }

    /// Replaces an entry of the same name (a node made again for another device).
    fn add(s: *Skipped, name: []const u8, ino: u64) void {
        if (name.len > 32) return;
        const slot = for (s.entries[0..s.len]) |*e| {
            if (std.mem.eql(u8, e.name[0..e.name_len], name)) break e;
        } else blk: {
            if (s.len == s.entries.len) return;
            s.len += 1;
            break :blk &s.entries[s.len - 1];
        };
        slot.* = .{ .name = undefined, .name_len = name.len, .ino = ino };
        @memcpy(slot.name[0..name.len], name);
    }
};

/// The inode of a device node, or null.
fn inode(path: [*:0]const u8) ?u64 {
    var st: linux.Statx = undefined;
    if (linux.errno(linux.statx(linux.AT.FDCWD, path, 0, .{ .INO = true }, &st)) != .SUCCESS) return null;
    if (!st.mask.INO) return null;
    return st.ino;
}

/// Without `mouse`, the app gets no pointer input; with `pads_as_keys`, it gets
/// controllers as keyboards.
pub fn run(io: std.Io, map_text: []const u8, mouse: bool, pads_as_keys: bool, key_name: KeyName) u8 {
    const map = parseMap(&.{ if (pads_as_keys) pad_keys else "", map_text });
    var devices: [max_devices]Device = undefined;
    var count: usize = 0;
    var out_buf: [512]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &out_buf);
    var uinput_ok = true;
    var skipped: Skipped = .{};

    // A moving mouse sends hundreds of events a second: not a scan for each.
    var next_scan: i64 = 0;
    while (true) {
        const now = monotonicMs();
        if (now >= next_scan) {
            scan(io, &devices, &count, &map, mouse, pads_as_keys, &uinput_ok, &skipped);
            next_scan = now + 2000;
        }
        var fds: [max_devices]linux.pollfd = undefined;
        for (devices[0..count], 0..) |d, i| fds[i] = .{ .fd = d.fd, .events = linux.POLL.IN, .revents = 0 };
        // New keyboards are looked for every two seconds.
        const r = linux.poll(&fds, count, 2000);
        if (linux.errno(r) != .SUCCESS) continue;
        var i: usize = count;
        while (i > 0) {
            i -= 1;
            if (fds[i].revents == 0) continue;
            if (!forward(&devices[i], &map, mouse, key_name, &stdout.interface)) {
                std.log.info("key-proxy: {s} is gone", .{devices[i].nodeName()});
                close(&devices[i]);
                count -= 1;
                devices[i] = devices[count];
            }
        }
        stdout.interface.flush() catch return 0; // the watcher is gone
    }
}

fn monotonicMs() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1000 + @divTrunc(ts.nsec, 1_000_000);
}

/// Takes over keyboards not seen yet, and without `mouse` also pointers, and
/// watches game controllers or takes them over too.
fn scan(io: std.Io, devices: *[max_devices]Device, count: *usize, map: *const Map, mouse: bool, pads_as_keys: bool, uinput_ok: *bool, skipped: *Skipped) void {
    scanDir(io, by_id, devices, count, map, mouse, pads_as_keys, uinput_ok, skipped);
    // Pointers are not always in by-id (a touchpad), and not always called so;
    // controllers are not with Bluetooth.
    scanDir(io, "/dev/input", devices, count, map, mouse, pads_as_keys, uinput_ok, skipped);
}

/// In `by_id` the keyboards, in /dev/input the pointers and controllers.
fn scanDir(io: std.Io, dir_path: []const u8, devices: *[max_devices]Device, count: *usize, map: *const Map, mouse: bool, pads_as_keys: bool, uinput_ok: *bool, skipped: *Skipped) void {
    const keyboards = std.mem.eql(u8, dir_path, by_id);
    var dir = std.Io.Dir.openDirAbsolute(io, dir_path, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    entries: while (it.next(io) catch null) |entry| {
        if (count.* == max_devices) return;
        // The device node a by-id link points to, as "event5".
        var link_buf: [64]u8 = undefined;
        const node = if (keyboards) blk: {
            if (!std.mem.endsWith(u8, entry.name, "-event-kbd")) continue;
            const target = dir.readLink(io, entry.name, &link_buf) catch continue;
            break :blk std.fs.path.basename(link_buf[0..target]);
        } else entry.name;
        if (!std.mem.startsWith(u8, node, "event") or node.len > 31) continue;
        for (devices[0..count.*]) |*d| {
            if (std.mem.eql(u8, d.nodeName(), node)) continue :entries;
        }
        var path_buf: [64]u8 = undefined;
        const path = std.fmt.bufPrintZ(&path_buf, "/dev/input/{s}", .{node}) catch continue;
        const ino = if (keyboards) null else inode(path);
        if (ino) |i| if (skipped.has(node, i)) continue;
        const fd = linux.open(path, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true }, 0);
        if (linux.errno(fd) != .SUCCESS) continue;
        var d: Device = .{ .fd = @intCast(fd) };
        @memcpy(d.name[0..node.len], node);
        d.name_len = node.len;
        // Pointers that are keyboards too came already from by-id.
        d.pad = !keyboards and gamepad(d.fd);
        if (!keyboards and !d.pad and (mouse or own(d.fd) or !pointer(d.fd))) {
            _ = linux.close(d.fd);
            if (ino) |i| skipped.add(node, i);
            continue;
        }
        if (d.pad) {
            if (pads_as_keys and uinput_ok.*) takePad(&d, map);
            std.log.info("key-proxy: {s} (controller, {s})", .{ node, if (d.out >= 0) "as keys" else "only watched" });
            devices[count.*] = d;
            count.* += 1;
            continue;
        }
        if (uinput_ok.*) {
            d.out = mirror(d.fd, map, mouse) catch |err| switch (err) {
                error.NothingLeft => -1,
                else => blk: {
                    std.log.warn("key-proxy: no virtual keyboard ({t}), keys stay as they are", .{err});
                    uinput_ok.* = false;
                    break :blk -1;
                },
            };
        }
        // A keyboard is only taken when it can be passed on, a pointer always.
        if ((d.out >= 0 or !keyboards) and linux.errno(linux.ioctl(d.fd, EVIOCGRAB, 1)) != .SUCCESS) {
            std.log.warn("key-proxy: {s}: cannot take it over", .{entry.name});
            if (d.out >= 0) _ = linux.close(d.out);
            d.out = -1;
        }
        std.log.info("key-proxy: {s} ({s}){s}", .{ entry.name, node, if (!keyboards) " (pointer, no mouse)" else if (d.out >= 0) "" else " (only watched)" });
        devices[count.*] = d;
        count.* += 1;
    }
}

/// Takes a controller over as a keyboard. If that fails, the app keeps it.
fn takePad(d: *Device, map: *const Map) void {
    const out = padKeyboard(d.fd, map) catch |err| {
        std.log.warn("key-proxy: no virtual keyboard for a controller ({t})", .{err});
        return;
    };
    if (linux.errno(linux.ioctl(d.fd, EVIOCGRAB, 1)) != .SUCCESS) {
        std.log.warn("key-proxy: {s}: cannot take it over", .{d.nodeName()});
        _ = linux.close(out);
        return;
    }
    // Without a range, a stick stays in the middle.
    _ = linux.ioctl(d.fd, EVIOCGABS(ABS_X), @intFromPtr(&d.axes.x_range));
    _ = linux.ioctl(d.fd, EVIOCGABS(ABS_Y), @intFromPtr(&d.axes.y_range));
    d.out = out;
}

/// Whether the device is one of the proxy's virtual keyboards.
fn own(fd: i32) bool {
    var name: [80]u8 = @splat(0);
    if (linux.errno(linux.ioctl(fd, EVIOCGNAME, @intFromPtr(&name))) != .SUCCESS) return false;
    return std.mem.eql(u8, std.mem.sliceTo(&name, 0), label);
}

/// Whether the device is a game controller with a guide button.
fn gamepad(fd: i32) bool {
    var keys: [KEY_CNT / 8]u8 = @splat(0);
    _ = linux.ioctl(fd, EVIOCGBIT(EV_KEY), @intFromPtr(&keys));
    return isGamepad(&keys);
}

fn isGamepad(keys: []const u8) bool {
    for ([_]usize{ 0x130, BTN_MODE }) |code| {
        if (keys[code / 8] >> @intCast(code % 8) & 1 == 0) return false;
    }
    return true;
}

/// The name a controller's button is reported with, null for other keys. Some
/// send their guide button as KEY_HOMEPAGE, which on a remote ends the app at once.
fn padButton(code: u16) ?[]const u8 {
    if (code == KEY_HOMEPAGE) return "BTN_MODE";
    if (code == KEY_RECORD) return "KEY_RECORD"; // the share button of an Xbox controller
    if (code < 0x130 or code - 0x130 >= pad_buttons.len) return null;
    return pad_buttons[code - 0x130];
}

/// Whether the device moves a pointer or scrolls: a mouse, touchpad or touch
/// screen, or a wheel on its own (the tilt wheel of a mouse can be part of its
/// receiver's media keys).
fn pointer(fd: i32) bool {
    var rels: [KEY_CNT / 8]u8 = @splat(0);
    _ = linux.ioctl(fd, EVIOCGBIT(EV_REL), @intFromPtr(&rels));
    var abs: [KEY_CNT / 8]u8 = @splat(0);
    _ = linux.ioctl(fd, EVIOCGBIT(EV_ABS), @intFromPtr(&abs));
    var keys: [KEY_CNT / 8]u8 = @splat(0);
    _ = linux.ioctl(fd, EVIOCGBIT(EV_KEY), @intFromPtr(&keys));
    return isPointer(&rels, &abs, &keys);
}

fn isPointer(rels: []const u8, abs: []const u8, keys: []const u8) bool {
    const has = struct {
        fn f(bits: []const u8, code: usize) bool {
            return bits[code / 8] >> @intCast(code % 8) & 1 != 0;
        }
    }.f;
    for ([_]usize{ REL_X, REL_Y, REL_HWHEEL, REL_WHEEL, REL_WHEEL_HI_RES, REL_HWHEEL_HI_RES }) |code| {
        if (has(rels, code)) return true;
    }
    return has(abs, ABS_X) and (has(keys, BTN_TOUCH) or has(keys, BTN_LEFT));
}

/// A virtual keyboard with the keys and wheels of `fd`, and the keys they
/// become; without `mouse` no buttons or wheels of a pointer. NothingLeft if
/// that leaves no key.
fn mirror(fd: i32, map: *const Map, mouse: bool) !i32 {
    var keys: [KEY_CNT / 8]u8 = @splat(0);
    _ = linux.ioctl(fd, EVIOCGBIT(EV_KEY), @intFromPtr(&keys));
    var rels: [KEY_CNT / 8]u8 = @splat(0);
    if (mouse) _ = linux.ioctl(fd, EVIOCGBIT(EV_REL), @intFromPtr(&rels));
    var any_key = false;
    for (0..KEY_CNT) |code| {
        if (keys[code / 8] >> @intCast(code % 8) & 1 == 0) continue;
        if (!mouse and pointerKey(@intCast(code))) {
            keys[code / 8] &= ~(@as(u8, 1) << @intCast(code % 8));
        } else any_key = true;
    }
    if (!any_key) return error.NothingLeft;

    const out = try openUinput();
    errdefer _ = linux.close(out);

    for (0..KEY_CNT) |code| {
        if (keys[code / 8] >> @intCast(code % 8) & 1 == 0) continue;
        try check(linux.ioctl(out, UI_SET_KEYBIT, code));
        if (map[code] != 0) try check(linux.ioctl(out, UI_SET_KEYBIT, map[code]));
    }
    var any_rel = false;
    for (0..REL_CNT) |code| {
        if (rels[code / 8] >> @intCast(code % 8) & 1 == 0) continue;
        if (!any_rel) try check(linux.ioctl(out, UI_SET_EVBIT, EV_REL));
        any_rel = true;
        try check(linux.ioctl(out, UI_SET_RELBIT, code));
    }
    try create(out, fd);
    return out;
}

/// A virtual keyboard with the arrow keys and the keys of the controller `fd`'s
/// buttons.
fn padKeyboard(fd: i32, map: *const Map) !i32 {
    var keys: [KEY_CNT / 8]u8 = @splat(0);
    _ = linux.ioctl(fd, EVIOCGBIT(EV_KEY), @intFromPtr(&keys));
    const out = try openUinput();
    errdefer _ = linux.close(out);
    for (arrow_keys) |key| try check(linux.ioctl(out, UI_SET_KEYBIT, key));
    for (0..KEY_CNT) |code| {
        if (keys[code / 8] >> @intCast(code % 8) & 1 == 0) continue;
        if (padKey(map, @intCast(code))) |key| try check(linux.ioctl(out, UI_SET_KEYBIT, key));
    }
    try create(out, fd);
    return out;
}

/// A new virtual device that has keys.
fn openUinput() !i32 {
    const rc = linux.open("/dev/uinput", .{ .ACCMODE = .WRONLY, .NONBLOCK = true, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return error.NoUinput;
    const out: i32 = @intCast(rc);
    errdefer _ = linux.close(out);
    try check(linux.ioctl(out, UI_SET_EVBIT, EV_KEY));
    return out;
}

/// Makes the virtual device `out` appear, with the ids of `fd`.
fn create(out: i32, fd: i32) !void {
    var setup: UinputSetup = .{
        .id = .{ .bustype = 0x06, .vendor = 0, .product = 0, .version = 1 }, // BUS_VIRTUAL
        .name = @splat(0),
        .ff_effects_max = 0,
    };
    var id: InputId = undefined;
    if (linux.errno(linux.ioctl(fd, EVIOCGID, @intFromPtr(&id))) == .SUCCESS) setup.id = id;
    @memcpy(setup.name[0..label.len], label);
    try check(linux.ioctl(out, UI_DEV_SETUP, @intFromPtr(&setup)));
    try check(linux.ioctl(out, UI_DEV_CREATE, 0));
}

fn check(rc: usize) !void {
    if (linux.errno(rc) != .SUCCESS) return error.Uinput;
}

/// Passes on what `d` has. False when it is gone.
fn forward(d: *Device, map: *const Map, mouse: bool, key_name: KeyName, w: *std.Io.Writer) bool {
    var events: [64]InputEvent = undefined;
    while (true) {
        const r = linux.read(d.fd, @ptrCast(&events), @sizeOf(@TypeOf(events)));
        switch (linux.errno(r)) {
            .SUCCESS => {},
            .AGAIN => return true,
            .INTR => continue,
            else => return false,
        }
        if (r == 0) return false;
        const got = events[0 .. r / @sizeOf(InputEvent)];
        if (d.pad) {
            for (got) |e| if (e.type == EV_KEY) if (padButton(e.code)) |name| {
                w.print("Event: type 1 (EV_KEY), code {d} ({s}), value {d}\n", .{ e.code, name, e.value }) catch {};
            };
            if (d.out >= 0) for (got) |e| padEvent(d, map, e);
            continue;
        }
        // Whether the movement or a button of a pointer was left out.
        var dropped = false;
        for (got) |*e| {
            if (e.type == EV_KEY) {
                if (!mouse and pointerKey(e.code)) {
                    e.type = 0xffff;
                    dropped = true;
                    continue;
                }
                if (e.code < KEY_CNT) {
                    if (key_name(e.code)) |name| {
                        w.print("Event: type 1 (EV_KEY), code {d} ({s}), value {d}\n", .{ e.code, name, e.value }) catch {};
                    }
                    e.code = map[e.code];
                }
                // 0: the key does nothing in the app.
                if (e.code == 0) e.type = 0xffff;
            } else if (e.type != EV_SYN and !(e.type == EV_REL and mouse)) {
                dropped = dropped or e.type == EV_REL;
                e.type = 0xffff;
            }
        }
        if (d.out < 0) continue;
        // Of the movement of a pointer only the syncs are left.
        var any = !dropped;
        for (got) |e| any = any or (e.type != 0xffff and e.type != EV_SYN);
        if (!any) continue;
        for (got) |e| {
            if (e.type == 0xffff) continue;
            _ = linux.write(d.out, @ptrCast(&e), @sizeOf(InputEvent));
        }
    }
}

/// Passes on an event of a controller as keys.
fn padEvent(d: *Device, map: *const Map, e: InputEvent) void {
    switch (e.type) {
        EV_KEY => if (padKey(map, e.code)) |key| send(d.out, EV_KEY, key, e.value),
        EV_ABS => d.axes.moved(e.code, e.value),
        EV_SYN => {
            const down = d.axes.arrows();
            for (arrow_keys, down, &d.axes.down) |key, now, *before| {
                if (now != before.*) send(d.out, EV_KEY, key, @intFromBool(now));
                before.* = now;
            }
            send(d.out, EV_SYN, 0, 0); // the kernel drops it if nothing changed
        },
        else => {},
    }
}

/// The kernel sets the time.
fn send(out: i32, kind: u16, code: u16, value: i32) void {
    const e: InputEvent = .{ .sec = 0, .usec = 0, .type = kind, .code = code, .value = value };
    _ = linux.write(out, @ptrCast(&e), @sizeOf(InputEvent));
}

fn close(d: *Device) void {
    if (d.out >= 0) _ = linux.close(d.out);
    _ = linux.close(d.fd);
}

test Skipped {
    var s: Skipped = .{};
    s.add("event5", 10);
    s.add("event6", 11);
    try std.testing.expect(s.has("event5", 10));
    try std.testing.expect(!s.has("event5", 12));
    try std.testing.expect(!s.has("event7", 10));
    s.add("event5", 12); // made again for another device
    try std.testing.expect(s.has("event5", 12));
    try std.testing.expect(!s.has("event5", 10));
    try std.testing.expectEqual(2, s.len);
}

test parseMap {
    const map = parseMap(&.{ "353=28 158=1 x=3", "172=0 99999=1 158=14" });
    try std.testing.expectEqual(28, map[353]);
    try std.testing.expectEqual(14, map[158]);
    try std.testing.expectEqual(0, map[172]);
    try std.testing.expectEqual(103, map[103]);
}

test padKey {
    const map = parseMap(&.{ pad_keys, "172=0 307=57 305=0" });
    try std.testing.expectEqual(28, padKey(&map, 0x130)); // A
    try std.testing.expectEqual(57, padKey(&map, 0x133)); // set by the app
    try std.testing.expectEqual(null, padKey(&map, 0x131)); // unset by the app
    try std.testing.expectEqual(null, padKey(&map, BTN_MODE));
    try std.testing.expectEqual(null, padKey(&map, KEY_RECORD));
    try std.testing.expectEqual(null, padKey(&map, KEY_HOMEPAGE));
}

test Axes {
    const expect = std.testing.expectEqual;
    // Bluetooth: 0 to 65535, USB: -32768 to 32767.
    var bt = std.mem.zeroes(AbsInfo);
    bt.maximum = 65535;
    var usb = std.mem.zeroes(AbsInfo);
    usb.minimum = -32768;
    usb.maximum = 32767;
    try expect(-32767, Axes.scaled(0, bt));
    try expect(32767, Axes.scaled(65535, bt));
    try expect(-32767, Axes.scaled(-32768, usb));
    try std.testing.expect(@abs(Axes.scaled(32768, bt)) < 2 and @abs(Axes.scaled(0, usb)) < 2);
    try expect(0, Axes.scaled(5, std.mem.zeroes(AbsInfo)));

    var a: Axes = .{ .x_range = bt, .y_range = bt };
    try expect([4]bool{ false, false, false, false }, a.arrows());
    a.moved(ABS_X, 65535);
    try expect([4]bool{ false, false, false, true }, a.arrows());
    a.moved(ABS_HAT0Y, -1); // the D-pad at the same time
    try expect([4]bool{ true, false, false, true }, a.arrows());
    a.moved(ABS_X, 34000);
    a.moved(ABS_HAT0Y, 0);
    try expect([4]bool{ false, false, false, false }, a.arrows());
    a.moved(ABS_Y, 0);
    try expect([4]bool{ true, false, false, false }, a.arrows());
}

test isPointer {
    const none: [KEY_CNT / 8]u8 = @splat(0);
    var rels = none;
    // A receiver's media keys with a tilt wheel (REL_HWHEEL, REL_HWHEEL_HI_RES).
    rels[0] = 0x40;
    rels[1] = 0x10;
    try std.testing.expect(isPointer(&rels, &none, &none));
    rels = none;
    rels[0] = 0x03; // a mouse
    try std.testing.expect(isPointer(&rels, &none, &none));
    // A joystick-like hat (ABS_HAT0X) and ABS_X without buttons: no pointer.
    var abs = none;
    abs[2] = 0x01;
    abs[0] = 0x01;
    try std.testing.expect(!isPointer(&none, &abs, &none));
    var keys = none;
    keys[BTN_TOUCH / 8] |= 1 << (BTN_TOUCH % 8);
    try std.testing.expect(isPointer(&none, &abs, &keys));
    try std.testing.expect(!isPointer(&none, &none, &none));
}

test isGamepad {
    var keys: [KEY_CNT / 8]u8 = @splat(0);
    keys[0x130 / 8] |= 1;
    try std.testing.expect(!isGamepad(&keys)); // no guide button
    keys[BTN_MODE / 8] |= 1 << (BTN_MODE % 8);
    try std.testing.expect(isGamepad(&keys));
}

test padButton {
    try std.testing.expectEqualStrings("BTN_SOUTH", padButton(0x130).?);
    try std.testing.expectEqualStrings("BTN_MODE", padButton(BTN_MODE).?);
    try std.testing.expectEqualStrings("BTN_THUMBR", padButton(0x13e).?);
    try std.testing.expectEqualStrings("BTN_MODE", padButton(KEY_HOMEPAGE).?);
    try std.testing.expectEqual(null, padButton(0x13f));
    try std.testing.expectEqualStrings("KEY_RECORD", padButton(KEY_RECORD).?);
    try std.testing.expectEqual(null, padButton(158));
}

test pointerKey {
    try std.testing.expect(pointerKey(BTN_LEFT));
    try std.testing.expect(pointerKey(BTN_TOUCH));
    try std.testing.expect(!pointerKey(28));
    try std.testing.expect(!pointerKey(353));
}
