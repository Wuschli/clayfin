// SPDX-License-Identifier: GPL-3.0-or-later
//! Glyphs from FreeType, cached in one GL texture. Fonts come from fontconfig,
//! the icons from an icon font (icons.zig).
const std = @import("std");
const c = @import("c");
const icons = @import("icons.zig");
const Icon = icons.Icon;

pub const atlas_size = 2048;
pub const Glyph = struct {
    x: c_int = 0,
    y: c_int = 0,
    w: c_int = 0,
    h: c_int = 0,
    left: c_int = 0,
    top: c_int = 0,
    advance: f32 = 0,
};
/// For an icon, `codepoint` is the icon.
const Key = struct { size: u16, codepoint: u21, icon: bool = false };

var library: c.FT_Library = null;
var fonts: *c.FcFontSet = undefined; // sorted by preference, for fallback
var faces: []c.FT_Face = &.{}; // same order, opened on demand
var cache: std.AutoHashMap(Key, Glyph) = undefined;
var texture: c.GLuint = 0;
// Next free spot in the atlas, filled row by row.
var pen_x: c_int = 0;
var pen_y: c_int = 0;
var row_h: c_int = 0;

const lucide_ttf = @embedFile("lucide.ttf");
/// "name codepoint" per line: the font's glyph names lack Lucide's aliases.
const lucide_names = @embedFile("lucide-codepoints.txt");
var lucide: c.FT_Face = null;
var icon_font: c.FT_Face = null; // from config.yml, if any
const Source = struct { face: c.FT_Face = null, index: c.FT_UInt = 0 };
var sources: std.enums.EnumArray(Icon, Source) = .initFill(.{});

pub fn init(gpa: std.mem.Allocator) !void {
    if (c.FT_Init_FreeType(&library) != 0) return error.FreeType;
    errdefer _ = c.FT_Done_FreeType(library);
    const pattern = c.FcNameParse("sans") orelse return error.Fontconfig;
    defer c.FcPatternDestroy(pattern);
    _ = c.FcConfigSubstitute(null, pattern, c.FcMatchPattern);
    c.FcDefaultSubstitute(pattern);
    var result: c.FcResult = undefined;
    fonts = c.FcFontSort(null, pattern, c.FcTrue, null, &result) orelse return error.Fontconfig;
    errdefer c.FcFontSetDestroy(fonts);
    if (fonts.nfont == 0) return error.NoFont;
    faces = try gpa.alloc(c.FT_Face, @intCast(fonts.nfont));
    errdefer gpa.free(faces);
    @memset(faces, null);
    if (openFace(0) == null) return error.NoFont;

    cache = .init(gpa);
    c.glGenTextures(1, &texture);
    c.glBindTexture(c.GL_TEXTURE_2D, texture);
    c.glTexStorage2D(c.GL_TEXTURE_2D, 1, c.GL_R8, atlas_size, atlas_size);
    c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_MIN_FILTER, c.GL_NEAREST);
    c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_MAG_FILTER, c.GL_NEAREST);
    c.glBindTexture(c.GL_TEXTURE_2D, 0);
}

/// Picks the glyph of every icon: `choices` from `font` (a path; empty: Lucide),
/// anything missing from Lucide.
pub fn initIcons(font: []const u8, choices: []const icons.Choice) !void {
    if (c.FT_New_Memory_Face(library, lucide_ttf.ptr, lucide_ttf.len, 0, &lucide) != 0) return error.IconFont;
    if (font.len > 0) {
        var path: [std.fs.max_path_bytes:0]u8 = undefined;
        const z = std.fmt.bufPrintZ(&path, "{s}", .{font}) catch "";
        if (c.FT_New_Face(library, z.ptr, 0, &icon_font) != 0) {
            std.log.err("icon font {s} cannot be read, using Lucide", .{font});
            icon_font = null;
        }
    }
    for (std.enums.values(Icon)) |which| {
        var source: Source = .{};
        for (choices) |choice| if (choice.icon == which) {
            source = find(icon_font orelse lucide, choice.glyph);
            if (source.index == 0) std.log.warn("icon {t}: no such glyph in the icon font, using Lucide's", .{which});
        };
        // A font that names its glyphs like Lucide needs no list.
        if (source.index == 0 and icon_font != null) source = find(icon_font, .{ .name = icons.lucide.get(which) });
        if (source.index == 0) source = find(lucide, .{ .name = icons.lucide.get(which) });
        if (source.index == 0) std.log.warn("icon {t}: '{s}' is not in Lucide", .{ which, icons.lucide.get(which) });
        sources.set(which, source);
    }
}

