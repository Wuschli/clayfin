// SPDX-License-Identifier: GPL-3.0-or-later
//! Covers and trickplay tiles: loaded and decoded in the background, kept as
//! GL textures. Most come from the server, those of apps from disk.
const std = @import("std");
const c = @import("c");
const jellyfin = @import("jellyfin.zig");
const apps = @import("apps.zig");
const qr = @import("qr.zig");

pub const Image = struct {
    texture: c.GLuint = 0,
    w: f32 = 0,
    h: f32 = 0,
    state: enum { missing, loading, ready, failed } = .missing,
    last_used: u64 = 0,
    /// The part of the texture that is shown: x, y, width and height, from 0 to 1.
    region: [4]f32 = .{ 0, 0, 1, 1 },
};

const Slot = struct {
    path: []const u8,
    image: *Image,
    done: std.atomic.Value(bool) = .init(false),
    task: std.Io.Future(anyerror!*c.SDL_Surface),
};

pub const Images = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    client: *jellyfin.Client,
    /// Wakes the main loop. Called from the loading threads.
    wake: *const fn () void,
    /// How many are kept.
    max: usize = 96,
    map: std.StringArrayHashMapUnmanaged(*Image) = .empty,
    slots: [4]?Slot = @splat(null),
    frame: u64 = 0,

    pub fn deinit(self: *Images) void {
        for (&self.slots) |*slot| if (slot.*) |*s| {
            if (s.task.cancel(self.io)) |surface| c.SDL_DestroySurface(surface) else |_| {}
        };
        while (self.map.count() > 0) self.remove(0);
        self.map.deinit(self.gpa);
    }

    fn remove(self: *Images, index: usize) void {
        const path = self.map.keys()[index];
        const image = self.map.values()[index];
        self.map.swapRemoveAt(index);
        if (image.texture != 0) c.glDeleteTextures(1, &image.texture);
        self.gpa.destroy(image);
        self.gpa.free(path);
    }

    /// Returns the image once it is there. Asking for it makes it load.
    pub fn get(self: *Images, path: []const u8) ?*Image {
        const image = self.map.get(path) orelse self.add(path) catch return null;
        image.last_used = self.frame;
        return if (image.state == .ready) image else null;
    }

    fn add(self: *Images, path: []const u8) !*Image {
        const key = try self.gpa.dupe(u8, path);
        errdefer self.gpa.free(key);
        const image = try self.gpa.create(Image);
        errdefer self.gpa.destroy(image);
        image.* = .{};
        try self.map.put(self.gpa, key, image);
        return image;
    }

    /// Gives failed images another chance.
    pub fn retry(self: *Images) void {
        for (self.map.values()) |image| {
            if (image.state == .failed) image.state = .missing;
        }
    }

    /// Call after each drawn frame: drops old images, loads those just asked for.
    pub fn endFrame(self: *Images) void {
        while (self.map.count() > self.max) {
            var oldest: ?usize = null;
            for (self.map.values(), 0..) |image, i| {
                if (image.state == .loading or image.last_used == self.frame) continue;
                if (oldest == null or image.last_used < self.map.values()[oldest.?].last_used) oldest = i;
            }
            self.remove(oldest orelse break);
        }
        self.startLoading();
        self.frame += 1;
    }

    fn startLoading(self: *Images) void {
        for (self.map.keys(), self.map.values()) |path, image| {
            if (image.state != .missing or image.last_used != self.frame) continue;
            const slot = for (&self.slots) |*slot| {
                if (slot.* == null) break slot;
            } else return;
            slot.* = .{ .path = path, .image = image, .task = undefined };
            const s = &slot.*.?;
            s.task = self.io.concurrent(load, .{ self, path, &s.done }) catch {
                slot.* = null;
                return;
            };
            image.state = .loading;
        }
    }

    fn load(self: *Images, path: []const u8, done: *std.atomic.Value(bool)) anyerror!*c.SDL_Surface {
        defer {
            done.store(true, .release);
            self.wake();
        }
        const bytes = if (std.mem.startsWith(u8, path, apps.file_prefix))
            try std.Io.Dir.cwd().readFileAlloc(self.io, path[apps.file_prefix.len..], self.gpa, .limited(16 * 1024 * 1024))
        else
            try self.client.image(path);
        defer self.gpa.free(bytes);
        // Trickplay tiles only come as JPEG.
        if (std.mem.startsWith(u8, bytes, "\xff\xd8")) return c.clayfin_load_jpeg(bytes.ptr, bytes.len) orelse error.Decode;
        const stream = c.SDL_IOFromConstMem(bytes.ptr, bytes.len) orelse return error.Decode;
        const surface = c.SDL_LoadPNG_IO(stream, true) orelse return error.Decode;
        defer c.SDL_DestroySurface(surface);
        return c.SDL_ConvertSurface(surface, c.SDL_PIXELFORMAT_RGBA32) orelse error.Decode;
    }

    /// Takes over finished images. Returns true if something changed.
    pub fn poll(self: *Images) bool {
        var changed = false;
        for (&self.slots) |*slot| {
            const s = if (slot.*) |*s| s else continue;
            if (!s.done.load(.acquire)) continue;
            changed = true;
            if (s.task.await(self.io)) |surface| {
                upload(s.image, surface);
                c.SDL_DestroySurface(surface);
            } else |err| {
                std.log.warn("image: {t}", .{err});
                s.image.state = .failed;
            }
            slot.* = null;
        }
        return changed;
    }

    fn upload(image: *Image, surface: *c.SDL_Surface) void {
        uploadPixels(image, surface.w, surface.h, @divExact(surface.pitch, 4), surface.pixels, c.GL_LINEAR);
    }
};

