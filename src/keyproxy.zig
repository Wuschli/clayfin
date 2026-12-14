//! `tv --key-proxy MAP`, run by deploy/session.sh while an app runs. It takes
//! the keyboards (also the remote) for itself and passes their events on
//! through a virtual keyboard each (uinput), with key codes changed as MAP
//! says: "353=28 172=0", evdev codes, 0 for nothing. A browser only reacts to
//! keys it knows by their code (it ignores the remote's OK, KEY_SELECT), so a
//! keymap (XKB) cannot do this.
//! On stdout it writes the keys as they were pressed, in the form of evtest,
//! for the script's key watcher. Keyboards that come back (a remote waking up)
//! are taken over again. Without access to /dev/uinput it only reports keys.
const std = @import("std");
const linux = std.os.linux;
const IOCTL = linux.IOCTL;

const EV_SYN = 0;
const EV_KEY = 1;
const EV_REL = 2;
const KEY_CNT = 0x300;
const REL_CNT = 0x10;

const InputEvent = extern struct {
    sec: isize,
    usec: isize,
    type: u16,
    code: u16,
    value: i32,
};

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
const EVIOCGRAB = IOCTL.IOW('E', 0x90, c_int);
fn EVIOCGBIT(ev: u8) u32 {
    return IOCTL.IOR('E', 0x20 + ev, [KEY_CNT / 8]u8);
}

/// The code each key sends instead, for all codes.
pub const Map = [KEY_CNT]u16;

/// "from=to" pairs, separated by spaces; later ones win.
pub fn parseMap(text: []const u8) Map {
    var map: Map = undefined;
    for (&map, 0..) |*to, from| to.* = @intCast(from);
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
    return map;
}

const by_id = "/dev/input/by-id";
const max_devices = 16;

const Device = struct {
    /// The name in `by_id`, to notice when it is back.
    name: [128]u8 = undefined,
    name_len: usize = 0,
    fd: i32,
    /// The virtual keyboard, or -1.
    out: i32 = -1,

    fn idName(d: *const Device) []const u8 {
        return d.name[0..d.name_len];
    }
};

pub const KeyName = *const fn (code: u32) ?[]const u8;

pub fn run(io: std.Io, map_text: []const u8, key_name: KeyName) u8 {
    const map = parseMap(map_text);
    var devices: [max_devices]Device = undefined;
    var count: usize = 0;
    var out_buf: [512]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &out_buf);
    var uinput_ok = true;

    while (true) {
        scan(io, &devices, &count, &map, &uinput_ok);
        var fds: [max_devices]linux.pollfd = undefined;
        for (devices[0..count], 0..) |d, i| fds[i] = .{ .fd = d.fd, .events = linux.POLL.IN, .revents = 0 };
        // New keyboards are looked for every two seconds.
        const r = linux.poll(&fds, count, 2000);
        if (linux.errno(r) != .SUCCESS) continue;
        var i: usize = count;
        while (i > 0) {
            i -= 1;
            if (fds[i].revents == 0) continue;
            if (!forward(&devices[i], &map, key_name, &stdout.interface)) {
                std.log.info("key-proxy: {s} is gone", .{devices[i].idName()});
                close(&devices[i]);
                count -= 1;
                devices[i] = devices[count];
            }
        }
        stdout.interface.flush() catch return 0; // the watcher is gone
    }
}

