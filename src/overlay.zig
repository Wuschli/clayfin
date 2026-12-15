// SPDX-License-Identifier: GPL-3.0-or-later
//! `clayfin --volume-overlay`, run by deploy/session.sh while an app runs. It reads
//! volume keys from stdin, one action a line (volume_up, volume_down, mute),
//! changes the system's volume as Clayfin does and shows Clayfin's indicator
//! on top of the app for a moment.
//! cage has no layer shell, but it shows an X11 window that is
//! override-redirect where the window says, above the app, and a notification
//! does not get the keyboard. So the indicator is such a window on the app's
//! X display (DISPLAY; cage starts Xwayland for it). Without one, only the
//! volume changes. Ends at the end of stdin.
//! cage 0.2 draws such a window in the top left corner, wherever it wants to
//! be. So the window starts there and reaches to the indicator, and all but
//! the indicator is transparent.
const std = @import("std");
const c = @import("c");
const linux = std.os.linux;
const renderer = @import("renderer.zig");
const text = @import("text.zig");
const ui = @import("ui.zig");
const volume = @import("volume.zig");
const Action = @import("keymap.zig").Action;
const Config = @import("config.zig").Config;

/// `settings` only for the icons.
pub fn run(io: std.Io, gpa: std.mem.Allocator, settings: Config) u8 {
    if (!volume.initSystem(io, gpa)) return 1;
    defer volume.deinit(io);
    var shown: ?Indicator = Indicator.open(gpa, settings) catch |err| blk: {
        std.log.warn("volume overlay: no window ({t}: {s}), only the volume changes", .{ err, c.SDL_GetError() });
        break :blk null;
    };
    defer if (shown) |*indicator| indicator.close(gpa);

    var buf: [256]u8 = undefined;
    var len: usize = 0;
    while (true) {
        var timeout: i32 = -1;
        if (volume.hide_at != 0) timeout = @intCast(@min(volume.hide_at -| c.SDL_GetTicks(), 60_000));
        var fds = [_]linux.pollfd{.{ .fd = 0, .events = linux.POLL.IN, .revents = 0 }};
        const ready = linux.poll(&fds, 1, timeout);
        if (linux.errno(ready) != .SUCCESS and linux.errno(ready) != .INTR) return 1;
        if (shown) |*indicator| indicator.pump();
        if (fds[0].revents != 0) {
            const n = linux.read(0, buf[len..].ptr, buf.len - len);
            if (linux.errno(n) == .INTR) continue;
            if (linux.errno(n) != .SUCCESS or n == 0) return 0;
            len += n;
            var changed = false;
            while (std.mem.indexOfScalar(u8, buf[0..len], '\n')) |end| {
                if (perform(io, std.mem.trim(u8, buf[0..end], " \t\r"))) changed = true;
                std.mem.copyForwards(u8, &buf, buf[end + 1 .. len]);
                len -= end + 1;
            }
            if (len == buf.len) len = 0; // a line too long for anything
            if (changed) if (shown) |*indicator| indicator.show();
        }
        if (volume.expired()) if (shown) |*indicator| indicator.hide();
    }
}

fn perform(io: std.Io, line: []const u8) bool {
    const action = std.meta.stringToEnum(Action, line) orelse {
        if (line.len > 0) std.log.warn("volume overlay: unknown action '{s}'", .{line});
        return false;
    };
    return volume.handle(io, null, action);
}

fn onClayError(err: c.Clay_ErrorData) callconv(.c) void {
    std.log.err("clay: {s}", .{err.errorText.chars[0..@intCast(err.errorText.length)]});
}

