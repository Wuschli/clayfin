// SPDX-License-Identifier: GPL-3.0-or-later
//! QR codes for short texts, such as an address for the phone: byte mode,
//! error correction level M, versions 1 to 10 (up to 213 bytes). Follows
//! ISO/IEC 18004; no allocation.
const std = @import("std");

pub const max_version = 10;
pub const max_size = 17 + 4 * max_version;
/// Data and error correction codewords of version 10.
const max_codewords = 346;

pub const Code = struct {
    version: u8,
    /// Modules per side, without the quiet zone.
    size: u8,
    /// Row by row, true is dark.
    modules: [max_size * max_size]bool,

    pub fn get(self: *const Code, x: usize, y: usize) bool {
        return self.modules[y * self.size + x];
    }

    fn set(self: *Code, x: usize, y: usize, dark: bool) void {
        self.modules[y * self.size + x] = dark;
    }
};

/// Level M: error correction codewords per block, and blocks, by version.
const ecc_per_block = [_]u8{ 0, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26 };
const blocks = [_]u8{ 0, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5 };

pub fn encode(text: []const u8) error{TooLong}!Code {
    const version = for (1..max_version + 1) |v| {
        if (dataBits(text.len, v) <= dataCodewords(v) * 8) break v;
    } else return error.TooLong;

    var data: [max_codewords]u8 = @splat(0);
    const data_len = dataCodewords(version);
    var bits: Bits = .{ .buf = &data };
    bits.put(0b0100, 4); // byte mode
    bits.put(text.len, countBits(version));
    for (text) |byte| bits.put(byte, 8);
    bits.put(0, @min(4, data_len * 8 - bits.len)); // terminator
    bits.len = std.mem.alignForward(usize, bits.len, 8);
    var pad: u8 = 0xEC;
    for (bits.len / 8..data_len) |i| {
        data[i] = pad;
        pad ^= 0xEC ^ 0x11;
    }

    var codewords: [max_codewords]u8 = undefined;
    const total = interleave(version, data[0..data_len], &codewords);

    var base: Code = .{ .version = @intCast(version), .size = @intCast(17 + 4 * version), .modules = @splat(false) };
    var function: [max_size * max_size]bool = @splat(false);
    drawFunctionPatterns(&base, &function);
    drawCodewords(&base, &function, codewords[0..total]);

    var best: Code = undefined;
    var best_penalty: u32 = std.math.maxInt(u32);
    for (0..8) |m| {
        var code = base;
        const mask: u3 = @intCast(m);
        applyMask(&code, &function, mask);
        drawFormat(&code, mask);
        const p = penalty(&code);
        if (p < best_penalty) {
            best = code;
            best_penalty = p;
        }
    }
    return best;
}

fn countBits(version: usize) u5 {
    return if (version < 10) 8 else 16;
}

fn dataBits(len: usize, version: usize) usize {
    return 4 + countBits(version) + 8 * len;
}

/// Modules for data and error correction, without remainder bits.
fn rawCodewords(version: usize) usize {
    var modules = (16 * version + 128) * version + 64;
    if (version >= 2) {
        const align_count = version / 7 + 2;
        modules -= (25 * align_count - 10) * align_count - 55;
        if (version >= 7) modules -= 36;
    }
    return modules / 8;
}

fn dataCodewords(version: usize) usize {
    return rawCodewords(version) - @as(usize, ecc_per_block[version]) * blocks[version];
}

const Bits = struct {
    buf: []u8,
    len: usize = 0,

    fn put(self: *Bits, value: usize, count: u5) void {
        var i = count;
        while (i > 0) {
            i -= 1;
            if ((value >> i) & 1 == 1) self.buf[self.len / 8] |= @as(u8, 0x80) >> @intCast(self.len % 8);
            self.len += 1;
        }
    }
};