fn uploadPixels(image: *Image, w: c_int, h: c_int, row_length: c_int, pixels: ?*const anyopaque, filter: c.GLint) void {
    c.glGenTextures(1, &image.texture);
    c.glActiveTexture(c.GL_TEXTURE0);
    c.glBindTexture(c.GL_TEXTURE_2D, image.texture);
    c.glBindBuffer(c.GL_PIXEL_UNPACK_BUFFER, 0);
    c.glPixelStorei(c.GL_UNPACK_ROW_LENGTH, row_length);
    c.glTexImage2D(c.GL_TEXTURE_2D, 0, c.GL_RGBA8, w, h, 0, c.GL_RGBA, c.GL_UNSIGNED_BYTE, pixels);
    c.glPixelStorei(c.GL_UNPACK_ROW_LENGTH, 0); // mpv expects the GL defaults
    for ([_]c.GLenum{ c.GL_TEXTURE_MIN_FILTER, c.GL_TEXTURE_MAG_FILTER }) |p| c.glTexParameteri(c.GL_TEXTURE_2D, p, filter);
    for ([_]c.GLenum{ c.GL_TEXTURE_WRAP_S, c.GL_TEXTURE_WRAP_T }) |p| c.glTexParameteri(c.GL_TEXTURE_2D, p, c.GL_CLAMP_TO_EDGE);
    c.glBindTexture(c.GL_TEXTURE_2D, 0);
    image.w = @floatFromInt(w);
    image.h = @floatFromInt(h);
    image.state = .ready;
}

/// Modules of white space around a QR code, as the standard asks.
pub const qr_quiet = 4;

/// Makes `image` show the QR code for `text`, one texel per module, with the
/// quiet zone; it stays sharp when scaled. Replaces what it showed.
pub fn setQr(image: *Image, text: []const u8) error{TooLong}!void {
    const code = try qr.encode(text);
    dropTexture(image);
    const n = @as(usize, code.size) + 2 * qr_quiet;
    var pixels: [(qr.max_size + 2 * qr_quiet) * (qr.max_size + 2 * qr_quiet)][4]u8 = undefined;
    for (0..n) |y| for (0..n) |x| {
        const inside = x >= qr_quiet and y >= qr_quiet and x < n - qr_quiet and y < n - qr_quiet;
        const dark = inside and code.get(x - qr_quiet, y - qr_quiet);
        const v: u8 = if (dark) 0 else 255;
        pixels[y * n + x] = .{ v, v, v, 255 };
    };
    uploadPixels(image, @intCast(n), @intCast(n), 0, &pixels, c.GL_NEAREST);
}

/// Frees what `setQr` made.
pub fn dropTexture(image: *Image) void {
    if (image.texture != 0) c.glDeleteTextures(1, &image.texture);
    image.* = .{};
}
