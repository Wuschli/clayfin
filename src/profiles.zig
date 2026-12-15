// SPDX-License-Identifier: GPL-3.0-or-later
//! The Jellyfin users that signed in on this box with Quick Connect, each with
//! its own token, and which of them was used last. Kept in
//! ~/.local/state/clayfin/profiles, only readable by the user:
//!
//!     server URL
//!     last USER_ID
//!     USER_ID TOKEN NAME
//!
//! One line per profile; the name may contain spaces. Not used with a login in
//! config.yml. The main thread changes them; the loading threads read them.
const std = @import("std");
const state = @import("state.zig");

pub const max = 16;
const file = "profiles";
/// The single login of Quick Connect before there were profiles.
const old_file = "token";

pub const Profile = struct {
    id_buf: [64]u8 = undefined,
    id_len: usize = 0,
    token_buf: [128]u8 = undefined,
    token_len: usize = 0,
    name_buf: [128]u8 = undefined,
    name_len: usize = 0,

    pub fn id(self: *const Profile) []const u8 {
        return self.id_buf[0..self.id_len];
    }

    pub fn token(self: *const Profile) []const u8 {
        return self.token_buf[0..self.token_len];
    }

    /// Empty until the server told it.
    pub fn name(self: *const Profile) []const u8 {
        return self.name_buf[0..self.name_len];
    }

    fn init(user_id: []const u8, user_token: []const u8, user_name: []const u8) ?Profile {
        var p: Profile = .{};
        if (!valid(user_id, p.id_buf.len) or !valid(user_token, p.token_buf.len)) return null;
        @memcpy(p.id_buf[0..user_id.len], user_id);
        p.id_len = user_id.len;
        @memcpy(p.token_buf[0..user_token.len], user_token);
        p.token_len = user_token.len;
        p.setName(user_name);
        return p;
    }

    fn setName(self: *Profile, new: []const u8) void {
        // One line, not cut in the middle of a character.
        var end = @min(new.len, self.name_buf.len);
        while (end < new.len and end > 0 and new[end] & 0xc0 == 0x80) end -= 1;
        var n: usize = 0;
        for (new[0..end]) |byte| {
            self.name_buf[n] = if (byte == '\n' or byte == '\r') ' ' else byte;
            n += 1;
        }
        self.name_len = n;
    }
};

/// Ids and tokens are single words.
fn valid(word: []const u8, limit: usize) bool {
    if (word.len == 0 or word.len > limit) return false;
    for (word) |byte| if (byte <= ' ' or byte == 0x7f) return false;
    return true;
}

var io: std.Io = undefined;
var mutex: std.Io.Mutex = .init;
var list: [max]Profile = undefined;
var count: usize = 0;
var last_buf: [64]u8 = undefined;
var last_len: usize = 0;
var server: []const u8 = "";

/// Call once, before anything else in here.
pub fn init(io_: std.Io) void {
    io = io_;
}

/// After state.init, only without a login in config.yml. `url` must live as
/// long as the program.
pub fn load(url: []const u8) void {
    server = url;
    var buf: [max * 400]u8 = undefined;
    if (state.read(io, file, &buf)) |text| {
        parse(text);
        return;
    }
    migrate();
}

fn parse(text: []const u8) void {
    count = 0;
    last_len = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    const first = lines.next() orelse return;
    // Tokens of another server are useless.
    if (!std.mem.eql(u8, first, server)) return;
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "last ")) {
            const id = line["last ".len..];
            if (id.len <= last_buf.len) {
                @memcpy(last_buf[0..id.len], id);
                last_len = id.len;
            }
            continue;
        }
        var words = std.mem.splitScalar(u8, line, ' ');
        const id = words.first();
        const token = words.next() orelse continue;
        const p = Profile.init(id, token, words.rest()) orelse continue;
        if (count == max) break;
        list[count] = p;
        count += 1;
    }
}

/// The login of Quick Connect from before the profiles becomes the first one,
/// with the shows it hid from Next Up. Its name comes with the next start page.
fn migrate() void {
    var buf: [1024]u8 = undefined;
    const text = state.read(io, old_file, &buf) orelse return;
    var lines = std.mem.splitScalar(u8, text, '\n');
    if (!std.mem.eql(u8, lines.first(), server)) return;
    const token = lines.next() orelse return;
    const id = lines.next() orelse return;
    const p = Profile.init(id, token, "") orelse return;
    list[0] = p;
    count = 1;
    setLastLocked(id);
    if (!save()) return;
    var from: [96]u8 = undefined;
    state.rename(io, "hidden-next-up", hiddenFile(&from, id) catch return);
    state.remove(io, old_file);
    std.log.info("profiles: the Quick Connect login is the first profile now", .{});
}

