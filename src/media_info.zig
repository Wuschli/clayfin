// SPDX-License-Identifier: GPL-3.0-or-later
//! Technical details of a video file, like "Media Info" in Jellyfin's web client.
const std = @import("std");
const c = @import("c");
const ui = @import("ui.zig");
const fit = @import("text.zig").fit;
const mouse = @import("mouse.zig");
const Scroll = @import("scroll.zig").Scroll;
const Action = @import("keymap.zig").Action;

/// As sent by Jellyfin.
pub const Stream = struct {
    Type: []const u8 = "",
    DisplayTitle: ?[]const u8 = null,
    Title: ?[]const u8 = null,
    Language: ?[]const u8 = null,
    Codec: ?[]const u8 = null,
    Profile: ?[]const u8 = null,
    Level: ?f64 = null,
    Width: ?i64 = null,
    Height: ?i64 = null,
    AspectRatio: ?[]const u8 = null,
    IsInterlaced: ?bool = null,
    AverageFrameRate: ?f64 = null,
    RealFrameRate: ?f64 = null,
    BitRate: ?i64 = null,
    BitDepth: ?i64 = null,
    PixelFormat: ?[]const u8 = null,
    VideoRange: ?[]const u8 = null,
    VideoRangeType: ?[]const u8 = null,
    VideoDoViTitle: ?[]const u8 = null,
    ColorSpace: ?[]const u8 = null,
    ColorTransfer: ?[]const u8 = null,
    ColorPrimaries: ?[]const u8 = null,
    ChannelLayout: ?[]const u8 = null,
    Channels: ?i64 = null,
    SampleRate: ?i64 = null,
    IsDefault: ?bool = null,
    IsForced: ?bool = null,
    IsExternal: ?bool = null,
};

pub const Source = struct {
    Name: ?[]const u8 = null,
    Path: ?[]const u8 = null,
    Container: ?[]const u8 = null,
    Size: ?i64 = null,
    Bitrate: ?i64 = null,
    RunTimeTicks: ?i64 = null,
    MediaStreams: ?[]const Stream = null,
};

/// A heading if there is no value.
const Line = struct { label: []const u8, value: ?[]const u8 = null };

