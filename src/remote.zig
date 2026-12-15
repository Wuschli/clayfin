// SPDX-License-Identifier: GPL-3.0-or-later
//! Clayfin as a target of "Play on" in the Jellyfin apps: a websocket to the
//! server brings the commands of another device (a phone), and the main loop
//! carries them out. The reports of what plays go out as before (reporter.zig).
const std = @import("std");
const jellyfin = @import("jellyfin.zig");

/// Keys of the remote control in the Jellyfin apps, and the volume steps.
pub const Key = enum { up, down, left, right, select, back, menu, volume_up, volume_down };

pub const Command = union(enum) {
    play: Play,
    pause,
    unpause,
    play_pause,
    stop,
    /// To this position, in ticks.
    seek: i64,
    next,
    previous,
    /// The phone's seek buttons: 10 s back or on.
    rewind,
    fast_forward,
    key: Key,
    /// Percent.
    volume: f64,
    /// Null toggles.
    mute: ?bool,
    /// Jellyfin's stream index.
    audio: i64,
    /// Jellyfin's stream index; -1 turns the subtitles off.
    subtitle: i64,
    message: Text(240),

    pub const Play = struct {
        id: Text(64) = .{},
        ticks: ?i64 = null,
        audio: ?i64 = null,
        subtitle: ?i64 = null,
        user: Text(64) = .{},

        pub fn request(self: *const Play) jellyfin.RemotePlay {
            return .{ .id = self.id.slice(), .ticks = self.ticks, .audio = self.audio, .subtitle = self.subtitle, .user = self.user.slice() };
        }
    };
};

/// A short string that fits into a command. Longer ones are cut off.
pub fn Text(comptime n: usize) type {
    return struct {
        buf: [n]u8 = undefined,
        len: usize = 0,
        /// How long it is shown, for a message.
        ms: u32 = 0,

        const Self = @This();

        pub fn init(from: []const u8) Self {
            var t: Self = .{};
            // Not in the middle of a character.
            var end = @min(from.len, n);
            while (end < from.len and end > 0 and from[end] & 0xc0 == 0x80) end -= 1;
            @memcpy(t.buf[0..end], from[0..end]);
            t.len = end;
            return t;
        }

        pub fn slice(self: *const Self) []const u8 {
            return self.buf[0..self.len];
        }
    };
}

/// The command in a message of the server, if it is one Clayfin carries out.
pub fn parse(arena: std.mem.Allocator, message: []const u8) ?Command {
    const root = std.json.parseFromSliceLeaky(std.json.Value, arena, message, .{}) catch return null;
    if (root != .object) return null;
    const kind = string(root.object, "MessageType") orelse return null;
    const data = root.object.get("Data") orelse return null;
    if (std.mem.eql(u8, kind, "Play")) return parsePlay(data);
    if (data != .object) return null;
    if (std.mem.eql(u8, kind, "Playstate")) return parsePlaystate(data.object);
    if (std.mem.eql(u8, kind, "GeneralCommand")) return parseGeneral(data.object);
    return null;
}

fn parsePlay(data: std.json.Value) ?Command {
    if (data != .object) return null;
    const o = data.object;
    const how = string(o, "PlayCommand") orelse "PlayNow";
    if (!std.mem.eql(u8, how, "PlayNow")) {
        // Clayfin has no queue: "play next" and "play last" are left out.
        std.log.info("remote: {s} is not supported", .{how});
        return null;
    }
    const ids = o.get("ItemIds") orelse return null;
    if (ids != .array or ids.array.items.len == 0) return null;
    // A list (e.g. the episodes of a season) starts at `StartIndex`. The
    // next episodes follow by themselves.
    const start: usize = @intCast(std.math.clamp(integer(o, "StartIndex") orelse 0, 0, @as(i64, @intCast(ids.array.items.len - 1))));
    const id = ids.array.items[start];
    if (id != .string or id.string.len == 0 or id.string.len > 64) return null;
    return .{ .play = .{
        .id = .init(id.string),
        .ticks = integer(o, "StartPositionTicks"),
        .audio = integer(o, "AudioStreamIndex"),
        .subtitle = integer(o, "SubtitleStreamIndex"),
        .user = .init(string(o, "ControllingUserId") orelse ""),
    } };
}