/// Splits the data into blocks, adds error correction to each and interleaves
/// them. Returns the number of codewords.
fn interleave(version: usize, data: []const u8, out: []u8) usize {
    const count: usize = blocks[version];
    const ecc_len: usize = ecc_per_block[version];
    const raw = rawCodewords(version);
    const short_count = count - raw % count;
    const short_len = raw / count; // data and ecc of a short block
    var divisor: [30]u8 = undefined;
    reedSolomonDivisor(divisor[0..ecc_len]);

    var ecc: [10][30]u8 = undefined;
    var starts: [10]usize = undefined;
    var start: usize = 0;
    for (0..count) |b| {
        const len = short_len - ecc_len + @intFromBool(b >= short_count);
        starts[b] = start;
        reedSolomonRemainder(data[start..][0..len], divisor[0..ecc_len], ecc[b][0..ecc_len]);
        start += len;
    }
    var n: usize = 0;
    for (0..short_len - ecc_len + 1) |i| {
        for (0..count) |b| {
            if (i == short_len - ecc_len and b < short_count) continue;
            out[n] = data[starts[b] + i];
            n += 1;
        }
    }
    for (0..ecc_len) |i| {
        for (0..count) |b| {
            out[n] = ecc[b][i];
            n += 1;
        }
    }
    std.debug.assert(n == raw);
    return n;
}

fn gfMul(x: u8, y: u8) u8 {
    var z: u16 = 0;
    var i: u4 = 8;
    while (i > 0) {
        i -= 1;
        z = (z << 1) ^ ((z >> 7) * 0x11D);
        z ^= ((y >> @intCast(i)) & 1) * @as(u16, x);
    }
    return @intCast(z & 0xFF);
}

/// Coefficients of the generator polynomial, highest first, without the
/// leading 1.
fn reedSolomonDivisor(out: []u8) void {
    @memset(out, 0);
    out[out.len - 1] = 1;
    var root: u8 = 1;
    for (0..out.len) |_| {
        for (out, 0..) |*coef, j| {
            coef.* = gfMul(coef.*, root);
            if (j + 1 < out.len) coef.* ^= out[j + 1];
        }
        root = gfMul(root, 0x02);
    }
}

fn reedSolomonRemainder(data: []const u8, divisor: []const u8, out: []u8) void {
    @memset(out, 0);
    for (data) |byte| {
        const factor = byte ^ out[0];
        std.mem.copyForwards(u8, out[0 .. out.len - 1], out[1..]);
        out[out.len - 1] = 0;
        for (out, divisor) |*o, d| o.* ^= gfMul(d, factor);
    }
}

fn drawFunctionPatterns(code: *Code, function: []bool) void {
    const size: usize = code.size;
    const Mark = struct {
        code: *Code,
        function: []bool,
        fn at(self: @This(), x: usize, y: usize, dark: bool) void {
            self.code.set(x, y, dark);
            self.function[y * self.code.size + x] = true;
        }
    };
    const mark: Mark = .{ .code = code, .function = function };

    for (0..size) |i| {
        mark.at(6, i, i % 2 == 0);
        mark.at(i, 6, i % 2 == 0);
    }
    // Finders with their separators.
    for ([_][2]usize{ .{ 3, 3 }, .{ size - 4, 3 }, .{ 3, size - 4 } }) |center| {
        for (0..9) |dy| for (0..9) |dx| {
            const x = @as(isize, @intCast(center[0] + dx)) - 4;
            const y = @as(isize, @intCast(center[1] + dy)) - 4;
            if (x < 0 or y < 0 or x >= size or y >= size) continue;
            const dist = @max(@abs(@as(isize, @intCast(dx)) - 4), @abs(@as(isize, @intCast(dy)) - 4));
            mark.at(@intCast(x), @intCast(y), dist != 2 and dist != 4);
        };
    }
    // Alignment patterns.
    var positions: [7]usize = undefined;
    const found = alignmentPositions(code.version, &positions);
    for (found, 0..) |ay, i| for (found, 0..) |ax, j| {
        const corner = (i == 0 and j == 0) or (i == 0 and j == found.len - 1) or (i == found.len - 1 and j == 0);
        if (corner) continue;
        for (0..5) |dy| for (0..5) |dx| {
            const dist = @max(@abs(@as(isize, @intCast(dx)) - 2), @abs(@as(isize, @intCast(dy)) - 2));
            mark.at(ax + dx - 2, ay + dy - 2, dist != 1);
        };
    };
    // Reserve the format areas (drawn per mask) and the dark module.
    for (0..9) |i| {
        function[8 * size + i] = true;
        function[i * size + 8] = true;
    }
    for (0..8) |i| {
        function[8 * size + size - 1 - i] = true;
        function[(size - 1 - i) * size + 8] = true;
    }
    mark.at(8, size - 8, true);
    // Version information.
    if (code.version >= 7) {
        var rem: u32 = code.version;
        for (0..12) |_| rem = (rem << 1) ^ ((rem >> 11) * 0x1F25);
        const bits = @as(u32, code.version) << 12 | rem;
        for (0..18) |i| {
            const dark = (bits >> @intCast(i)) & 1 == 1;
            const a = size - 11 + i % 3;
            const b = i / 3;
            mark.at(a, b, dark);
            mark.at(b, a, dark);
        }
    }
}