pub const Info = struct {
    arena: std.heap.ArenaAllocator,
    title: []const u8,
    lines: []const Line,
    /// First visible line, and how many fit.
    top: usize = 0,
    visible: usize = 1,
    scroll: Scroll = .{},

    pub fn deinit(self: *Info) void {
        self.arena.deinit();
    }

    /// Returns false if the page should be closed.
    pub fn handle(self: *Info, action: Action) bool {
        const last = self.lines.len -| self.visible;
        // Go on from where the mouse scrolled to.
        if (self.scroll.pinned) self.top = @intFromFloat(@round(self.scroll.goal / line_u));
        self.scroll.pinned = false;
        switch (action) {
            .up => self.top -|= 1,
            .down => self.top = @min(self.top + 1, last),
            .left => self.top -|= self.visible,
            .right => self.top = @min(self.top + self.visible, last),
            .back, .menu, .select => return false,
            else => {},
        }
        return true;
    }

    const line_u = 26;

    pub fn layout(self: *Info, frame: std.mem.Allocator, w: f32, h: f32, s: f32) void {
        var shade = ui.box(w, h, .{ .r = 0, .g = 0, .b = 0, .a = 150 }, 0);
        shade.floating.attachTo = c.CLAY_ATTACH_TO_ROOT;
        shade.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        mouse.spot(&shade, .outside);
        ui.open(shade);
        defer ui.close();

        const row_h = line_u * s;
        const title_h = 44 * s;
        const pad = 24 * s;
        const p: u16 = @intFromFloat(pad);
        const inner = @min(820 * s, @max(w - 4 * pad, 1));
        const room = @max(h - 4 * pad - title_h, row_h);
        self.visible = @min(@as(usize, @intFromFloat(room / row_h)), self.lines.len);
        self.top = @min(self.top, self.lines.len - self.visible);
        self.scroll.update(@floatFromInt(self.top * line_u), @floatFromInt((self.lines.len - self.visible) * line_u));
        const list_u: f32 = @floatFromInt(self.visible * line_u);
        const window = self.scroll.window(line_u, list_u, self.lines.len);
        const list_h = list_u * s;

        var panel = ui.box(inner + 2 * pad, title_h + list_h + 2 * pad, ui.panel, 12 * s);
        panel.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        panel.layout.padding = .{ .left = p, .right = p, .top = p, .bottom = p };
        mouse.spot(&panel, .panel);
        ui.open(panel);
        defer ui.close();
        ui.open(ui.box(inner, title_h, ui.none, 0));
        ui.text(fit(frame, self.title, 24 * s, inner), 24 * s, ui.white);
        ui.close();

        ui.open(ui.box(inner, list_h, ui.none, 0));
        defer ui.close();
        const bar_w = 4 * s;
        const text_w = inner - 4 * bar_w;
        const label_w = 170 * s;
        var list = ui.box(inner - bar_w, list_h, ui.none, 0);
        list.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        ui.openClip(list, 0, -window.hidden * s);
        for (self.lines[window.first..window.end]) |line| {
            var row = ui.box(text_w, row_h, ui.none, 0);
            row.layout.childAlignment.y = c.CLAY_ALIGN_Y_CENTER;
            ui.open(row);
            if (line.value) |value| {
                var label = ui.box(label_w, row_h, ui.none, 0);
                label.layout.childAlignment.y = c.CLAY_ALIGN_Y_CENTER;
                ui.open(label);
                ui.text(line.label, 16 * s, ui.grey);
                ui.close();
                ui.text(fit(frame, value, 16 * s, text_w - label_w), 16 * s, ui.white);
            } else ui.text(line.label, 18 * s, ui.accent);
            ui.close();
        }
        ui.closeClip();
        if (self.visible == self.lines.len) return;
        // Scroll bar.
        const all: f32 = @floatFromInt(self.lines.len);
        var track = ui.box(bar_w, list_h, ui.dim, bar_w / 2);
        track.layout.padding.top = @intFromFloat(list_h * self.scroll.position / (all * line_u));
        ui.open(track);
        ui.leaf(ui.box(bar_w, list_h * @as(f32, @floatFromInt(self.visible)) / all, ui.grey, bar_w / 2));
        ui.close();
    }
};