fn parsePlaystate(o: std.json.ObjectMap) ?Command {
    const name = string(o, "Command") orelse return null;
    const simple = .{
        .{ "Pause", Command.pause },          .{ "Unpause", Command.unpause },
        .{ "PlayPause", Command.play_pause }, .{ "Stop", Command.stop },
        .{ "NextTrack", Command.next },       .{ "PreviousTrack", Command.previous },
        .{ "Rewind", Command.rewind },        .{ "FastForward", Command.fast_forward },
    };
    inline for (simple) |pair| if (std.mem.eql(u8, name, pair[0])) return pair[1];
    if (std.mem.eql(u8, name, "Seek")) return .{ .seek = integer(o, "SeekPositionTicks") orelse return null };
    return null;
}

fn parseGeneral(o: std.json.ObjectMap) ?Command {
    const name = string(o, "Name") orelse return null;
    const args: ?std.json.ObjectMap = if (o.get("Arguments")) |v| if (v == .object) v.object else null else null;
    const keys = .{
        .{ "MoveUp", Key.up },              .{ "MoveDown", Key.down },      .{ "MoveLeft", Key.left },
        .{ "MoveRight", Key.right },        .{ "Select", Key.select },      .{ "Back", Key.back },
        .{ "ToggleContextMenu", Key.menu }, .{ "VolumeUp", Key.volume_up }, .{ "VolumeDown", Key.volume_down },
    };
    inline for (keys) |pair| if (std.mem.eql(u8, name, pair[0])) return .{ .key = pair[1] };
    if (std.mem.eql(u8, name, "Mute")) return .{ .mute = true };
    if (std.mem.eql(u8, name, "Unmute")) return .{ .mute = false };
    if (std.mem.eql(u8, name, "ToggleMute")) return .{ .mute = null };
    const a = args orelse return null;
    if (std.mem.eql(u8, name, "SetVolume")) {
        const v = integer(a, "Volume") orelse return null;
        return .{ .volume = @floatFromInt(std.math.clamp(v, 0, 100)) };
    }
    if (std.mem.eql(u8, name, "SetAudioStreamIndex")) return .{ .audio = integer(a, "Index") orelse return null };
    if (std.mem.eql(u8, name, "SetSubtitleStreamIndex")) return .{ .subtitle = integer(a, "Index") orelse return null };
    if (std.mem.eql(u8, name, "DisplayMessage")) {
        const header = string(a, "Header") orelse "";
        const text = string(a, "Text") orelse "";
        var buf: [240]u8 = undefined;
        const joined = if (header.len > 0 and text.len > 0)
            std.fmt.bufPrint(&buf, "{s}: {s}", .{ header, text }) catch text
        else if (text.len > 0) text else header;
        if (joined.len == 0) return null;
        var message: Text(240) = .init(joined);
        message.ms = @intCast(std.math.clamp(integer(a, "TimeoutMs") orelse 5000, 1000, 30000));
        return .{ .message = message };
    }
    return null;
}

