//! Start page with covers, and below it the library browser: a stack of
//! lists. Everything is loaded in the background.
const std = @import("std");
const c = @import("c");
const ui = @import("ui.zig");
const fit = @import("text.zig").fit;
const jellyfin = @import("jellyfin.zig");
const Images = @import("images.zig").Images;
const Action = @import("keymap.zig").Action;

const Level = struct { title: []const u8, listing: jellyfin.Listing, selected: usize = 0 };
const Target = union(enum) { home, folder: jellyfin.Item, video: jellyfin.Item };
const Result = union(enum) {
    home: jellyfin.Home,
    folder: jellyfin.Listing,
    video: jellyfin.Play,

    fn deinit(self: *Result) void {
        switch (self.*) {
            .home => |*home| home.deinit(),
            .folder => |*listing| listing.deinit(),
            .video => |*play| play.deinit(),
        }
    }
};

pub const Browser = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    client: *jellyfin.Client,
    images: *Images,
    /// Wakes the main loop. Called from the loading thread.
    wake: *const fn () void,
    home: ?jellyfin.Home = null,
    row: usize = 0,
    /// The start page should be reloaded when it is shown next.
    stale: bool = false,
    /// Open folders. Empty: the start page is shown.
    levels: std.ArrayList(Level) = .empty,
    loading: ?std.Io.Future(anyerror!Result) = null,
    loaded: std.atomic.Value(bool) = .init(false),
    /// The load only refreshes the visible start page.
    silent: bool = false,
    loading_title: []const u8 = "",
    chosen: ?jellyfin.Play = null,
    message_buf: [256]u8 = undefined,
    message: []const u8 = "",
    /// Formatted strings of the current frame.
    frame: std.heap.ArenaAllocator,
    page: usize = 1,

    pub fn deinit(self: *Browser) void {
        self.cancel();
        for (self.levels.items) |*level| level.listing.deinit();
        self.levels.deinit(self.gpa);
        if (self.home) |*home| home.deinit();
        if (self.chosen) |*play| play.deinit();
        self.frame.deinit();
    }

    pub fn load(self: *Browser, target: Target) void {
        self.cancel();
        self.silent = target == .home and self.home != null;
        if (!self.silent) self.message = "";
        self.loading_title = switch (target) {
            .home => "Jellyfin",
            .folder, .video => |item| item.Name orelse "",
        };
        if (target == .home) {
            self.stale = false;
            self.images.retry();
        }
        self.loaded.store(false, .release);
        self.loading = self.io.concurrent(work, .{ self, target }) catch |err| return self.fail(err);
    }

    fn work(self: *Browser, target: Target) anyerror!Result {
        defer {
            self.loaded.store(true, .release);
            self.wake();
        }
        return switch (target) {
            .home => .{ .home = try self.client.home() },
            .folder => |item| .{ .folder = try self.client.list(item) },
            .video => |item| .{ .video = try self.client.play(item) },
        };
    }

    fn cancel(self: *Browser) void {
        if (self.loading) |*future| {
            if (future.cancel(self.io)) |result| {
                var unused = result;
                unused.deinit();
            } else |_| {}
            self.loading = null;
            if (self.silent) self.stale = true;
            self.silent = false;
        }
    }

    /// Takes over a finished load. Returns true if something changed.
    pub fn poll(self: *Browser) bool {
        if (self.loading == null or !self.loaded.load(.acquire)) return false;
        const result = self.loading.?.await(self.io);
        self.loading = null;
        const silent = self.silent;
        self.silent = false;
        const value = result catch |err| {
            // The old start page is still usable.
            if (silent) std.log.warn("jellyfin: refresh: {t}", .{err}) else {
                self.fail(err);
                self.refresh();
            }
            return true;
        };
        switch (value) {
            .home => |home| self.setHome(home),
            .folder => |listing| self.levels.append(self.gpa, .{ .title = self.loading_title, .listing = listing }) catch |err| {
                var unused = listing;
                unused.deinit();
                self.fail(err);
            },
            .video => |play| self.chosen = play,
        }
        return true;
    }

    /// The video to play, once after it was chosen. The caller owns it.
    pub fn takeChosen(self: *Browser) ?jellyfin.Play {
        defer self.chosen = null;
        return self.chosen;
    }

    /// Call after a video: progress and "next up" have changed.
    pub fn playbackEnded(self: *Browser) void {
        self.stale = true;
        self.refresh();
    }

    /// Goes straight on to another video. `item` must live until it was taken.
    pub fn playNext(self: *Browser, item: jellyfin.Item) void {
        self.stale = true;
        self.load(.{ .video = item });
    }

    fn refresh(self: *Browser) void {
        if (self.stale and self.loading == null and self.levels.items.len == 0) self.load(.home);
    }

    /// Replaces the start page, but keeps the selection where possible.
    fn setHome(self: *Browser, new: jellyfin.Home) void {
        var row: ?usize = null;
        if (self.home) |*old| {
            for (new.rows, 0..) |*r, i| for (old.rows, 0..) |o, k| {
                if (!std.mem.eql(u8, r.title, o.title)) continue;
                if (k == self.row) row = i;
                r.selected = @min(o.selected, r.items.len - 1);
                for (r.items, 0..) |item, n| {
                    if (std.mem.eql(u8, item.Id, o.items[o.selected].Id)) r.selected = n;
                }
            };
            row = row orelse @min(self.row, new.rows.len -| 1);
            old.deinit();
        }
        // At first select the covers, not the libraries above them.
        self.row = row orelse @min(1, new.rows.len -| 1);
        self.home = new;
    }

    fn fail(self: *Browser, err: anyerror) void {
        std.log.err("jellyfin: {t}", .{err});
        self.say(switch (err) {
            error.LoginRejected => "Login rejected. Check username and password in the config.",
            error.ServerRedirects => "The server redirects. Put its final address (https?) into the config.",
            error.ConnectionRefused, error.HostUnreachable, error.NetworkUnreachable, error.Timeout, error.ConnectionTimedOut, error.UnknownHostName => "Server not reachable.",
            else => std.fmt.bufPrint(&self.message_buf, "Loading failed ({t}).", .{err}) catch "Loading failed.",
        });
    }

    pub fn say(self: *Browser, message: []const u8) void {
        self.message = message;
    }

    pub fn handle(self: *Browser, action: Action) void {
        if (self.loading != null and !self.silent) {
            if (action == .back and self.home != null) {
                self.cancel();
                self.refresh();
            }
            return;
        }
        if (self.levels.items.len > 0) return self.handleList(action);
        if (self.home == null) {
            if (action == .select) self.load(.home); // retry
            return;
        }
        self.message = "";
        const rows = self.home.?.rows;
        if (rows.len == 0) return;
        const row = &rows[self.row];
        // At either end, jump to the other one.
        switch (action) {
            .up => self.row = if (self.row == 0) rows.len - 1 else self.row - 1,
            .down => self.row = if (self.row == rows.len - 1) 0 else self.row + 1,
            .left => row.selected = if (row.selected == 0) row.items.len - 1 else row.selected - 1,
            .right => row.selected = if (row.selected == row.items.len - 1) 0 else row.selected + 1,
            .select => self.choose(row.items[row.selected]),
            else => {},
        }
    }

    fn choose(self: *Browser, item: jellyfin.Item) void {
        self.load(if (item.folder()) .{ .folder = item } else .{ .video = item });
    }

    fn handleList(self: *Browser, action: Action) void {
        self.message = "";
        const level = &self.levels.items[self.levels.items.len - 1];
        const items = level.listing.items;
        const last = items.len -| 1;
        switch (action) {
            // At either end, jump to the other one.
            .up, .left => {
                const step = if (action == .up) 1 else self.page;
                level.selected = if (level.selected == 0) last else level.selected -| step;
            },
            .down, .right => {
                const step = if (action == .down) 1 else self.page;
                level.selected = if (level.selected == last) 0 else @min(level.selected + step, last);
            },
            .select => if (items.len > 0) self.choose(items[level.selected]),
            .back => {
                level.listing.deinit();
                _ = self.levels.pop();
                self.refresh();
            },
            else => {},
        }
    }

    fn label(self: *Browser, item: jellyfin.Item) []const u8 {
        const name = item.Name orelse "?";
        if (std.mem.eql(u8, item.Type, "Episode")) if (item.IndexNumber) |n|
            return std.fmt.allocPrint(self.frame.allocator(), "{d}. {s}", .{ n, name }) catch name;
        return name;
    }

    fn detail(self: *Browser, item: jellyfin.Item) []const u8 {
        const a = self.frame.allocator();
        if (!item.folder()) if (item.RunTimeTicks) |ticks| {
            const minutes = @divTrunc(ticks, 10_000_000 * 60);
            const year = if (std.mem.eql(u8, item.Type, "Movie")) item.ProductionYear else null;
            if (year) |y| return std.fmt.allocPrint(a, "{d}  ·  {d} min", .{ y, minutes }) catch "";
            return std.fmt.allocPrint(a, "{d} min", .{minutes}) catch "";
        };
        if (item.ProductionYear) |y| return std.fmt.allocPrint(a, "{d}", .{y}) catch "";
        return "";
    }

    /// Declares the elements; call between Clay_BeginLayout and Clay_EndLayout.
    pub fn layout(self: *Browser, w: f32, h: f32) void {
        _ = self.frame.reset(.retain_capacity);
        const s = h / 720; // same proportions on every screen
        const pad = 48 * s;
        const inner = @max(w - 2 * pad, 1);
        const a = self.frame.allocator();

        const busy = self.loading != null and !self.silent;
        const on_home = !busy and self.levels.items.len == 0 and self.home != null;
        const top = if (on_home) 24 * s else pad;

        var root = ui.box(w, h, ui.none, 0);
        root.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        root.layout.padding = .{ .left = @intFromFloat(pad), .right = @intFromFloat(pad), .top = @intFromFloat(top), .bottom = 0 };
        ui.open(root);
        defer ui.close();

        // Clay allows only 10 clip containers, so long texts are shortened instead.
        if (!on_home) {
            const title = if (busy) self.loading_title else if (self.levels.getLastOrNull()) |l| l.title else "Jellyfin";
            self.textLine(title, 34 * s, ui.white, inner, 64 * s);
        }
        if (busy) return ui.text("Loading …", 24 * s, ui.grey);
        const message_h = if (self.message.len > 0) 52 * s else 0;
        if (self.message.len > 0) self.textLine(self.message, 24 * s, ui.white, inner, message_h);

        if (self.levels.items.len > 0) {
            self.layoutList(&self.levels.items[self.levels.items.len - 1], a, s, inner, h - pad - 64 * s - message_h);
        } else if (self.home) |home| {
            self.layoutHome(home.rows, s, inner, h - top - message_h);
        } else ui.text("Press select to try again", 24 * s, ui.grey);
    }

    fn textLine(self: *Browser, string: []const u8, size: f32, color: c.Clay_Color, w: f32, h: f32) void {
        ui.open(line(w, h));
        ui.text(fit(self.frame.allocator(), string, size, w), size, color);
        ui.close();
    }

    const row_title_h = 40;
    const frame_w = 4; // border around the selected card

    fn cardSize(row: jellyfin.Row) struct { w: f32, h: f32, labels: f32 } {
        return switch (row.kind) {
            .libraries => .{ .w = 200, .h = 56, .labels = 0 },
            .wide => .{ .w = 240, .h = 135, .labels = 46 },
            .posters => .{ .w = 140, .h = 210, .labels = 46 },
        };
    }

    fn rowHeight(row: jellyfin.Row) f32 {
        const size = cardSize(row);
        return row_title_h + size.h + 2 * frame_w + size.labels + 10;
    }

    fn layoutHome(self: *Browser, rows: []const jellyfin.Row, s: f32, inner: f32, height: f32) void {
        if (rows.len == 0) return ui.text("No videos", 24 * s, ui.grey);
        // Scroll only as far as needed to show the selected row completely.
        var first = self.row;
        var used = rowHeight(rows[first]) * s;
        while (first > 0) : (first -= 1) {
            used += rowHeight(rows[first - 1]) * s;
            if (used > height) break;
        }
        var y: f32 = 0;
        for (rows[first..], first..) |row, i| {
            if (y >= height) break;
            const row_h = rowHeight(row) * s;
            y += row_h;
            var outer = ui.box(inner, row_h, ui.none, 0);
            outer.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
            ui.open(outer);
            self.textLine(row.title, 20 * s, if (i == self.row) ui.white else ui.grey, inner, row_title_h * s);

            const gap = 12 * s;
            const step = (cardSize(row).w + 2 * frame_w) * s + gap;
            var cards = std.mem.zeroes(c.Clay_ElementDeclaration);
            cards.layout.childGap = @intFromFloat(gap);
            ui.open(cards);
            // One more than fits, so it is visible that the row goes on.
            const fits: usize = @intFromFloat(@max((inner + gap) / step, 1));
            const from = @min(row.selected -| fits / 2, row.items.len -| fits);
            for (row.items[from..@min(from + fits + 1, row.items.len)], from..) |item, n| {
                self.card(row, item, i == self.row and n == row.selected, s);
            }
            ui.close();
            ui.close();
        }
    }

    fn card(self: *Browser, row: jellyfin.Row, item: jellyfin.Item, active: bool, s: f32) void {
        const a = self.frame.allocator();
        const size = cardSize(row);
        const w = size.w * s;
        const h = size.h * s;
        const b = frame_w * s;

        var outer = ui.box(w + 2 * b, h + 2 * b + size.labels * s, ui.none, 0);
        outer.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        ui.open(outer);
        defer ui.close();

        var border = ui.box(w + 2 * b, h + 2 * b, if (active) ui.accent else ui.none, 10 * s);
        border.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        ui.open(border);
        var picture = ui.box(w, h, ui.dim, 7 * s);
        picture.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        const name = item.Name orelse "?";
        if (row.kind == .libraries) {
            ui.open(picture);
            ui.text(fit(a, name, 20 * s, w - 16 * s), 20 * s, ui.white);
            ui.close();
            ui.close();
            return;
        }
        // Few fixed sizes, so resizing the window does not reload everything.
        const q = @ceil(s * 2) / 2;
        const cover = if (item.cover(a, row.kind == .wide, @intFromFloat(size.w * q), @intFromFloat(size.h * q))) |path| self.images.get(path) else null;
        const percent: f64 = if (item.UserData) |data| data.PlayedPercentage orelse 0 else 0;
        const started = !item.folder() and percent > 0 and percent < 100;
        if (cover) |image| {
            picture.backgroundColor = ui.none;
            picture.image.imageData = image;
        }
        if (started) picture.layout.childAlignment.y = c.CLAY_ALIGN_Y_BOTTOM;
        picture.layout.padding.bottom = @intFromFloat(8 * s);
        ui.open(picture);
        if (started) {
            const track = w - 16 * s;
            ui.open(ui.box(track, 5 * s, ui.dim, 2.5 * s));
            ui.leaf(ui.box(@max(track * @as(f32, @floatCast(percent / 100)), 1), 5 * s, ui.accent, 2.5 * s));
            ui.close();
        }
        ui.close();
        ui.close();

        var labels = ui.box(w + 2 * b, size.labels * s, ui.none, 0);
        labels.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        labels.layout.padding.left = @intFromFloat(b);
        ui.open(labels);
        const episode = item.is("Episode");
        self.textLine(if (episode) item.SeriesName orelse name else name, 15 * s, ui.white, w, 22 * s);
        const second = if (episode)
            std.fmt.allocPrint(a, "S{d}:E{d} - {s}", .{ item.ParentIndexNumber orelse 0, item.IndexNumber orelse 0, name }) catch ""
        else if (item.ProductionYear) |year|
            std.fmt.allocPrint(a, "{d}", .{year}) catch ""
        else
            "";
        self.textLine(second, 13 * s, ui.grey, w, 18 * s);
        ui.close();
    }

    fn layoutList(self: *Browser, l: *const Level, a: std.mem.Allocator, s: f32, inner: f32, height: f32) void {
        const pad = 48 * s;
        const row_h = 52 * s;
        const items = l.listing.items;
        if (items.len == 0) return ui.text("No videos", 24 * s, ui.grey);

        // Only the visible rows are declared; the selection stays centered.
        self.page = @intFromFloat(@max((height - pad / 2) / row_h, 1));
        const first = @min(l.selected -| self.page / 2, items.len -| self.page);
        for (items[first..@min(first + self.page, items.len)], first..) |item, i| {
            const active = i == l.selected;
            var row = ui.box(inner, row_h, if (active) ui.accent else ui.none, 8 * s);
            row.layout.childAlignment.y = c.CLAY_ALIGN_Y_CENTER;
            row.layout.padding.left = @intFromFloat(16 * s);
            row.layout.childGap = @intFromFloat(16 * s);
            ui.open(row);
            const side = 180 * s;
            const name_w = @max(inner - side - 48 * s, 1);
            ui.open(line(name_w, row_h));
            ui.text(fit(a, self.label(item), 24 * s, name_w), 24 * s, ui.white);
            ui.close();
            var right = ui.box(side, row_h, ui.none, 0);
            right.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_RIGHT, .y = c.CLAY_ALIGN_Y_CENTER };
            ui.open(right);
            ui.text(self.detail(item), 20 * s, if (active) ui.white else ui.grey);
            ui.close();
            ui.close();
        }
    }
};

fn line(w: f32, h: f32) c.Clay_ElementDeclaration {
    var d = ui.box(w, h, ui.none, 0);
    d.layout.childAlignment.y = c.CLAY_ALIGN_Y_CENTER;
    return d;
}
