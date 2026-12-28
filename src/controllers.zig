// SPDX-License-Identifier: GPL-3.0-or-later
//! The page "Controllers": pairs, connects and removes Bluetooth game
//! controllers. While it is open, one `bluetoothctl` runs, which searches, is
//! the agent that pairing needs, and is read line by line in the background.
const std = @import("std");
const c = @import("c");
const ui = @import("ui.zig");
const fit = @import("text.zig").fit;
const mouse = @import("mouse.zig");
const Action = @import("keymap.zig").Action;

const Device = struct {
    address: [17]u8,
    name_buf: [64]u8 = undefined,
    name_len: usize = 0,
    /// BlueZ says it is a game controller.
    gaming: bool = false,
    paired: bool = false,
    /// May connect on its own when it is switched on.
    trusted: bool = false,
    connected: bool = false,
    /// In percent, from BlueZ (Bluetooth LE).
    battery: ?u8 = null,
    /// The same from the kernel, for older controllers.
    kernel_battery: ?u8 = null,

    fn name(self: *const Device) []const u8 {
        return if (self.name_len > 0) self.name_buf[0..self.name_len] else &self.address;
    }

    fn rename(self: *Device, new: []const u8) void {
        var n = @min(new.len, self.name_buf.len);
        // Not in the middle of a character.
        while (n < new.len and n > 0 and new[n] & 0xc0 == 0x80) n -= 1;
        @memcpy(self.name_buf[0..n], new[0..n]);
        self.name_len = n;
    }

    /// A new one can be found before its kind is known.
    fn shown(self: *const Device) bool {
        if (self.gaming) return true;
        for ([_][]const u8{ "controller", "gamepad", "joy-con", "joystick" }) |word| {
            if (std.ascii.indexOfIgnoreCase(self.name(), word) != null) return true;
        }
        return false;
    }

    /// Returns true if the page looks different now.
    fn set(self: *Device, property: []const u8, value: []const u8) bool {
        const old = self.*;
        const yes = std.mem.eql(u8, value, "yes");
        if (std.mem.eql(u8, property, "Alias") or std.mem.eql(u8, property, "Name")) {
            self.rename(value);
            return !std.mem.eql(u8, old.name(), self.name());
        } else if (std.mem.eql(u8, property, "Icon")) {
            self.gaming = std.mem.eql(u8, value, "input-gaming");
        } else if (std.mem.eql(u8, property, "Paired")) {
            self.paired = yes;
        } else if (std.mem.eql(u8, property, "Trusted")) {
            self.trusted = yes;
        } else if (std.mem.eql(u8, property, "Connected")) {
            self.connected = yes;
            if (!yes) {
                self.battery = null;
                self.kernel_battery = null;
            }
        } else if (std.mem.eql(u8, property, "Battery Percentage")) {
            // "0x64 (100)"
            const open = std.mem.indexOfScalar(u8, value, '(') orelse return false;
            const close = std.mem.indexOfScalarPos(u8, value, open, ')') orelse return false;
            self.battery = std.fmt.parseInt(u8, value[open + 1 .. close], 10) catch null;
        } else return false;
        return old.gaming != self.gaming or old.paired != self.paired or old.trusted != self.trusted or
            old.connected != self.connected or old.battery != self.battery;
    }
};

const Busy = enum { no, pairing, connecting, disconnecting, removing };