fn alignmentPositions(version: usize, out: *[7]usize) []const usize {
    if (version == 1) return out[0..0];
    const count = version / 7 + 2;
    const step = (version * 4 + count * 2 + 1) / (count * 2 - 2) * 2;
    out[0] = 6;
    var pos = version * 4 + 10;
    var i = count - 1;
    while (i >= 1) : (i -= 1) {
        out[i] = pos;
        pos -= step;
    }
    return out[0..count];
}

fn drawCodewords(code: *Code, function: []const bool, data: []const u8) void {
    const size: usize = code.size;
    var i: usize = 0;
    var right: usize = size - 1;
    while (right >= 1) {
        if (right == 6) right = 5;
        for (0..size) |vert| for (0..2) |j| {
            const x = right - j;
            const upward = (right + 1) & 2 == 0;
            const y = if (upward) size - 1 - vert else vert;
            if (function[y * size + x] or i >= data.len * 8) continue;
            code.set(x, y, (data[i / 8] >> @intCast(7 - i % 8)) & 1 == 1);
            i += 1;
        };
        if (right < 2) break;
        right -= 2;
    }
}

fn applyMask(code: *Code, function: []const bool, mask: u3) void {
    const size: usize = code.size;
    for (0..size) |y| for (0..size) |x| {
        if (function[y * size + x]) continue;
        const flip = switch (mask) {
            0 => (x + y) % 2 == 0,
            1 => y % 2 == 0,
            2 => x % 3 == 0,
            3 => (x + y) % 3 == 0,
            4 => (x / 3 + y / 2) % 2 == 0,
            5 => x * y % 2 + x * y % 3 == 0,
            6 => (x * y % 2 + x * y % 3) % 2 == 0,
            7 => ((x + y) % 2 + x * y % 3) % 2 == 0,
        };
        if (flip) code.set(x, y, !code.get(x, y));
    };
}

fn drawFormat(code: *Code, mask: u3) void {
    const size: usize = code.size;
    const data: u32 = mask; // level M is 00
    var rem = data;
    for (0..10) |_| rem = (rem << 1) ^ ((rem >> 9) * 0x537);
    const bits = (data << 10 | rem) ^ 0x5412;
    const bit = struct {
        fn of(b: u32, i: usize) bool {
            return (b >> @intCast(i)) & 1 == 1;
        }
    }.of;
    for (0..6) |i| code.set(8, i, bit(bits, i));
    code.set(8, 7, bit(bits, 6));
    code.set(8, 8, bit(bits, 7));
    code.set(7, 8, bit(bits, 8));
    for (9..15) |i| code.set(14 - i, 8, bit(bits, i));
    for (0..8) |i| code.set(size - 1 - i, 8, bit(bits, i));
    for (8..15) |i| code.set(8, size - 15 + i, bit(bits, i));
}

/// The penalty of ISO/IEC 18004 section 7.8.3: lower reads better.
fn penalty(code: *const Code) u32 {
    const size: usize = code.size;
    var result: u32 = 0;
    var dark: usize = 0;
    for (0..2) |dir| for (0..size) |a| {
        var run: usize = 0;
        var last = false;
        var line: [max_size]bool = undefined;
        for (0..size) |b| {
            const m = if (dir == 0) code.get(b, a) else code.get(a, b);
            line[b] = m;
            if (dir == 0 and m) dark += 1;
            if (b > 0 and m == last) {
                run += 1;
            } else {
                if (run >= 5) result += @intCast(run - 2);
                run = 1;
                last = m;
            }
        }
        if (run >= 5) result += @intCast(run - 2);
        result += finderLike(line[0..size]);
    };
    for (0..size - 1) |y| for (0..size - 1) |x| {
        const m = code.get(x, y);
        if (m == code.get(x + 1, y) and m == code.get(x, y + 1) and m == code.get(x + 1, y + 1)) result += 3;
    };
    const total = size * size;
    const diff = @max(dark * 20, total * 10) - @min(dark * 20, total * 10);
    const k = (diff + total - 1) / total - 1;
    result += @intCast(k * 10);
    return result;
}