const Builder = struct {
    a: std.mem.Allocator,
    lines: std.ArrayList(Line) = .empty,

    fn heading(self: *Builder, label: []const u8) !void {
        if (self.lines.items.len > 0) try self.lines.append(self.a, .{ .label = "" });
        try self.lines.append(self.a, .{ .label = label });
    }

    fn add(self: *Builder, label: []const u8, value: ?[]const u8) !void {
        const v = value orelse return;
        if (v.len > 0) try self.lines.append(self.a, .{ .label = label, .value = v });
    }

    fn print(self: *Builder, label: []const u8, comptime format: []const u8, args: anytype) !void {
        try self.add(label, try std.fmt.allocPrint(self.a, format, args));
    }

    fn bitrate(self: *Builder, value: ?i64) !void {
        const v = value orelse return;
        if (v <= 0) return;
        const bits: f64 = @floatFromInt(v);
        if (v >= 1_000_000) try self.print("Bitrate", "{d:.1} Mbps", .{bits / 1e6}) else try self.print("Bitrate", "{d:.0} kbps", .{bits / 1e3});
    }

    fn codec(self: *Builder, stream: Stream) !void {
        const name = try std.ascii.allocUpperString(self.a, stream.Codec orelse return);
        try self.add("Codec", name);
    }

    fn file(self: *Builder, source: Source) !void {
        if (source.Path) |path| {
            try self.add("Name", std.fs.path.basename(path));
            try self.add("Folder", std.fs.path.dirname(path));
        }
        try self.add("Container", source.Container);
        if (source.Size) |size| {
            const bytes: f64 = @floatFromInt(size);
            const gib = 1 << 30;
            if (size >= gib) try self.print("Size", "{d:.2} GiB", .{bytes / gib}) else try self.print("Size", "{d:.1} MiB", .{bytes / (1 << 20)});
        }
        if (source.RunTimeTicks) |ticks| if (ticks > 0) {
            const seconds: u64 = @intCast(@divTrunc(ticks, 10_000_000));
            try self.print("Length", "{d}:{d:0>2}:{d:0>2}", .{ seconds / 3600, seconds / 60 % 60, seconds % 60 });
        };
        try self.bitrate(source.Bitrate);
    }

    fn video(self: *Builder, stream: Stream) !void {
        try self.add("Title", stream.DisplayTitle);
        try self.codec(stream);
        try self.add("Profile", stream.Profile);
        if (stream.Level) |level| if (level > 0) {
            const name = stream.Codec orelse "";
            // Stored as 30 or 10 times the number everyone uses.
            const factor: f64 = if (std.mem.eql(u8, name, "hevc")) 30 else if (std.mem.eql(u8, name, "h264")) 10 else 1;
            try self.print("Level", "{d}", .{@round(level / factor * 10) / 10});
        };
        if (stream.Width) |w| if (stream.Height) |h| try self.print("Resolution", "{d} x {d}", .{ w, h });
        try self.add("Aspect ratio", stream.AspectRatio);
        if (stream.IsInterlaced == true) try self.add("Interlaced", "Yes");
        if (stream.AverageFrameRate orelse stream.RealFrameRate) |fps| try self.print("Frame rate", "{d} fps", .{@round(fps * 1000) / 1000});
        try self.bitrate(stream.BitRate);
        if (stream.BitDepth) |bits| try self.print("Bit depth", "{d} bit", .{bits});
        try self.add("Dynamic range", stream.VideoRange);
        if (stream.VideoRangeType) |kind| {
            if (!std.mem.eql(u8, kind, stream.VideoRange orelse "")) try self.add("Range type", kind);
        }
        try self.add("Dolby Vision", stream.VideoDoViTitle);
        try self.add("Color space", stream.ColorSpace);
        try self.add("Color transfer", stream.ColorTransfer);
        try self.add("Color primaries", stream.ColorPrimaries);
        try self.add("Pixel format", stream.PixelFormat);
    }

    fn audio(self: *Builder, stream: Stream) !void {
        try self.add("Title", stream.DisplayTitle);
        try self.add("Language", stream.Language);
        try self.codec(stream);
        try self.add("Profile", stream.Profile);
        try self.add("Layout", stream.ChannelLayout);
        if (stream.Channels) |n| try self.print("Channels", "{d}", .{n});
        try self.bitrate(stream.BitRate);
        if (stream.SampleRate) |rate| try self.print("Sample rate", "{d} Hz", .{rate});
        if (stream.IsDefault == true) try self.add("Default", "Yes");
    }

    /// There can be dozens of them, so only one line each.
    fn subtitle(self: *Builder, stream: Stream) !void {
        const title = stream.DisplayTitle orelse stream.Title orelse stream.Codec orelse "?";
        try self.add(if (stream.IsExternal == true) "External" else if (stream.IsForced == true) "Forced" else "Embedded", title);
    }
};

/// The arguments may live in `arena`, which the result takes over.
pub fn init(arena: std.heap.ArenaAllocator, title: []const u8, sources: []const Source) !Info {
    var owned = arena;
    const a = owned.allocator();
    var b: Builder = .{ .a = a };
    const name = try a.dupe(u8, title);
    for (sources) |source| {
        // Several versions of the same video.
        try b.heading(if (sources.len > 1) source.Name orelse "File" else "File");
        try b.file(source);
        const streams = source.MediaStreams orelse &.{};
        for (streams) |stream| if (std.mem.eql(u8, stream.Type, "Video")) {
            try b.heading("Video");
            try b.video(stream);
        };
        for (streams) |stream| if (std.mem.eql(u8, stream.Type, "Audio")) {
            try b.heading("Audio");
            try b.audio(stream);
        };
        var first = true;
        for (streams) |stream| if (std.mem.eql(u8, stream.Type, "Subtitle")) {
            if (first) try b.heading("Subtitles");
            first = false;
            try b.subtitle(stream);
        };
    }
    if (b.lines.items.len == 0) try b.heading("Nothing is known about this file.");
    return .{ .lines = b.lines.items, .title = name, .arena = owned };
}