/// What bluetoothctl said so far.
const Model = struct {
    devices: [64]Device = undefined,
    len: usize = 0,
    /// The device the indented lines of `info` belong to.
    current: ?[17]u8 = null,
    busy: Busy = .no,
    busy_with: [17]u8 = undefined,
    message: []const u8 = "",

    fn find(self: *Model, address: []const u8) ?*Device {
        for (self.devices[0..self.len]) |*d| if (std.mem.eql(u8, &d.address, address)) return d;
        return null;
    }

    fn add(self: *Model, address: []const u8) *Device {
        const slot = if (self.len < self.devices.len) blk: {
            self.len += 1;
            break :blk &self.devices[self.len - 1];
        } else for (self.devices[0..self.len]) |*d| {
            // Something else in the neighbourhood makes room.
            if (!d.paired and !d.shown()) break d;
        } else &self.devices[self.len - 1];
        slot.* = .{ .address = address[0..17].* };
        return slot;
    }

    fn remove(self: *Model, address: []const u8) bool {
        for (self.devices[0..self.len], 0..) |*d, i| {
            if (!std.mem.eql(u8, &d.address, address)) continue;
            const was = d.shown();
            std.mem.copyForwards(Device, self.devices[i..], self.devices[i + 1 .. self.len]);
            self.len -= 1;
            return was;
        }
        return false;
    }

    fn done(self: *Model, message: []const u8) void {
        self.busy = .no;
        self.message = message;
    }

    const Result = struct {
        /// The page looks different now.
        changed: bool = false,
        /// Commands to send, with a placeholder for the address.
        send: enum { nothing, info, trust_and_connect } = .nothing,
        address: [17]u8 = undefined,
    };

    /// Takes a cleaned line, see `clean`.
    fn take(self: *Model, line: []const u8) Result {
        if (line.len > 0 and line[0] == '\t') {
            const d = self.find(&(self.current orelse return .{})) orelse return .{};
            return .{ .changed = property(d, line[1..]) and d.shown() };
        }
        // The bytes of a property, in the middle of `info`.
        if (line.len > 0 and line[0] == ' ') return .{};
        self.current = null;
        var rest = line;
        const kind: enum { new, change, gone, list } = if (cut(&rest, "[NEW] ")) .new else if (cut(&rest, "[CHG] ")) .change else if (cut(&rest, "[DEL] ")) .gone else .list;
        if (cut(&rest, "Device ") and rest.len > 18 and isAddress(rest[0..17]) and rest[17] == ' ') {
            const address = rest[0..17];
            rest = rest[18..];
            var result: Result = .{ .address = address.* };
            if (kind == .gone or (kind == .list and std.mem.eql(u8, rest, "not available"))) {
                result.changed = self.remove(address);
                return result;
            }
            if (kind == .change) {
                const d = self.find(address) orelse {
                    _ = self.add(address);
                    result.send = .info;
                    return result;
                };
                const was = d.shown();
                const connected = d.connected;
                const changed = property(d, rest);
                result.changed = changed and (was or d.shown());
                if (d.connected and !connected) result.send = .info; // for the battery
                if (!d.connected and connected and self.busy == .disconnecting and std.mem.eql(u8, &self.busy_with, address)) self.done("");
                return result;
            }
            if (kind == .list and (std.mem.eql(u8, rest, "(public)") or std.mem.eql(u8, rest, "(random)"))) {
                // The head of `info`.
                self.current = address.*;
                if (self.find(address) == null) _ = self.add(address);
                return result;
            }
            const d = self.find(address) orelse self.add(address);
            d.rename(rest);
            result.changed = d.shown();
            result.send = .info;
            return result;
        }
        return self.answer(line);
    }

    /// The outcome of a command.
    fn answer(self: *Model, line: []const u8) Result {
        const starts = std.mem.startsWith;
        const paired = starts(u8, line, "Pairing successful") or
            (starts(u8, line, "Failed to pair") and std.mem.endsWith(u8, line, "AlreadyExists"));
        if (paired and self.busy == .pairing) {
            self.busy = .connecting;
            return .{ .changed = true, .send = .trust_and_connect, .address = self.busy_with };
        } else if (starts(u8, line, "Failed to pair")) {
            self.done("Pairing failed. Hold the pair button until the light blinks fast, then try again.");
        } else if (starts(u8, line, "Connection successful")) {
            self.done("Connected.");
        } else if (starts(u8, line, "Failed to connect")) {
            self.done("Could not connect. Is the controller switched on?");
        } else if (starts(u8, line, "Failed to disconnect")) {
            self.done("Could not disconnect.");
        } else if (starts(u8, line, "Device has been removed")) {
            self.done("Removed.");
        } else if (starts(u8, line, "Failed to remove")) {
            self.done("Could not remove the controller.");
        } else if (starts(u8, line, "No default controller available")) {
            self.done("No Bluetooth adapter found.");
        } else if (starts(u8, line, "Failed to start discovery")) {
            self.done(if (std.mem.endsWith(u8, line, "NotReady")) "Bluetooth is switched off." else "Searching for new controllers failed.");
        } else return .{};
        return .{ .changed = true };
    }

    fn property(d: *Device, text: []const u8) bool {
        const colon = std.mem.indexOf(u8, text, ": ") orelse return false;
        return d.set(text[0..colon], text[colon + 2 ..]);
    }
};