fn string(o: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = o.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

/// A number, also one in a string: the arguments of commands are strings.
fn integer(o: std.json.ObjectMap, key: []const u8) ?i64 {
    const v = o.get(key) orelse return null;
    return switch (v) {
        .integer => |i| i,
        .float => |f| if (std.math.isFinite(f) and @abs(f) < 1e18) @intFromFloat(f) else null,
        .string => |s| std.fmt.parseInt(i64, s, 10) catch null,
        else => null,
    };
}

// The websocket protocol (RFC 6455), as far as a client needs it.

pub const Opcode = enum(u4) { continuation = 0, text = 1, binary = 2, close = 8, ping = 9, pong = 10, _ };

/// Frames from a client must be masked.
pub fn writeFrame(w: *std.Io.Writer, opcode: Opcode, payload: []const u8, mask: [4]u8) !void {
    try w.writeByte(0x80 | @as(u8, @intFromEnum(opcode)));
    if (payload.len < 126) {
        try w.writeByte(0x80 | @as(u8, @intCast(payload.len)));
    } else if (payload.len <= 0xffff) {
        try w.writeByte(0x80 | 126);
        try w.writeInt(u16, @intCast(payload.len), .big);
    } else {
        try w.writeByte(0x80 | 127);
        try w.writeInt(u64, payload.len, .big);
    }
    try w.writeAll(&mask);
    for (payload, 0..) |byte, i| try w.writeByte(byte ^ mask[i % 4]);
}

pub const Frame = struct {
    fin: bool,
    opcode: Opcode,
    /// In the caller's buffer. Null if it did not fit and was skipped.
    payload: ?[]u8,
};

pub fn readFrame(r: *std.Io.Reader, buf: []u8) !Frame {
    const head = try r.takeArray(2);
    const fin = head[0] & 0x80 != 0;
    const opcode: Opcode = @enumFromInt(@as(u4, @truncate(head[0])));
    const masked = head[1] & 0x80 != 0;
    const len: u64 = switch (head[1] & 0x7f) {
        126 => try r.takeInt(u16, .big),
        127 => try r.takeInt(u64, .big),
        else => |n| n,
    };
    var mask: [4]u8 = @splat(0);
    if (masked) mask = (try r.takeArray(4)).*;
    if (len > buf.len) {
        try r.discardAll64(len);
        return .{ .fin = fin, .opcode = opcode, .payload = null };
    }
    const payload = buf[0..@intCast(len)];
    try r.readSliceAll(payload);
    if (masked) for (payload, 0..) |*byte, i| {
        byte.* ^= mask[i % 4];
    };
    return .{ .fin = fin, .opcode = opcode, .payload = payload };
}

/// Runs in the background, also before the login, and connects again when the
/// connection is lost.
pub const Remote = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    client: *jellyfin.Client,
    /// Wakes the main loop when a command came.
    wake: *const fn () void,
    task: ?std.Io.Future(void) = null,
    quitting: std.atomic.Value(bool) = .init(false),
    mutex: std.Io.Mutex = .init, // for the queue
    queue: [16]Command = undefined,
    first: usize = 0,
    count: usize = 0,
    /// For the frames that go out, from two tasks.
    send_mutex: std.Io.Mutex = .init,
    /// Seconds between two keep-alive messages; the server says how long.
    keep_alive: std.atomic.Value(u32) = .init(30),

    pub fn start(self: *Remote) void {
        self.task = self.io.concurrent(run, .{self}) catch |err| {
            std.log.warn("remote: {t}, other devices cannot control Clayfin", .{err});
            return;
        };
    }

    pub fn stop(self: *Remote) void {
        self.quitting.store(true, .release);
        if (self.task) |*task| task.cancel(self.io);
        self.task = null;
    }

    /// Connects again, e.g. as another user.
    pub fn restart(self: *Remote) void {
        self.stop();
        self.quitting.store(false, .release);
        self.start();
    }

    /// The next command, in the order they came.
    pub fn take(self: *Remote) ?Command {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.count == 0) return null;
        defer {
            self.first = (self.first + 1) % self.queue.len;
            self.count -= 1;
        }
        return self.queue[self.first];
    }

    fn push(self: *Remote, command: Command) void {
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            if (self.count == self.queue.len) return std.log.warn("remote: too many commands at once", .{});
            self.queue[(self.first + self.count) % self.queue.len] = command;
            self.count += 1;
        }
        self.wake();
    }

    fn run(self: *Remote) void {
        var pause: u64 = 1;
        var last_error: ?anyerror = null;
        while (!self.quitting.load(.acquire)) {
            const connected = self.session(&last_error);
            if (self.quitting.load(.acquire)) return;
            if (connected) pause = 1;
            self.io.sleep(.fromSeconds(@intCast(pause)), .awake) catch return;
            if (last_error != null) pause = @min(pause * 2, 60);
        }
    }

    /// One connection, until it ends. Returns whether it was established.
    fn session(self: *Remote, last_error: *?anyerror) bool {
        self.connect(last_error) catch |err| {
            if (self.quitting.load(.acquire)) return false;
            // Before the login there is nothing to connect to yet, nor while
            // no profile is chosen.
            if (err == error.NoLogin or err == error.ProfileNeeded or err == error.QuickConnectNeeded) return false;
            if (last_error.* == null or last_error.*.? != err) std.log.warn("remote: {t}, trying again", .{err});
            last_error.* = err;
            return false;
        };
        return true;
    }

    fn connect(self: *Remote, last_error: *?anyerror) anyerror!void {
        var scratch = std.heap.ArenaAllocator.init(self.gpa);
        defer scratch.deinit();
        const a = scratch.allocator();
        const target = try self.client.socket(a) orelse return error.NoLogin;
        // Also logs in again for a session that expired.
        try self.client.reportCapabilities();

        var http: std.http.Client = .{ .allocator = self.gpa, .io = self.io };
        defer http.deinit();
        var nonce: [16]u8 = undefined;
        self.io.random(&nonce);
        var key: [24]u8 = undefined;
        _ = std.base64.standard.Encoder.encode(&key, &nonce);
        var req = try http.request(.GET, try std.Uri.parse(target.url), .{
            .keep_alive = false,
            .redirect_behavior = .unhandled,
            .headers = .{
                .connection = .{ .override = "Upgrade" },
                .authorization = .{ .override = target.auth },
                .accept_encoding = .omit,
            },
            .extra_headers = &.{
                .{ .name = "Upgrade", .value = "websocket" },
                .{ .name = "Sec-WebSocket-Version", .value = "13" },
                .{ .name = "Sec-WebSocket-Key", .value = &key },
            },
        });
        defer {
            // Not HTTP any more: closed, not read until its end.
            req.reader.state = .closing;
            req.deinit();
        }
        try req.sendBodiless();
        const response = try req.receiveHead(&.{});
        switch (response.head.status) {
            .switching_protocols => {},
            .unauthorized => return error.Unauthorized,
            else => |status| {
                std.log.warn("remote: HTTP {d} for the websocket", .{@intFromEnum(status)});
                return error.NoWebSocket;
            },
        }
        const connection = req.connection.?;
        if (last_error.* != null) std.log.info("remote: connected again", .{}) else std.log.info("remote: other devices can control Clayfin", .{});
        last_error.* = null;

        var keeper = try self.io.concurrent(keepAlive, .{ self, connection });
        defer keeper.cancel(self.io);
        try self.receive(connection);
    }

    fn receive(self: *Remote, connection: *std.http.Client.Connection) !void {
        const reader = connection.reader();
        const buf = try self.gpa.alloc(u8, 256 * 1024);
        defer self.gpa.free(buf);
        // A message in several frames is put together here.
        var message: std.ArrayList(u8) = .empty;
        defer message.deinit(self.gpa);
        var skipping = false;
        while (true) {
            const frame = try readFrame(reader, buf);
            switch (frame.opcode) {
                .close => return error.ClosedByServer,
                .ping => try self.send(connection, .pong, frame.payload orelse ""),
                .pong => {},
                .text, .binary, .continuation => {
                    if (frame.opcode != .continuation) {
                        message.clearRetainingCapacity();
                        skipping = frame.opcode == .binary;
                    }
                    if (frame.payload) |p| {
                        if (!skipping) try message.appendSlice(self.gpa, p);
                    } else skipping = true; // too large, nothing for Clayfin
                    if (message.items.len > buf.len) skipping = true;
                    if (!frame.fin) continue;
                    if (!skipping) self.handle(connection, message.items);
                    message.clearRetainingCapacity();
                    skipping = false;
                },
                _ => return error.InvalidFrame,
            }
        }
    }

    fn handle(self: *Remote, connection: *std.http.Client.Connection, message: []const u8) void {
        var scratch = std.heap.ArenaAllocator.init(self.gpa);
        defer scratch.deinit();
        const a = scratch.allocator();
        if (keepAliveOf(a, message)) |seconds| {
            self.keep_alive.store(seconds, .monotonic);
            self.send(connection, .text, "{\"MessageType\":\"KeepAlive\"}") catch {};
            return;
        }
        if (parse(a, message)) |command| {
            std.log.info("remote: {t}", .{command});
            self.push(command);
        }
    }

    /// Without these, the server closes the connection after a minute.
    fn keepAlive(self: *Remote, connection: *std.http.Client.Connection) void {
        while (true) {
            self.io.sleep(.fromSeconds(self.keep_alive.load(.monotonic)), .awake) catch return;
            self.send(connection, .text, "{\"MessageType\":\"KeepAlive\"}") catch return;
        }
    }

    fn send(self: *Remote, connection: *std.http.Client.Connection, opcode: Opcode, payload: []const u8) !void {
        try self.send_mutex.lock(self.io);
        defer self.send_mutex.unlock(self.io);
        var mask: [4]u8 = undefined;
        self.io.random(&mask);
        try writeFrame(connection.writer(), opcode, payload, mask);
        try connection.flush();
    }
};

