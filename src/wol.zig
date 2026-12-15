// SPDX-License-Identifier: GPL-3.0-or-later
//! Wake-on-LAN: the magic packet that switches on a machine in standby,
//! sent as a UDP broadcast on the local network.
const std = @import("std");
const linux = std.os.linux;

pub const Mac = [6]u8;

/// `aa:bb:cc:dd:ee:ff`, also with `-` between the bytes.
pub fn parseMac(text: []const u8) ?Mac {
    var mac: Mac = undefined;
    var parts = std.mem.splitAny(u8, text, ":-");
    for (&mac) |*byte| {
        const part = parts.next() orelse return null;
        if (part.len != 2) return null;
        byte.* = std.fmt.parseInt(u8, part, 16) catch return null;
    }
    return if (parts.next() == null) mac else null;
}

/// Six bytes 0xff, then the address 16 times.
fn packet(mac: Mac) [102]u8 {
    var out: [102]u8 = @splat(0xff);
    for (0..16) |i| @memcpy(out[6 + i * 6 ..][0..6], &mac);
    return out;
}

/// Sends the packet to the broadcast address, port 9 (discard) and 7 (echo),
/// as machines listen on one or the other. Errors are only logged: without
/// the packet, things go on as before.
pub fn send(mac: Mac, what: []const u8) void {
    const data = packet(mac);
    const fd_raw = linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(fd_raw) != .SUCCESS) return std.log.warn("wake-on-lan: socket: {t}", .{linux.errno(fd_raw)});
    const fd: i32 = @intCast(fd_raw);
    defer _ = linux.close(fd);
    const on: c_int = 1;
    _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.BROADCAST, std.mem.asBytes(&on), @sizeOf(c_int));
    var sent = false;
    for ([_]u16{ 9, 7 }) |port| {
        const addr: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, port), .addr = 0xffffffff };
        const rc = linux.sendto(fd, &data, data.len, 0, @ptrCast(&addr), @sizeOf(linux.sockaddr.in));
        if (linux.errno(rc) == .SUCCESS) sent = true else std.log.warn("wake-on-lan: {s}: {t}", .{ what, linux.errno(rc) });
    }
    if (sent) std.log.info("wake-on-lan: sent to the {s} ({x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2})", .{ what, mac[0], mac[1], mac[2], mac[3], mac[4], mac[5] });
}

test parseMac {
    try std.testing.expectEqual(Mac{ 0xaa, 0xbb, 0xcc, 0x0d, 0xee, 0xff }, parseMac("aa:bb:cc:0d:EE:ff").?);
    try std.testing.expectEqual(Mac{ 1, 2, 3, 4, 5, 6 }, parseMac("01-02-03-04-05-06").?);
    try std.testing.expect(parseMac("aa:bb:cc:dd:ee") == null);
    try std.testing.expect(parseMac("aa:bb:cc:dd:ee:ff:00") == null);
    try std.testing.expect(parseMac("aa:bb:cc:dd:ee:fg") == null);
    try std.testing.expect(parseMac("a:bb:cc:dd:ee:ff") == null);
    try std.testing.expect(parseMac("") == null);
}

test packet {
    const p = packet(.{ 1, 2, 3, 4, 5, 6 });
    try std.testing.expectEqualSlices(u8, &.{ 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 1, 2 }, p[0..8]);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3, 4, 5, 6 }, p[96..102]);
}

test send {
    _ = &send; // compiled, not run: it would broadcast
}
