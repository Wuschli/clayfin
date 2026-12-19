// SPDX-License-Identifier: GPL-3.0-or-later
//! Minimal Clay renderer: rounded rectangles, images, text and icons, one draw
//! call per quad.
const std = @import("std");
const c = @import("c");
const text = @import("text.zig");
const Icon = @import("icons.zig").Icon;
const Image = @import("images.zig").Image;

const vs =
    \\#version 300 es
    \\uniform vec4 rect; uniform vec2 screen; uniform vec4 uv;
    \\out vec2 local; out vec2 tex;
    \\void main() {
    \\  vec2 q = vec2(gl_VertexID & 1, gl_VertexID >> 1);
    \\  local = (q - 0.5) * rect.zw;
    \\  tex = uv.xy + q * uv.zw;
    \\  vec2 p = (rect.xy + q * rect.zw) / screen * 2.0 - 1.0;
    \\  gl_Position = vec4(p.x, -p.y, 0.0, 1.0);
    \\}
;
const fs =
    \\#version 300 es
    \\precision highp float;
    \\uniform vec4 rect; uniform vec4 color; uniform float radius; uniform bool soft;
    \\uniform bool glyph; uniform bool image; uniform sampler2D atlas;
    \\in vec2 local; in vec2 tex; out vec4 frag;
    \\void main() {
    \\  if (glyph) { frag = vec4(color.rgb, color.a * texture(atlas, tex).r); return; }
    \\  vec2 d = abs(local) - rect.zw * 0.5 + radius;
    \\  float dist = length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - radius;
    \\  vec4 fill = image ? texture(atlas, tex) : color;
    \\  float cover = soft ? 1.0 - smoothstep(-radius, 0.0, dist) : clamp(0.5 - dist, 0.0, 1.0);
    \\  frag = vec4(fill.rgb, fill.a * cover);
    \\}
;

var program: c.GLuint = 0;
var vao: c.GLuint = 0;
var u_rect: c.GLint = 0;
var u_screen: c.GLint = 0;
var u_color: c.GLint = 0;
var u_radius: c.GLint = 0;
var u_uv: c.GLint = 0;
var u_glyph: c.GLint = 0;
var u_image: c.GLint = 0;
var u_soft: c.GLint = 0;

fn compile(kind: c.GLenum, src: [*:0]const u8) !c.GLuint {
    const s = c.glCreateShader(kind);
    var ptr: [*c]const u8 = src;
    c.glShaderSource(s, 1, &ptr, null);
    c.glCompileShader(s);
    var ok: c.GLint = 0;
    c.glGetShaderiv(s, c.GL_COMPILE_STATUS, &ok);
    if (ok == 0) return error.ShaderCompile;
    return s;
}

pub fn init() !void {
    program = c.glCreateProgram();
    c.glAttachShader(program, try compile(c.GL_VERTEX_SHADER, vs));
    c.glAttachShader(program, try compile(c.GL_FRAGMENT_SHADER, fs));
    c.glLinkProgram(program);
    var ok: c.GLint = 0;
    c.glGetProgramiv(program, c.GL_LINK_STATUS, &ok);
    if (ok == 0) return error.ShaderLink;
    u_rect = c.glGetUniformLocation(program, "rect");
    u_screen = c.glGetUniformLocation(program, "screen");
    u_color = c.glGetUniformLocation(program, "color");
    u_radius = c.glGetUniformLocation(program, "radius");
    u_uv = c.glGetUniformLocation(program, "uv");
    u_glyph = c.glGetUniformLocation(program, "glyph");
    u_image = c.glGetUniformLocation(program, "image");
    u_soft = c.glGetUniformLocation(program, "soft");
    c.glGenVertexArrays(1, &vao);
}

/// A glyph of the atlas with its origin at (x, y).
fn drawGlyph(g: text.Glyph, x: f32, y: f32) void {
    if (g.w == 0) return;
    const scale = 1.0 / @as(f32, text.atlas_size);
    const gw: f32 = @floatFromInt(g.w);
    const gh: f32 = @floatFromInt(g.h);
    c.glUniform4f(u_rect, x + @as(f32, @floatFromInt(g.left)), y - @as(f32, @floatFromInt(g.top)), gw, gh);
    c.glUniform4f(u_uv, @as(f32, @floatFromInt(g.x)) * scale, @as(f32, @floatFromInt(g.y)) * scale, gw * scale, gh * scale);
    c.glDrawArrays(c.GL_TRIANGLE_STRIP, 0, 4);
}