fn cut(text: *[]const u8, start: []const u8) bool {
    if (!std.mem.startsWith(u8, text.*, start)) return false;
    text.* = text.*[start.len..];
    return true;
}

fn isAddress(text: []const u8) bool {
    for (text, 0..) |byte, i| {
        if (if (i % 3 == 2) byte != ':' else !std.ascii.isHex(byte)) return false;
    }
    return text.len == 17;
}

/// A line of bluetoothctl without colours, the prompt before it, and what it
/// wrote over with a carriage return. Changes `line`.
fn clean(line: []u8) []const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < line.len) : (i += 1) {
        const byte = line[i];
        if (byte == 0x1b and i + 1 < line.len and line[i + 1] == '[') {
            i += 2;
            while (i < line.len and !std.ascii.isAlphabetic(line[i])) i += 1;
        } else if (byte == '\r') {
            if (i + 1 < line.len) n = 0;
        } else if (byte >= ' ' or byte == '\t') {
            line[n] = byte;
            n += 1;
        }
    }
    var out: []const u8 = line[0..n];
    if (out.len > 0 and out[0] == '[') {
        if (std.mem.indexOf(u8, out, "]> ")) |end| out = out[end + 3 ..];
    }
    return std.mem.trimEnd(u8, out, " ");
}

/// What the kernel knows in `path`: a driver's battery has the controller's
/// address in its name, as "hid-98:7a:14:98:99:0a-battery".
fn kernelBattery(io: std.Io, path: []const u8, address: [17]u8) ?u8 {
    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch return null;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (std.ascii.indexOfIgnoreCase(entry.name, &address) == null) continue;
        var name: [128]u8 = undefined;
        const file = std.fmt.bufPrint(&name, "{s}/capacity", .{entry.name}) catch continue;
        var buf: [16]u8 = undefined;
        const text = dir.readFile(io, file, &buf) catch continue;
        const percent = std.fmt.parseInt(u8, std.mem.trim(u8, text, " \n"), 10) catch continue;
        // 0: not reported yet, as it is switched on.
        if (percent > 0 and percent <= 100) return percent;
    }
    return null;
}

test kernelBattery {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_][2][]const u8{
        .{ "hid-98:7a:14:98:99:0a-battery", "52\n" },
        .{ "ps-controller-battery-aa:bb:cc:00:11:22", "0\n" },
        .{ "BAT0", "77\n" },
    }) |battery| {
        try tmp.dir.createDirPath(io, battery[0]);
        var sub = try tmp.dir.openDir(io, battery[0], .{});
        defer sub.close(io);
        try sub.writeFile(io, .{ .sub_path = "capacity", .data = battery[1] });
    }
    var buf: [64]u8 = undefined;
    const path = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    try std.testing.expectEqual(52, kernelBattery(io, path, "98:7A:14:98:99:0A".*));
    try std.testing.expectEqual(null, kernelBattery(io, path, "AA:BB:CC:00:11:22".*));
    try std.testing.expectEqual(null, kernelBattery(io, path, "0C:35:26:D2:3B:C6".*));
    try std.testing.expectEqual(null, kernelBattery(io, "/nonexistent", "0C:35:26:D2:3B:C6".*));
}