fn find(face: c.FT_Face, wanted: icons.Glyph) Source {
    if (face == lucide and wanted == .name) if (icons.codepointIn(lucide_names, wanted.name)) |cp| {
        return .{ .face = face, .index = c.FT_Get_Char_Index(face, cp) };
    };
    const index = switch (wanted) {
        .codepoint => |cp| c.FT_Get_Char_Index(face, cp),
        .name => |name| blk: {
            var buf: [128:0]u8 = undefined;
            const z = std.fmt.bufPrintZ(&buf, "{s}", .{name}) catch break :blk 0;
            break :blk c.FT_Get_Name_Index(face, z.ptr);
        },
    };
    return .{ .face = face, .index = index };
}

pub fn deinit(gpa: std.mem.Allocator) void {
    cache.deinit();
    gpa.free(faces);
    c.FcFontSetDestroy(fonts);
    _ = c.FT_Done_FreeType(library); // also closes the faces
    lucide = null;
    icon_font = null;
    sources = .initFill(.{});
}

pub fn bind() void {
    c.glActiveTexture(c.GL_TEXTURE0);
    c.glBindTexture(c.GL_TEXTURE_2D, texture);
}

fn openFace(index: usize) c.FT_Face {
    if (faces[index] == null) {
        var file: [*c]c.FcChar8 = null;
        var number: c_int = 0;
        if (c.FcPatternGetString(fonts.fonts[index], c.FC_FILE, 0, &file) != c.FcResultMatch) return null;
        _ = c.FcPatternGetInteger(fonts.fonts[index], c.FC_INDEX, 0, &number);
        if (c.FT_New_Face(library, @ptrCast(file), number, &faces[index]) != 0) faces[index] = null;
    }
    return faces[index];
}

fn faceFor(codepoint: u21) c.FT_Face {
    for (0..faces.len) |i| {
        var set: ?*c.FcCharSet = null;
        if (c.FcPatternGetCharSet(fonts.fonts[i], c.FC_CHARSET, 0, &set) != c.FcResultMatch) continue;
        if (c.FcCharSetHasChar(set, codepoint) == 0) continue;
        if (openFace(i)) |face| return face;
    }
    return faces[0]; // draws the "missing" box
}

/// Expects the atlas to be bound if the glyph may be new.
pub fn glyph(size: u16, codepoint: u21) Glyph {
    const key: Key = .{ .size = size, .codepoint = codepoint };
    if (cache.get(key)) |g| return g;
    const g = rasterize(size, codepoint);
    cache.put(key, g) catch {}; // only costs speed
    return g;
}

fn rasterize(size: u16, codepoint: u21) Glyph {
    const face = faceFor(codepoint);
    _ = c.FT_Set_Pixel_Sizes(face, 0, size);
    if (c.FT_Load_Char(face, codepoint, c.FT_LOAD_RENDER) != 0) return .{};
    return store(face.*.glyph);
}

/// Where an icon goes in a box: the glyph, and its origin (on the baseline)
/// counted from the box's top left corner.
pub const Placed = struct { glyph: Glyph, x: f32, y: f32 };

/// The icon's em square fills the box's shorter side, centred.
pub fn icon(which: Icon, w: f32, h: f32) Placed {
    const source = sources.get(which);
    if (source.face == null or source.index == 0) return .{ .glyph = .{}, .x = 0, .y = 0 };
    const size: u16 = @intFromFloat(@max(@round(@min(w, h)), 1));
    const key: Key = .{ .size = size, .codepoint = @intFromEnum(which), .icon = true };
    const face = source.face;
    const g = cache.get(key) orelse blk: {
        _ = c.FT_Set_Pixel_Sizes(face, 0, size);
        // Hinting is made for letters and bends the shapes of icons.
        const g = if (c.FT_Load_Glyph(face, source.index, c.FT_LOAD_RENDER | c.FT_LOAD_NO_HINTING) != 0) Glyph{} else store(face.*.glyph);
        cache.put(key, g) catch {};
        break :blk g;
    };
    const scale = @as(f32, @floatFromInt(size)) / @as(f32, @floatFromInt(face.*.units_per_EM));
    const ascender = @as(f32, @floatFromInt(face.*.ascender)) * scale;
    const cell = @as(f32, @floatFromInt(face.*.ascender - face.*.descender)) * scale;
    return .{ .glyph = g, .x = @round((w - g.advance) / 2), .y = @round((h - cell) / 2 + ascender) };
}