/// The window with the indicator, in the top right corner of the screen, as
/// in Clayfin.
const Indicator = struct {
    window: *c.SDL_Window,
    gl: c.SDL_GLContext,
    clay_mem: []u8,
    scale: f32,
    /// Where the indicator is in the window.
    at: [2]f32,
    visible: bool = false,

    fn open(gpa: std.mem.Allocator, settings: Config) !Indicator {
        _ = c.SDL_SetHint(c.SDL_HINT_VIDEO_DRIVER, "x11");
        _ = c.SDL_SetHint(c.SDL_HINT_X11_FORCE_OVERRIDE_REDIRECT, "1");
        _ = c.SDL_SetHint(c.SDL_HINT_X11_WINDOW_TYPE, "_NET_WM_WINDOW_TYPE_NOTIFICATION");
        _ = c.SDL_SetHint(c.SDL_HINT_VIDEO_FORCE_EGL, "1");
        if (!c.SDL_Init(c.SDL_INIT_VIDEO)) return error.Sdl;
        errdefer c.SDL_Quit();
        _ = c.SDL_GL_SetAttribute(c.SDL_GL_CONTEXT_PROFILE_MASK, c.SDL_GL_CONTEXT_PROFILE_ES);
        _ = c.SDL_GL_SetAttribute(c.SDL_GL_CONTEXT_MAJOR_VERSION, 3);
        _ = c.SDL_GL_SetAttribute(c.SDL_GL_CONTEXT_MINOR_VERSION, 0);

        var screen: c.SDL_Rect = undefined;
        if (!c.SDL_GetDisplayBounds(c.SDL_GetPrimaryDisplay(), &screen)) return error.Sdl;
        const scale = @as(f32, @floatFromInt(screen.h)) / 720;
        const size = volume.size(scale);
        const corner = volume.place(@floatFromInt(screen.w), scale);

        const props = c.SDL_CreateProperties();
        defer c.SDL_DestroyProperties(props);
        _ = c.SDL_SetStringProperty(props, c.SDL_PROP_WINDOW_CREATE_TITLE_STRING, "Clayfin volume");
        const at: [2]f32 = .{ @round(corner[0]), @round(corner[1]) };
        const width: f32 = @ceil(at[0] + size[0]);
        const height: f32 = @ceil(at[1] + size[1]);
        _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_WINDOW_CREATE_X_NUMBER, screen.x);
        _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_WINDOW_CREATE_Y_NUMBER, screen.y);
        _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_WINDOW_CREATE_WIDTH_NUMBER, @intFromFloat(width));
        _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_WINDOW_CREATE_HEIGHT_NUMBER, @intFromFloat(height));
        _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_WINDOW_CREATE_FLAGS_NUMBER, @bitCast(c.SDL_WINDOW_OPENGL | c.SDL_WINDOW_HIDDEN |
            c.SDL_WINDOW_BORDERLESS | c.SDL_WINDOW_TRANSPARENT | c.SDL_WINDOW_NOT_FOCUSABLE | c.SDL_WINDOW_ALWAYS_ON_TOP));
        const window = c.SDL_CreateWindowWithProperties(props) orelse return error.Window;
        errdefer c.SDL_DestroyWindow(window);
        const gl = c.SDL_GL_CreateContext(window) orelse return error.GlContext;
        errdefer _ = c.SDL_GL_DestroyContext(gl);
        _ = c.SDL_GL_SetSwapInterval(1);
        try renderer.init();
        try text.init(gpa);
        errdefer text.deinit(gpa);
        try text.initIcons(settings.icon_font, settings.icons);

        const clay_mem = try gpa.alloc(u8, c.Clay_MinMemorySize());
        _ = c.Clay_Initialize(
            c.Clay_CreateArenaWithCapacityAndMemory(clay_mem.len, clay_mem.ptr),
            .{ .width = width, .height = height },
            .{ .errorHandlerFunction = onClayError },
        );
        c.Clay_SetMeasureTextFunction(text.measure, null);
        std.log.info("volume overlay: {d}x{d} screen", .{ screen.w, screen.h });
        return .{ .window = window, .gl = gl, .clay_mem = clay_mem, .scale = scale, .at = at };
    }

    fn close(self: *Indicator, gpa: std.mem.Allocator) void {
        text.deinit(gpa);
        gpa.free(self.clay_mem);
        _ = c.SDL_GL_DestroyContext(self.gl);
        c.SDL_DestroyWindow(self.window);
        c.SDL_Quit();
    }

    fn show(self: *Indicator) void {
        if (!self.visible) _ = c.SDL_ShowWindow(self.window);
        self.visible = true;
        self.draw();
    }

    fn hide(self: *Indicator) void {
        if (self.visible) _ = c.SDL_HideWindow(self.window);
        self.visible = false;
    }

    /// Takes the window system's events, and draws again if it asks for it.
    fn pump(self: *Indicator) void {
        var ev: c.SDL_Event = undefined;
        var again = false;
        while (c.SDL_PollEvent(&ev)) {
            if (ev.type == c.SDL_EVENT_WINDOW_EXPOSED) again = true;
        }
        if (again and self.visible) self.draw();
    }

    fn draw(self: *Indicator) void {
        var w: c_int = 0;
        var h: c_int = 0;
        _ = c.SDL_GetWindowSizeInPixels(self.window, &w, &h);
        c.glBindFramebuffer(c.GL_FRAMEBUFFER, 0);
        c.glDisable(c.GL_SCISSOR_TEST);
        c.glViewport(0, 0, w, h);
        c.glClearColor(0, 0, 0, 0);
        c.glClear(c.GL_COLOR_BUFFER_BIT);
        c.Clay_SetLayoutDimensions(.{ .width = @floatFromInt(w), .height = @floatFromInt(h) });
        c.Clay_BeginLayout();
        ui.begin();
        volume.layoutAt(self.at, self.scale);
        renderer.draw(c.Clay_EndLayout(), w, h);
        _ = c.SDL_GL_SwapWindow(self.window);
    }
};