/// What can be done with a paired controller.
const Choice = enum {
    connect,
    disconnect,
    trust,
    remove,
    cancel,

    fn label(self: Choice) []const u8 {
        return switch (self) {
            .connect => "Connect",
            .disconnect => "Disconnect",
            .trust => "Trust: connect when switched on",
            .remove => "Remove",
            .cancel => "Cancel",
        };
    }
};

pub const Controllers = struct {
    io: std.Io,
    /// Wakes the main loop. Called from the task.
    wake: *const fn () void,
    task: ?std.Io.Future(void) = null,
    battery_task: ?std.Io.Future(void) = null,
    /// For `model` and `input`.
    mutex: std.Io.Mutex = .init,
    model: Model = .{},
    /// bluetoothctl's standard input, while it runs.
    input: ?std.Io.File = null,
    changed: std.atomic.Value(bool) = .init(false),

    // The main thread's copy, first the paired ones.
    list: [64]Device = undefined,
    len: usize = 0,
    busy: Busy = .no,
    busy_with: [17]u8 = undefined,
    message: []const u8 = "",
    selected: usize = 0,
    /// The menu of the selected controller is open.
    menu: bool = false,
    choice: usize = 0,

    /// Must not move afterwards.
    pub fn start(self: *Controllers) void {
        self.task = self.io.concurrent(run, .{self}) catch |err| {
            std.log.warn("controllers: {t}", .{err});
            self.message = "Bluetooth is not available.";
            return;
        };
        self.battery_task = self.io.concurrent(watchBatteries, .{self}) catch null;
    }

    /// Ends bluetoothctl, and with it the search and a pairing in progress.
    pub fn deinit(self: *Controllers) void {
        if (self.battery_task) |*task| task.cancel(self.io);
        self.battery_task = null;
        if (self.task) |*task| task.cancel(self.io);
        self.task = null;
    }

    fn run(self: *Controllers) void {
        self.talk() catch |err| {
            if (err == error.Canceled) return;
            std.log.warn("controllers: bluetoothctl: {t}", .{err});
            self.mutex.lockUncancelable(self.io);
            self.model.done(if (err == error.FileNotFound) "Needs bluetoothctl (package bluez)." else "Bluetooth is not available.");
            self.mutex.unlock(self.io);
            self.changed.store(true, .release);
            self.wake();
        };
    }

    fn talk(self: *Controllers) !void {
        var child = try std.process.spawn(self.io, .{
            .argv = &.{ "bluetoothctl", "--agent", "NoInputNoOutput" },
            .stdin = .pipe,
            .stdout = .pipe,
            .stderr = .ignore,
        });
        defer child.kill(self.io);
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            self.input = child.stdin.?;
        }
        defer {
            self.mutex.lockUncancelable(self.io);
            self.input = null;
            self.mutex.unlock(self.io);
        }
        self.send("devices\nscan on\n", .{});
        var buf: [4096]u8 = undefined;
        var reader = child.stdout.?.readerStreaming(self.io, &buf);
        while (true) {
            const raw = reader.interface.takeDelimiter('\n') catch |err| switch (err) {
                error.StreamTooLong => {
                    reader.interface.toss(reader.interface.bufferedLen());
                    continue;
                },
                error.ReadFailed => return reader.err orelse error.ReadFailed,
            } orelse return error.Ended;
            const text = clean(raw);
            const result = blk: {
                self.mutex.lockUncancelable(self.io);
                defer self.mutex.unlock(self.io);
                break :blk self.model.take(text);
            };
            switch (result.send) {
                .nothing => {},
                .info => self.send("info {s}\n", .{result.address}),
                .trust_and_connect => self.send("trust {s}\nconnect {s}\n", .{ result.address, result.address }),
            }
            if (result.changed) {
                self.changed.store(true, .release);
                self.wake();
            }
        }
    }

    /// Neither bluetoothctl nor the kernel tells when a battery changes, and an
    /// Xbox Series controller says 50% for some seconds after it connected. In a
    /// task of its own, as the kernel may ask the controller first.
    fn watchBatteries(self: *Controllers) void {
        var round: usize = 0;
        while (true) : (round += 1) {
            self.io.sleep(.fromSeconds(1), .awake) catch return;
            var asked: [8][17]u8 = undefined;
            var n: usize = 0;
            var bluez: [8][17]u8 = undefined;
            var bluez_n: usize = 0;
            {
                self.mutex.lockUncancelable(self.io);
                defer self.mutex.unlock(self.io);
                for (self.model.devices[0..self.model.len]) |*d| {
                    if (!d.connected or !d.shown()) continue;
                    if (d.battery != null) {
                        if (bluez_n == bluez.len) continue;
                        bluez[bluez_n] = d.address;
                        bluez_n += 1;
                    } else if (n < asked.len) {
                        asked[n] = d.address;
                        n += 1;
                    }
                }
            }
            // The answer comes to `talk`.
            if (round % 3 == 2) for (bluez[0..bluez_n]) |address| self.send("info {s}\n", .{address});
            var changed = false;
            for (asked[0..n]) |address| {
                const percent = kernelBattery(self.io, "/sys/class/power_supply", address);
                self.mutex.lockUncancelable(self.io);
                defer self.mutex.unlock(self.io);
                const d = self.model.find(&address) orelse continue;
                if (!d.connected or d.kernel_battery == percent) continue;
                d.kernel_battery = percent;
                changed = true;
            }
            if (changed) {
                self.changed.store(true, .release);
                self.wake();
            }
        }
    }

    fn send(self: *Controllers, comptime format: []const u8, args: anytype) void {
        var buf: [128]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, format, args) catch return;
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const file = self.input orelse return;
        file.writeStreamingAll(self.io, text) catch |err| std.log.warn("controllers: bluetoothctl: {t}", .{err});
    }

    /// Takes over what is new. Returns true if something changed.
    pub fn poll(self: *Controllers) bool {
        if (!self.changed.swap(false, .acquire)) return false;
        const before = if (self.selected < self.len) self.list[self.selected].address else null;
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            self.len = 0;
            for ([_]bool{ true, false }) |paired| {
                for (self.model.devices[0..self.model.len]) |*d| {
                    if (d.paired != paired or !d.shown()) continue;
                    self.list[self.len] = d.*;
                    self.len += 1;
                }
            }
            self.busy = self.model.busy;
            self.busy_with = self.model.busy_with;
            self.message = self.model.message;
        }
        // The selection stays on its controller.
        var found = false;
        if (before) |address| for (self.list[0..self.len], 0..) |*d, i| {
            if (!std.mem.eql(u8, &d.address, &address)) continue;
            self.selected = i;
            found = true;
        };
        if (!found) self.menu = false;
        self.selected = @min(self.selected, self.len -| 1);
        if (self.menu) {
            var buf: [5]Choice = undefined;
            const all = choices(&self.list[self.selected], &buf);
            if (all.len == 0) self.menu = false else self.choice = @min(self.choice, all.len - 1);
        }
        return true;
    }

    fn choices(d: *const Device, buf: *[5]Choice) []const Choice {
        if (!d.paired) return buf[0..0];
        var n: usize = 0;
        buf[n] = if (d.connected) .disconnect else .connect;
        n += 1;
        if (!d.trusted) {
            buf[n] = .trust;
            n += 1;
        }
        buf[n] = .remove;
        buf[n + 1] = .cancel;
        return buf[0 .. n + 2];
    }

    fn begin(self: *Controllers, busy: Busy, d: *const Device) void {
        self.busy = busy;
        self.busy_with = d.address;
        self.message = "";
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.model.busy = busy;
        self.model.busy_with = d.address;
        self.model.message = "";
    }

    /// Returns false if the page should be closed.
    pub fn handle(self: *Controllers, action: Action) bool {
        if (self.menu) {
            var buf: [5]Choice = undefined;
            const d = &self.list[self.selected];
            const all = choices(d, &buf);
            switch (action) {
                .up => self.choice = if (self.choice == 0) all.len - 1 else self.choice - 1,
                .down => self.choice = if (self.choice + 1 >= all.len) 0 else self.choice + 1,
                .back, .menu => self.menu = false,
                .select => {
                    self.menu = false;
                    switch (all[self.choice]) {
                        .connect => {
                            self.begin(.connecting, d);
                            self.send("connect {s}\n", .{d.address});
                        },
                        .disconnect => {
                            self.begin(.disconnecting, d);
                            self.send("disconnect {s}\n", .{d.address});
                        },
                        .trust => self.send("trust {s}\n", .{d.address}),
                        .remove => {
                            self.begin(.removing, d);
                            self.send("remove {s}\n", .{d.address});
                        },
                        .cancel => {},
                    }
                },
                else => {},
            }
            return true;
        }
        switch (action) {
            .up => self.selected = if (self.selected == 0) self.len -| 1 else self.selected - 1,
            .down => self.selected = if (self.selected + 1 >= self.len) 0 else self.selected + 1,
            .back => return false,
            .select, .menu => if (self.selected < self.len and self.busy == .no) {
                const d = &self.list[self.selected];
                if (d.paired) {
                    self.menu = true;
                    self.choice = 0;
                } else if (action == .select) {
                    self.begin(.pairing, d);
                    self.send("pair {s}\n", .{d.address});
                }
            },
            else => {},
        }
        return true;
    }

    /// The left mouse button. Returns false if the page should be closed.
    pub fn click(self: *Controllers, target: mouse.Target) bool {
        switch (target) {
            .entry => |i| {
                self.choice = i;
                return self.handle(.select);
            },
            .outside => self.menu = false,
            .item => |i| {
                self.selected = i;
                return self.handle(.select);
            },
            .back => return false,
            else => {},
        }
        return true;
    }

    fn status(self: *const Controllers, a: std.mem.Allocator, d: *const Device) []const u8 {
        if (self.busy != .no and std.mem.eql(u8, &self.busy_with, &d.address)) return switch (self.busy) {
            .no => unreachable,
            .pairing => "Pairing …",
            .connecting => "Connecting …",
            .disconnecting => "Disconnecting …",
            .removing => "Removing …",
        };
        if (!d.paired) return "New: select to pair";
        const state = if (d.connected) "Connected" else "Not connected";
        const trust = if (d.trusted) "" else "  ·  not trusted";
        if (d.battery orelse d.kernel_battery) |b| return std.fmt.allocPrint(a, "{s}  ·  battery {d}%{s}", .{ state, b, trust }) catch state;
        return std.fmt.allocPrint(a, "{s}{s}", .{ state, trust }) catch state;
    }

    /// Below the line with the back button; `w` and `h` are what is left of
    /// the screen, which is `screen_w` × `screen_h`.
    pub fn layout(self: *Controllers, a: std.mem.Allocator, w: f32, h: f32, screen_w: f32, screen_h: f32, s: f32) void {
        const inner = @min(760 * s, w);
        const row_h = 64 * s;
        var page = ui.box(w, h, ui.none, 0);
        page.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        page.layout.childAlignment.x = c.CLAY_ALIGN_X_CENTER;
        ui.open(page);
        defer ui.close();
        line("Controllers", 34 * s, ui.white, a, inner, 56 * s);
        line("To add one, hold its pair button until the light blinks fast.", 20 * s, ui.grey, a, inner, 36 * s);
        const text = if (self.message.len > 0) self.message else if (self.len == 0) "Searching …" else "";
        line(text, 20 * s, ui.white, a, inner, 48 * s);

        const fits: usize = @intFromFloat(@max((h - 150 * s) / row_h, 1));
        const first = if (self.selected >= fits) self.selected + 1 - fits else 0;
        for (first..@min(first + fits, self.len)) |i| {
            const d = &self.list[i];
            const target: mouse.Target = .{ .item = i };
            const active = i == self.selected and !self.menu;
            var row = ui.box(inner, row_h - 8 * s, if (active) ui.accent else if (mouse.over(target)) ui.hover else ui.dim, 8 * s);
            mouse.spot(&row, target);
            row.layout.childAlignment.y = c.CLAY_ALIGN_Y_CENTER;
            row.layout.padding.left = @intFromFloat(20 * s);
            ui.open(row);
            const half = (inner - 40 * s) / 2;
            cell(fit(a, d.name(), 22 * s, half - 12 * s), 22 * s, ui.white, half, row_h - 8 * s, c.CLAY_ALIGN_X_LEFT);
            cell(fit(a, self.status(a, d), 18 * s, half), 18 * s, if (active) ui.white else ui.grey, half, row_h - 8 * s, c.CLAY_ALIGN_X_RIGHT);
            ui.close();
            ui.leaf(ui.box(inner, 8 * s, ui.none, 0));
        }
        if (self.menu) self.layoutMenu(a, screen_w, screen_h, s);
    }

    fn line(text: []const u8, size: f32, color: c.Clay_Color, a: std.mem.Allocator, w: f32, h: f32) void {
        cell(fit(a, text, size, w), size, color, w, h, c.CLAY_ALIGN_X_LEFT);
    }

    fn cell(text: []const u8, size: f32, color: c.Clay_Color, w: f32, h: f32, side: anytype) void {
        var box = ui.box(w, h, ui.none, 0);
        box.layout.childAlignment = .{ .x = @intCast(side), .y = c.CLAY_ALIGN_Y_CENTER };
        ui.open(box);
        ui.text(text, size, color);
        ui.close();
    }

    fn layoutMenu(self: *const Controllers, a: std.mem.Allocator, w: f32, h: f32, s: f32) void {
        var buf: [5]Choice = undefined;
        const d = &self.list[self.selected];
        const all = choices(d, &buf);
        const row_h = 44 * s;
        const pad = 12 * s;
        const p: u16 = @intFromFloat(pad);
        const inner = 400 * s;
        var shade = ui.box(w, h, .{ .r = 0, .g = 0, .b = 0, .a = 150 }, 0);
        shade.floating.attachTo = c.CLAY_ATTACH_TO_ROOT;
        shade.floating.zIndex = 5;
        shade.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        mouse.spot(&shade, .outside);
        ui.open(shade);
        defer ui.close();
        var panel = ui.box(inner + 2 * pad, 40 * s + @as(f32, @floatFromInt(all.len)) * row_h + 2 * pad, ui.panel, 12 * s);
        mouse.spot(&panel, .panel);
        panel.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        panel.layout.padding = .{ .left = p, .right = p, .top = p, .bottom = p };
        ui.open(panel);
        defer ui.close();
        var title = ui.box(inner, 40 * s, ui.none, 0);
        title.layout.childAlignment.y = c.CLAY_ALIGN_Y_CENTER;
        title.layout.padding.left = @intFromFloat(16 * s);
        ui.open(title);
        ui.text(fit(a, d.name(), 18 * s, inner - 32 * s), 18 * s, ui.grey);
        ui.close();
        for (all, 0..) |choice, i| {
            var row = ui.box(inner, row_h, if (i == self.choice) ui.accent else if (mouse.over(.{ .entry = i })) ui.dim else ui.none, 8 * s);
            mouse.spot(&row, .{ .entry = i });
            row.layout.childAlignment.y = c.CLAY_ALIGN_Y_CENTER;
            row.layout.padding.left = @intFromFloat(16 * s);
            ui.open(row);
            ui.text(choice.label(), 20 * s, ui.white);
            ui.close();
        }
    }
};