/// "ForceKeepAlive" carries the server's timeout in seconds; half of it is
/// the interval for keep-alive messages.
fn keepAliveOf(arena: std.mem.Allocator, message: []const u8) ?u32 {
    if (std.mem.indexOf(u8, message, "ForceKeepAlive") == null) return null;
    const root = std.json.parseFromSliceLeaky(std.json.Value, arena, message, .{}) catch return null;
    if (root != .object) return null;
    if (!std.mem.eql(u8, string(root.object, "MessageType") orelse "", "ForceKeepAlive")) return null;
    const timeout = integer(root.object, "Data") orelse 60;
    return @intCast(std.math.clamp(@divTrunc(timeout, 2), 5, 60));
}

test parse {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const expect = std.testing.expectEqual;

    const play = parse(a,
        \\{"MessageType":"Play","Data":{"ItemIds":["a","b","c"],"StartIndex":1,"StartPositionTicks":50000000,
        \\"PlayCommand":"PlayNow","AudioStreamIndex":2,"SubtitleStreamIndex":-1,"ControllingUserId":"u1"}}
    ).?.play;
    try std.testing.expectEqualStrings("b", play.id.slice());
    try expect(50000000, play.ticks.?);
    try expect(2, play.audio.?);
    try expect(-1, play.subtitle.?);
    try std.testing.expectEqualStrings("u1", play.user.slice());

    const plain = parse(a, "{\"MessageType\":\"Play\",\"Data\":{\"ItemIds\":[\"x\"]}}").?.play;
    try expect(null, plain.ticks);
    try expect(null, parse(a, "{\"MessageType\":\"Play\",\"Data\":{\"ItemIds\":[\"x\"],\"PlayCommand\":\"PlayNext\"}}"));
    try expect(null, parse(a, "{\"MessageType\":\"Play\",\"Data\":{\"ItemIds\":[]}}"));

    try expect(Command.pause, parse(a, "{\"MessageType\":\"Playstate\",\"Data\":{\"Command\":\"Pause\"}}").?);
    try expect(Command{ .seek = 1234 }, parse(a, "{\"MessageType\":\"Playstate\",\"Data\":{\"Command\":\"Seek\",\"SeekPositionTicks\":1234}}").?);
    try expect(Command.next, parse(a, "{\"MessageType\":\"Playstate\",\"Data\":{\"Command\":\"NextTrack\"}}").?);
    try expect(Command.fast_forward, parse(a, "{\"MessageType\":\"Playstate\",\"Data\":{\"Command\":\"FastForward\"}}").?);

    try expect(Command{ .volume = 40 }, parse(a, "{\"MessageType\":\"GeneralCommand\",\"Data\":{\"Name\":\"SetVolume\",\"Arguments\":{\"Volume\":\"40\"}}}").?);
    try expect(Command{ .volume = 100 }, parse(a, "{\"MessageType\":\"GeneralCommand\",\"Data\":{\"Name\":\"SetVolume\",\"Arguments\":{\"Volume\":\"250\"}}}").?);
    try expect(Command{ .mute = null }, parse(a, "{\"MessageType\":\"GeneralCommand\",\"Data\":{\"Name\":\"ToggleMute\"}}").?);
    try expect(Command{ .key = .left }, parse(a, "{\"MessageType\":\"GeneralCommand\",\"Data\":{\"Name\":\"MoveLeft\",\"Arguments\":{}}}").?);
    try expect(Command{ .subtitle = 3 }, parse(a, "{\"MessageType\":\"GeneralCommand\",\"Data\":{\"Name\":\"SetSubtitleStreamIndex\",\"Arguments\":{\"Index\":\"3\"}}}").?);

    const message = parse(a, "{\"MessageType\":\"GeneralCommand\",\"Data\":{\"Name\":\"DisplayMessage\",\"Arguments\":{\"Header\":\"Hi\",\"Text\":\"there\",\"TimeoutMs\":\"2000\"}}}").?.message;
    try std.testing.expectEqualStrings("Hi: there", message.slice());
    try expect(2000, message.ms);

    try expect(null, parse(a, "{\"MessageType\":\"LibraryChanged\",\"Data\":{}}"));
    try expect(null, parse(a, "not json"));
    try expect(null, parse(a, "[1]"));
}