/// Takes over keyboards not seen yet.
fn scan(io: std.Io, devices: *[max_devices]Device, count: *usize, map: *const Map, uinput_ok: *bool) void {
    var dir = std.Io.Dir.openDirAbsolute(io, by_id, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    entries: while (it.next(io) catch null) |entry| {
        if (!std.mem.endsWith(u8, entry.name, "-event-kbd")) continue;
        if (entry.name.len > 127 or count.* == max_devices) continue;
        for (devices[0..count.*]) |*d| {
            if (std.mem.eql(u8, d.idName(), entry.name)) continue :entries;
        }
        var path_buf: [256]u8 = undefined;
        const path = std.fmt.bufPrintZ(&path_buf, "{s}/{s}", .{ by_id, entry.name }) catch continue;
        const fd = linux.open(path, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true }, 0);
        if (linux.errno(fd) != .SUCCESS) continue;
        var d: Device = .{ .fd = @intCast(fd) };
        @memcpy(d.name[0..entry.name.len], entry.name);
        d.name_len = entry.name.len;
        if (uinput_ok.*) {
            d.out = mirror(d.fd, map) catch |err| blk: {
                std.log.warn("key-proxy: no virtual keyboard ({t}), keys stay as they are", .{err});
                uinput_ok.* = false;
                break :blk -1;
            };
        }
        if (d.out >= 0 and linux.errno(linux.ioctl(d.fd, EVIOCGRAB, 1)) != .SUCCESS) {
            std.log.warn("key-proxy: {s}: cannot take it over", .{entry.name});
            _ = linux.close(d.out);
            d.out = -1;
        }
        std.log.info("key-proxy: {s}{s}", .{ entry.name, if (d.out >= 0) "" else " (only watched)" });
        devices[count.*] = d;
        count.* += 1;
    }
}

/// A virtual keyboard with the keys and wheels of `fd`, and the keys they become.
fn mirror(fd: i32, map: *const Map) !i32 {
    const out_rc = linux.open("/dev/uinput", .{ .ACCMODE = .WRONLY, .NONBLOCK = true, .CLOEXEC = true }, 0);
    if (linux.errno(out_rc) != .SUCCESS) return error.NoUinput;
    const out: i32 = @intCast(out_rc);
    errdefer _ = linux.close(out);

    var keys: [KEY_CNT / 8]u8 = @splat(0);
    _ = linux.ioctl(fd, EVIOCGBIT(EV_KEY), @intFromPtr(&keys));
    var rels: [KEY_CNT / 8]u8 = @splat(0);
    _ = linux.ioctl(fd, EVIOCGBIT(EV_REL), @intFromPtr(&rels));

    try check(linux.ioctl(out, UI_SET_EVBIT, EV_KEY));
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

    var setup: UinputSetup = .{
        .id = .{ .bustype = 0x06, .vendor = 0, .product = 0, .version = 1 }, // BUS_VIRTUAL
        .name = @splat(0),
        .ff_effects_max = 0,
    };
    var id: InputId = undefined;
    if (linux.errno(linux.ioctl(fd, EVIOCGID, @intFromPtr(&id))) == .SUCCESS) setup.id = id;
    const label = "Clayfin keys";
    @memcpy(setup.name[0..label.len], label);
    try check(linux.ioctl(out, UI_DEV_SETUP, @intFromPtr(&setup)));
    try check(linux.ioctl(out, UI_DEV_CREATE, 0));
    return out;
}

fn check(rc: usize) !void {
    if (linux.errno(rc) != .SUCCESS) return error.Uinput;
}

/// Passes on what `d` has. False when it is gone.
fn forward(d: *Device, map: *const Map, key_name: KeyName, w: *std.Io.Writer) bool {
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
        for (got) |*e| {
            if (e.type == EV_KEY) {
                if (e.code < KEY_CNT) {
                    if (key_name(e.code)) |name| {
                        w.print("Event: type 1 (EV_KEY), code {d} ({s}), value {d}\n", .{ e.code, name, e.value }) catch {};
                    }
                    e.code = map[e.code];
                }
                // 0: the key does nothing in the app.
                if (e.code == 0) e.type = 0xffff;
            } else if (e.type != EV_SYN and e.type != EV_REL) {
                e.type = 0xffff;
            }
        }
        if (d.out < 0) continue;
        for (got) |e| {
            if (e.type == 0xffff) continue;
            _ = linux.write(d.out, @ptrCast(&e), @sizeOf(InputEvent));
        }
    }
}

fn close(d: *Device) void {
    if (d.out >= 0) _ = linux.close(d.out);
    _ = linux.close(d.fd);
}

test parseMap {
    const map = parseMap("353=28 158=1 x=3 172=0 99999=1 158=14");
    try std.testing.expectEqual(28, map[353]);
    try std.testing.expectEqual(14, map[158]);
    try std.testing.expectEqual(0, map[172]);
    try std.testing.expectEqual(103, map[103]);
}