/// Where the shows a profile hid from Next Up are kept.
pub fn hiddenFile(buf: []u8, id: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "hidden-next-up.{s}", .{id});
}

/// Call with the mutex held, or before other threads run.
fn save() bool {
    var buf: [max * 400]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    w.print("{s}\n", .{server}) catch return false;
    if (last_len > 0) w.print("last {s}\n", .{last_buf[0..last_len]}) catch return false;
    for (list[0..count]) |*p| w.print("{s} {s} {s}\n", .{ p.id(), p.token(), p.name() }) catch return false;
    if (state.writeSecret(io, file, w.buffered())) return true;
    std.log.warn("profiles: not saved, they have to be added again at the next start", .{});
    return false;
}

pub fn len() usize {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    return count;
}

/// A copy, so it stays valid when the list changes. Null past the end.
pub fn get(index: usize) ?Profile {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    return if (index < count) list[index] else null;
}

pub fn find(id: []const u8) ?usize {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    return indexOf(id);
}

fn indexOf(id: []const u8) ?usize {
    for (list[0..count], 0..) |*p, i| if (std.mem.eql(u8, p.id(), id)) return i;
    return null;
}

/// By the Jellyfin user name, case ignored.
pub fn named(name: []const u8) ?usize {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    for (list[0..count], 0..) |*p, i| if (std.ascii.eqlIgnoreCase(p.name(), name)) return i;
    return null;
}

/// The profile used last, if it is still there.
pub fn last() ?usize {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    return indexOf(last_buf[0..last_len]);
}

/// Adds the user, or gives it a new token if it is there. It becomes the one
/// used last.
pub fn add(id: []const u8, token: []const u8, name: []const u8) bool {
    const p = Profile.init(id, token, name) orelse return false;
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    if (indexOf(id)) |i| {
        list[i] = p;
    } else {
        if (count == max) return false;
        list[count] = p;
        count += 1;
    }
    setLastLocked(id);
    return save();
}

pub fn setLast(id: []const u8) void {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    if (std.mem.eql(u8, last_buf[0..last_len], id)) return;
    setLastLocked(id);
    _ = save();
}

fn setLastLocked(id: []const u8) void {
    if (id.len > last_buf.len) return;
    @memcpy(last_buf[0..id.len], id);
    last_len = id.len;
}

/// The name as the server has it now.
pub fn rename(id: []const u8, name: []const u8) void {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    const p = &list[indexOf(id) orelse return];
    if (std.mem.eql(u8, p.name(), name)) return;
    p.setName(name);
    _ = save();
}

/// Forgets the profile on this box, with the shows it hid. Returns false if it
/// was not there. With `token`, only if it still has that token: a new one
/// may have come meanwhile.
pub fn remove(id: []const u8, token: ?[]const u8) bool {
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    const i = indexOf(id) orelse return false;
    if (token) |t| if (!std.mem.eql(u8, list[i].token(), t)) return false;
    std.mem.copyForwards(Profile, list[i .. count - 1], list[i + 1 .. count]);
    count -= 1;
    if (std.mem.eql(u8, last_buf[0..last_len], id)) last_len = 0;
    _ = save();
    var buf: [96]u8 = undefined;
    state.remove(io, hiddenFile(&buf, id) catch return true);
    return true;
}

test parse {
    server = "http://jf";
    parse("http://jf\nlast b\na ta Bob Miller\nb tb Bo\nbroken\nc tc \n");
    try std.testing.expectEqual(3, count);
    try std.testing.expectEqualStrings("Bob Miller", list[0].name());
    try std.testing.expectEqualStrings("tb", list[1].token());
    try std.testing.expectEqualStrings("", list[2].name());
    try std.testing.expectEqualStrings("b", last_buf[0..last_len]);
    parse("http://other\na ta A\n");
    try std.testing.expectEqual(0, count);
    try std.testing.expect(Profile.init("a b", "t", "") == null);
    try std.testing.expectEqualStrings("x y", Profile.init("a", "t", "x\ny").?.name());
}