test keepAliveOf {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqual(30, keepAliveOf(arena.allocator(), "{\"MessageType\":\"ForceKeepAlive\",\"Data\":60}").?);
    try std.testing.expectEqual(null, keepAliveOf(arena.allocator(), "{\"MessageType\":\"KeepAlive\"}"));
}

test Text {
    const t: Text(4) = .init("abcdef");
    try std.testing.expectEqualStrings("abcd", t.slice());
    // "aäb": ä is two bytes and would be cut in half.
    const u: Text(2) = .init("a\xc3\xa4b");
    try std.testing.expectEqualStrings("a", u.slice());
}

test "frames" {
    var out: [300]u8 = undefined;
    var w: std.Io.Writer = .fixed(&out);
    const long = "x" ** 200;
    try writeFrame(&w, .text, long, .{ 1, 2, 3, 4 });
    try std.testing.expectEqual(0x81, out[0]);
    try std.testing.expectEqual(0x80 | 126, out[1]);
    // A masked frame of the client reads back as it was.
    var r: std.Io.Reader = .fixed(w.buffered());
    var buf: [256]u8 = undefined;
    const frame = try readFrame(&r, &buf);
    try std.testing.expect(frame.fin);
    try std.testing.expectEqual(Opcode.text, frame.opcode);
    try std.testing.expectEqualStrings(long, frame.payload.?);
    // Too large for the buffer: skipped.
    var small: [10]u8 = undefined;
    var r2: std.Io.Reader = .fixed(w.buffered());
    try std.testing.expectEqual(null, (try readFrame(&r2, &small)).payload);
    try std.testing.expectEqual(0, r2.bufferedLen());
}