/// Puts the rendered glyph of `slot` into the atlas.
fn store(slot: c.FT_GlyphSlot) Glyph {
    const bitmap = slot.*.bitmap;
    var g: Glyph = .{
        .left = slot.*.bitmap_left,
        .top = slot.*.bitmap_top,
        .advance = @floatFromInt(slot.*.advance.x >> 6),
    };
    const w: c_int = @intCast(bitmap.width);
    const h: c_int = @intCast(bitmap.rows);
    if (w == 0 or h == 0 or w > atlas_size or h > atlas_size or bitmap.pixel_mode != c.FT_PIXEL_MODE_GRAY) return g;

    if (pen_x + w > atlas_size) {
        pen_x = 0;
        pen_y += row_h + 1;
        row_h = 0;
    }
    if (pen_y + h > atlas_size) {
        // Full: start over. Glyphs already drawn this frame are unaffected.
        cache.clearRetainingCapacity();
        pen_x = 0;
        pen_y = 0;
        row_h = 0;
    }
    g.x = pen_x;
    g.y = pen_y;
    g.w = w;
    g.h = h;
    pen_x += w + 1;
    row_h = @max(row_h, h);

    bind();
    c.glBindBuffer(c.GL_PIXEL_UNPACK_BUFFER, 0);
    c.glPixelStorei(c.GL_UNPACK_ALIGNMENT, 1);
    c.glPixelStorei(c.GL_UNPACK_ROW_LENGTH, bitmap.pitch);
    c.glTexSubImage2D(c.GL_TEXTURE_2D, 0, g.x, g.y, w, h, c.GL_RED, c.GL_UNSIGNED_BYTE, bitmap.buffer);
    // mpv expects the GL defaults.
    c.glPixelStorei(c.GL_UNPACK_ALIGNMENT, 4);
    c.glPixelStorei(c.GL_UNPACK_ROW_LENGTH, 0);
    return g;
}

/// Distance from the top of a line to its baseline.
pub fn ascent(size: u16) f32 {
    const face = faces[0];
    const scale = @as(f32, @floatFromInt(size)) / @as(f32, @floatFromInt(face.*.units_per_EM));
    return @round(@as(f32, @floatFromInt(face.*.ascender)) * scale);
}

fn lineHeight(size: u16) f32 {
    const face = faces[0];
    const scale = @as(f32, @floatFromInt(size)) / @as(f32, @floatFromInt(face.*.units_per_EM));
    return @round(@as(f32, @floatFromInt(face.*.ascender - face.*.descender)) * scale);
}

pub fn iterate(slice: c.Clay_StringSlice) std.unicode.Utf8Iterator {
    const bytes = slice.chars[0..@intCast(slice.length)];
    const view = std.unicode.Utf8View.init(bytes) catch std.unicode.Utf8View.initUnchecked("");
    return view.iterator();
}

/// How wide `string` is drawn, in pixels.
pub fn drawnWidth(string: []const u8, size: f32) f32 {
    const px: u16 = @intFromFloat(@max(size, 1));
    var w: f32 = 0;
    const view = std.unicode.Utf8View.init(string) catch return 0;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| w += glyph(px, cp).advance;
    return w;
}

/// Shortens `string` with an ellipsis if it is wider than `max` pixels.
pub fn fit(arena: std.mem.Allocator, string: []const u8, size: f32, max: f32) []const u8 {
    const px: u16 = @intFromFloat(@max(size, 1));
    const room = max - glyph(px, '…').advance;
    var width: f32 = 0;
    var keep: usize = 0; // bytes that fit in front of the ellipsis
    const view = std.unicode.Utf8View.init(string) catch return "";
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| {
        width += glyph(px, cp).advance;
        if (width > max) return std.mem.concat(arena, u8, &.{ string[0..keep], "…" }) catch string[0..keep];
        if (width <= room) keep = it.i;
    }
    return string;
}

pub fn measure(slice: c.Clay_StringSlice, config: [*c]c.Clay_TextElementConfig, _: ?*anyopaque) callconv(.c) c.Clay_Dimensions {
    const size = config.*.fontSize;
    var width: f32 = 0;
    var it = iterate(slice);
    while (it.nextCodepoint()) |cp| width += glyph(size, cp).advance;
    return .{ .width = width, .height = lineHeight(size) };
}