/// Marks a text element (`userData`) that gets a dark outline, for text
/// straight on a video, which may be bright where the text is.
pub var outlined: u8 = 0;

/// Marks a rectangle (`userData`) that fades out towards its edges over the
/// width of its corner radius instead of ending sharply: a shade behind
/// text that lies over pictures.
pub var soft: u8 = 0;

/// The eight directions of the outline, drawn under the text.
const around = [_][2]f32{ .{ -1, -1 }, .{ 0, -1 }, .{ 1, -1 }, .{ -1, 0 }, .{ 1, 0 }, .{ -1, 1 }, .{ 0, 1 }, .{ 1, 1 } };

fn drawText(b: c.Clay_BoundingBox, data: c.Clay_TextRenderData, outline: bool) void {
    c.glUniform1i(u_glyph, 1);
    // Whole pixels keep the glyphs sharp.
    const baseline = @round(b.y) + text.ascent(data.fontSize);
    if (outline) {
        // Faint per copy: where they overlap, at the stroke, it adds up.
        c.glUniform4f(u_color, 0, 0, 0, 0.3 * data.textColor.a / 255);
        const r = @max(@round(@as(f32, @floatFromInt(data.fontSize)) / 16), 1);
        for (around) |d| drawLine(b.x + d[0] * r, baseline + d[1] * r, data);
    }
    const col = data.textColor;
    c.glUniform4f(u_color, col.r / 255, col.g / 255, col.b / 255, col.a / 255);
    drawLine(b.x, baseline, data);
    c.glUniform1i(u_glyph, 0);
}

fn drawLine(left: f32, baseline: f32, data: c.Clay_TextRenderData) void {
    var x = @round(left);
    var it = text.iterate(data.stringContents);
    while (it.nextCodepoint()) |cp| {
        const g = text.glyph(data.fontSize, cp);
        drawGlyph(g, x, baseline);
        x += g.advance;
    }
}

/// A custom element: its `customData` points to the icon, see `icon`.
fn drawIcon(b: c.Clay_BoundingBox, data: c.Clay_CustomRenderData) void {
    const which: *const Icon = @ptrCast(@alignCast(data.customData orelse return));
    const col = data.backgroundColor;
    c.glUniform4f(u_color, col.r / 255, col.g / 255, col.b / 255, col.a / 255);
    c.glUniform1i(u_glyph, 1);
    const placed = text.icon(which.*, b.width, b.height);
    drawGlyph(placed.glyph, @round(b.x) + placed.x, @round(b.y) + placed.y);
    c.glUniform1i(u_glyph, 0);
}

const all_icons = std.enums.values(Icon);

/// Lets a custom element `d` show `which` in its background color.
pub fn icon(d: *c.Clay_ElementDeclaration, which: Icon) void {
    d.custom.customData = @constCast(&all_icons[@intFromEnum(which)]);
}

fn drawImage(b: c.Clay_BoundingBox, data: c.Clay_ImageRenderData) void {
    const image: *const Image = @ptrCast(@alignCast(data.imageData));
    // Fill the box and cut off what sticks out.
    const scale = @max(b.width / image.w, b.height / image.h);
    const u = b.width / (image.w * scale);
    const v = b.height / (image.h * scale);
    c.glBindTexture(c.GL_TEXTURE_2D, image.texture);
    c.glUniform1i(u_image, 1);
    c.glUniform4f(u_rect, b.x, b.y, b.width, b.height);
    const r = image.region;
    c.glUniform4f(u_uv, r[0] + r[2] * (1 - u) / 2, r[1] + r[3] * (1 - v) / 2, r[2] * u, r[3] * v);
    c.glUniform1f(u_radius, data.cornerRadius.topLeft);
    c.glDrawArrays(c.GL_TRIANGLE_STRIP, 0, 4);
    c.glUniform1i(u_image, 0);
    text.bind();
}

fn intersect(a: c.Clay_BoundingBox, b: c.Clay_BoundingBox) c.Clay_BoundingBox {
    const x = @max(a.x, b.x);
    const y = @max(a.y, b.y);
    return .{
        .x = x,
        .y = y,
        .width = @max(@min(a.x + a.width, b.x + b.width) - x, 0),
        .height = @max(@min(a.y + a.height, b.y + b.height) - y, 0),
    };
}

