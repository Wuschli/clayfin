//! Shorthands for declaring Clay elements.
const std = @import("std");
const c = @import("c");

pub const white = c.Clay_Color{ .r = 255, .g = 255, .b = 255, .a = 255 };
pub const grey = c.Clay_Color{ .r = 170, .g = 170, .b = 180, .a = 255 };
pub const accent = c.Clay_Color{ .r = 0, .g = 164, .b = 220, .a = 255 };
pub const dim = c.Clay_Color{ .r = 60, .g = 60, .b = 70, .a = 220 };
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

/// `string` must stay valid until the frame is drawn.
pub fn text(string: []const u8, size: f32, color: c.Clay_Color) void {
    var config = std.mem.zeroes(c.Clay_TextElementConfig);
    config.fontSize = @intFromFloat(@max(size, 1));
    config.textColor = color;
    config.wrapMode = c.CLAY_TEXT_WRAP_NONE;
    c.Clay__OpenTextElement(
        .{ .isStaticallyAllocated = false, .length = @intCast(string.len), .chars = string.ptr },
        c.Clay__StoreTextElementConfig(config),
    );
}
