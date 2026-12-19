// SPDX-License-Identifier: GPL-3.0-or-later
//! Shorthands for declaring Clay elements.
const std = @import("std");
const c = @import("c");
const renderer = @import("renderer.zig");
const Icon = @import("icons.zig").Icon;

pub const white = c.Clay_Color{ .r = 255, .g = 255, .b = 255, .a = 255 };
pub const grey = c.Clay_Color{ .r = 170, .g = 170, .b = 180, .a = 255 };
pub const accent = c.Clay_Color{ .r = 0, .g = 164, .b = 220, .a = 255 };
pub const dim = c.Clay_Color{ .r = 60, .g = 60, .b = 70, .a = 220 };
/// Under the mouse.
pub const hover = c.Clay_Color{ .r = 105, .g = 105, .b = 120, .a = 255 };
pub const panel = c.Clay_Color{ .r = 24, .g = 24, .b = 30, .a = 235 };
pub const none = std.mem.zeroes(c.Clay_Color);

pub fn fixed(v: f32) c.Clay_SizingAxis {
    var a = std.mem.zeroes(c.Clay_SizingAxis);
    a.type = c.CLAY__SIZING_TYPE_FIXED;
    a.size.minMax = .{ .min = v, .max = v };
    return a;
}

pub fn box(width: f32, height: f32, color: c.Clay_Color, radius: f32) c.Clay_ElementDeclaration {
    var d = std.mem.zeroes(c.Clay_ElementDeclaration);
    d.layout.sizing.width = fixed(width);
    d.layout.sizing.height = fixed(height);
    d.backgroundColor = color;
    d.cornerRadius = .{ .topLeft = radius, .topRight = radius, .bottomLeft = radius, .bottomRight = radius };
    return d;
}

pub fn open(decl: c.Clay_ElementDeclaration) void {
    c.Clay__OpenElement();
    c.Clay__ConfigureOpenElement(decl);
}

pub fn close() void {
    c.Clay__CloseElement();
}

pub fn leaf(d: c.Clay_ElementDeclaration) void {
    open(d);
    close();
}

/// An icon of the icon font, `size` pixels square.
pub fn icon(which: Icon, size: f32, color: c.Clay_Color) void {
    var d = box(size, size, color, 0);
    renderer.icon(&d, which);
    leaf(d);
}

/// Lets the rectangle `d` fade out towards its edges over the width of its
/// corner radius.
pub fn fadeOut(d: *c.Clay_ElementDeclaration) void {
    d.userData = &renderer.soft;
}

/// `string` must stay valid until the frame is drawn.
pub fn text(string: []const u8, size: f32, color: c.Clay_Color) void {
    textWith(string, size, color, null);
}

/// The same with a dark outline, for text straight on a video.
pub fn outlinedText(string: []const u8, size: f32, color: c.Clay_Color) void {
    textWith(string, size, color, &renderer.outlined);
}

fn textWith(string: []const u8, size: f32, color: c.Clay_Color, user_data: ?*anyopaque) void {
    var config = std.mem.zeroes(c.Clay_TextElementConfig);
    config.fontSize = @intFromFloat(@max(size, 1));
    config.textColor = color;
    config.wrapMode = c.CLAY_TEXT_WRAP_NONE;
    config.userData = user_data;
    c.Clay__OpenTextElement(
        .{ .isStaticallyAllocated = false, .length = @intCast(string.len), .chars = string.ptr },
        c.Clay__StoreTextElementConfig(config),
    );
}

/// Clay's limit.
const max_clips = 10;
/// The box outside of which nothing is drawn right now.
pub var clip: ?usize = null;
pub var clip_count: usize = 0;
pub var clip_parents: [max_clips]?usize = undefined;

/// Before the elements are declared.
pub fn begin() void {
    clip = null;
    clip_count = 0;
}

pub fn canClip() bool {
    return clip_count < max_clips;
}

/// Cuts off the content, which is moved by (x, y) pixels. Needs `canClip`.
pub fn openClip(decl: c.Clay_ElementDeclaration, x: f32, y: f32) void {
    var d = decl;
    d.id = clipId(clip_count);
    // Whole pixels, because glyphs are placed there as well.
    d.clip = .{ .horizontal = true, .vertical = true, .childOffset = .{ .x = @round(x), .y = @round(y) } };
    clip_parents[clip_count] = clip;
    clip = clip_count;
    clip_count += 1;
    open(d);
}

pub fn closeClip() void {
    clip = clip_parents[clip.?];
    close();
}

pub fn clipId(index: usize) c.Clay_ElementId {
    return id("clip", index);
}

pub fn id(name: []const u8, index: usize) c.Clay_ElementId {
    return c.Clay__HashString(.{ .isStaticallyAllocated = true, .length = @intCast(name.len), .chars = name.ptr }, @intCast(index), 0);
}