fn scissor(b: c.Clay_BoundingBox, h: c_int) void {
    const left: c_int = @intFromFloat(@round(b.x));
    const top: c_int = @intFromFloat(@round(b.y));
    const right: c_int = @intFromFloat(@round(b.x + b.width));
    const bottom: c_int = @intFromFloat(@round(b.y + b.height));
    c.glEnable(c.GL_SCISSOR_TEST);
    c.glScissor(left, h - bottom, right - left, bottom - top); // OpenGL counts from below
}

pub fn draw(cmds: c.Clay_RenderCommandArray, w: c_int, h: c_int) void {
    // mpv leaves GL state behind, so set everything we rely on.
    c.glBindFramebuffer(c.GL_FRAMEBUFFER, 0);
    c.glViewport(0, 0, w, h);
    c.glDisable(c.GL_SCISSOR_TEST);
    c.glDisable(c.GL_DEPTH_TEST);
    c.glDisable(c.GL_CULL_FACE);
    c.glEnable(c.GL_BLEND);
    c.glBlendEquation(c.GL_FUNC_ADD);
    // Premultiplied alpha in the window, for a transparent one (overlay.zig).
    c.glBlendFuncSeparate(c.GL_SRC_ALPHA, c.GL_ONE_MINUS_SRC_ALPHA, c.GL_ONE, c.GL_ONE_MINUS_SRC_ALPHA);
    c.glUseProgram(program);
    c.glBindVertexArray(vao);
    text.bind();
    c.glUniform2f(u_screen, @floatFromInt(w), @floatFromInt(h));

    const len: usize = @intCast(cmds.length);
    // Clipped areas lie within each other.
    var clips: [16]c.Clay_BoundingBox = undefined;
    var depth: usize = 0;
    for (cmds.internalArray[0..len]) |cmd| {
        if (cmd.commandType == c.CLAY_RENDER_COMMAND_TYPE_SCISSOR_START and depth < clips.len) {
            clips[depth] = if (depth > 0) intersect(clips[depth - 1], cmd.boundingBox) else cmd.boundingBox;
            scissor(clips[depth], h);
            depth += 1;
            continue;
        }
        if (cmd.commandType == c.CLAY_RENDER_COMMAND_TYPE_SCISSOR_END and depth > 0) {
            depth -= 1;
            if (depth > 0) scissor(clips[depth - 1], h) else c.glDisable(c.GL_SCISSOR_TEST);
            continue;
        }
        if (cmd.commandType == c.CLAY_RENDER_COMMAND_TYPE_TEXT) {
            drawText(cmd.boundingBox, cmd.renderData.text, cmd.userData == @as(?*anyopaque, &outlined));
            continue;
        }
        if (cmd.commandType == c.CLAY_RENDER_COMMAND_TYPE_IMAGE) {
            drawImage(cmd.boundingBox, cmd.renderData.image);
            continue;
        }
        if (cmd.commandType == c.CLAY_RENDER_COMMAND_TYPE_CUSTOM) {
            drawIcon(cmd.boundingBox, cmd.renderData.custom);
            continue;
        }
        if (cmd.commandType != c.CLAY_RENDER_COMMAND_TYPE_RECTANGLE) continue;
        const b = cmd.boundingBox;
        const col = cmd.renderData.rectangle.backgroundColor;
        const radius = cmd.renderData.rectangle.cornerRadius.topLeft;
        c.glUniform4f(u_rect, b.x, b.y, b.width, b.height);
        c.glUniform4f(u_color, col.r / 255, col.g / 255, col.b / 255, col.a / 255);
        c.glUniform1f(u_radius, radius);
        const fades = cmd.userData == @as(?*anyopaque, &soft);
        if (fades) c.glUniform1i(u_soft, 1);
        c.glDrawArrays(c.GL_TRIANGLE_STRIP, 0, 4);
        if (fades) c.glUniform1i(u_soft, 0);
    }
    c.glDisable(c.GL_SCISSOR_TEST);
    c.glBindTexture(c.GL_TEXTURE_2D, 0);
    c.glBindVertexArray(0);
    c.glUseProgram(0);
}