/// 40 for each 1:1:3:1:1 pattern with 4 light modules on one side; outside
/// the code counts as light.
fn finderLike(line: []const bool) u32 {
    const pattern = [_]bool{ true, false, true, true, true, false, true };
    var result: u32 = 0;
    var i: usize = 0;
    while (i + pattern.len <= line.len) : (i += 1) {
        if (!std.mem.eql(bool, line[i..][0..pattern.len], &pattern)) continue;
        if (lightRun(line, @as(isize, @intCast(i)) - 4, 4) or lightRun(line, @intCast(i + pattern.len), 4)) result += 40;
    }
    return result;
}

fn lightRun(line: []const bool, from: isize, len: usize) bool {
    for (0..len) |k| {
        const at = from + @as(isize, @intCast(k));
        if (at >= 0 and at < line.len and line[@intCast(at)]) return false;
    }
    return true;
}

test "sizes and capacity" {
    try std.testing.expectEqual(16, dataCodewords(1));
    try std.testing.expectEqual(216, dataCodewords(10));
    try std.testing.expectEqual(346, rawCodewords(10));
    try std.testing.expectEqual(21, (try encode("hello")).size);
    try std.testing.expectEqual(10, (try encode("x" ** 213)).version);
    try std.testing.expectError(error.TooLong, encode("x" ** 214));
}

test "alignment positions" {
    var buf: [7]usize = undefined;
    try std.testing.expectEqualSlices(usize, &.{ 6, 18 }, alignmentPositions(2, &buf));
    try std.testing.expectEqualSlices(usize, &.{ 6, 22, 38 }, alignmentPositions(7, &buf));
    try std.testing.expectEqualSlices(usize, &.{ 6, 28, 50 }, alignmentPositions(10, &buf));
}

test "reed-solomon example of the standard" {
    // ISO/IEC 18004 annex I: "01234567", version 1-M.
    const data = [_]u8{ 0x10, 0x20, 0x0C, 0x56, 0x61, 0x80, 0xEC, 0x11, 0xEC, 0x11, 0xEC, 0x11, 0xEC, 0x11, 0xEC, 0x11 };
    var divisor: [10]u8 = undefined;
    reedSolomonDivisor(&divisor);
    var ecc: [10]u8 = undefined;
    reedSolomonRemainder(&data, &divisor, &ecc);
    try std.testing.expectEqualSlices(u8, &.{ 0xA5, 0x24, 0xD4, 0xC1, 0xED, 0x36, 0xC7, 0x87, 0x2C, 0x55 }, &ecc);
}

test "same modules as qrencode" {
    // `qrencode -8 -l M -m 0 -t ASCII hello`, which chose mask 7.
    const rows = [_]*const [21]u8{
        "111111100110001111111",
        "100000100110001000001",
        "101110100100101011101",
        "101110100011001011101",
        "101110100110101011101",
        "100000101001101000001",
        "111111101010101111111",
        "000000000001100000000",
        "100101101100010100000",
        "001011000010001000011",
        "000110111100110001101",
        "111011001001000001011",
        "011010110010101010000",
        "000000001101000110101",
        "111111100010010101110",
        "100000101011110110000",
        "101110100001001110001",
        "101110101101000101111",
        "101110100110100010101",
        "100000100110011000000",
        "111111101111100101010",
    };
    var code = try encode("hello");
    var function: [max_size * max_size]bool = @splat(false);
    var scratch = code;
    drawFunctionPatterns(&scratch, &function);
    const chosen = for (0..8) |m| {
        var copy = code;
        drawFormat(&copy, @intCast(m));
        if (std.mem.eql(bool, &copy.modules, &code.modules)) break m;
    } else unreachable;
    applyMask(&code, &function, @intCast(chosen));
    applyMask(&code, &function, 7);
    drawFormat(&code, 7);
    for (rows, 0..) |row, y| for (row, 0..) |ch, x| try std.testing.expectEqual(ch == '1', code.get(x, y));
}