fn testClean(expected: []const u8, comptime text: []const u8) !void {
    var buf: [256]u8 = undefined;
    @memcpy(buf[0..text.len], text);
    try std.testing.expectEqualStrings(expected, clean(buf[0..text.len]));
}

test clean {
    try testClean("info 0C:35", "\x1b[0;94m[Xbox Wireless Controller]> \x1b[0minfo 0C:35");
    try testClean("[NEW] Device A B", "\x1b[0;94m[bluetoothctl]> \x1b[0m\r             \r[\x1b[0;92mNEW\x1b[0m] Device A B");
    try testClean("\tPaired: yes", "\tPaired: yes\r");
    try testClean("", "\x1b[0;94m[x]> \x1b[0m");
}

test Model {
    const expect = std.testing.expect;
    const mac = "0C:35:26:D2:3B:C6";
    var m: Model = .{};
    // Something else is kept, but not shown.
    try expect(!m.take("[NEW] Device 3C:91:80:1C:C6:3E HT-SD35").changed);
    try expect(m.take("[CHG] Device 3C:91:80:1C:C6:3E RSSI: 0xffffffc4 (-60)").send == .nothing);
    // A new controller, whose name comes later.
    try expect(m.take("[NEW] Device 0C:35:26:D2:3B:C6 0C-35-26-D2-3B-C6").send == .info);
    _ = m.take("Device 0C:35:26:D2:3B:C6 (public)");
    try expect(!m.take("\tPaired: no").changed);
    try expect(m.take("[CHG] Device 0C:35:26:D2:3B:C6 Name: Xbox Wireless Controller").changed);
    const d = m.find(mac).?;
    try expect(d.shown() and !d.paired and !m.find("3C:91:80:1C:C6:3E").?.shown());
    // Pairing, then trust and connect.
    m.busy = .pairing;
    m.busy_with = mac.*;
    try expect(m.take("Attempting to pair with 0C:35:26:D2:3B:C6").send == .nothing);
    try expect(m.take("[CHG] Device 0C:35:26:D2:3B:C6 Paired: yes").changed);
    const r = m.take("Pairing successful");
    try expect(r.send == .trust_and_connect and std.mem.eql(u8, &r.address, mac));
    try expect(m.take("[CHG] Device 0C:35:26:D2:3B:C6 Connected: yes").send == .info);
    _ = m.take("Device 0C:35:26:D2:3B:C6 (public)");
    _ = m.take("\tManufacturerData.Value:");
    _ = m.take("  00                                               .");
    try expect(m.take("\tBattery Percentage: 0x64 (100)").changed);
    try std.testing.expectEqual(100, d.battery);
    _ = m.take("Connection successful");
    try expect(m.busy == .no and d.connected and d.paired);
    // Switched off.
    m.busy = .disconnecting;
    try expect(m.take("[CHG] Device 0C:35:26:D2:3B:C6 Connected: no").changed);
    try expect(m.busy == .no and d.battery == null);
    // Lines that belong to nothing.
    try expect(!m.take("\tPaired: no").changed and d.paired);
    try expect(m.take("[DEL] Device 0C:35:26:D2:3B:C6 Xbox Wireless Controller").changed);
    try expect(m.find(mac) == null and m.len == 1);
    // More devices around than there is room for.
    for (0..100) |i| {
        var buf: [64]u8 = undefined;
        _ = m.take(try std.fmt.bufPrint(&buf, "[NEW] Device 00:00:00:00:00:{X:0>2} Thing", .{i}));
    }
    try expect(m.take("[NEW] Device 0C:35:26:D2:3B:C6 Xbox Wireless Controller").changed);
}
