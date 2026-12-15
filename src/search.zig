// SPDX-License-Identifier: GPL-3.0-or-later
//! Search page: a text field, an on-screen keyboard for remotes and the results.
//! The text can also be typed on a real keyboard.
const std = @import("std");
const c = @import("c");
const ui = @import("ui.zig");
const fit = @import("text.zig").fit;
const jellyfin = @import("jellyfin.zig");
const pause = @import("pause.zig");
const clock = @import("clock.zig");
const Images = @import("images.zig").Images;
const mouse = @import("mouse.zig");
const Scroll = @import("scroll.zig").Scroll;
const Action = @import("keymap.zig").Action;

const letters = "abcdefghijklmnopqrstuvwxyz0123456789";
const columns = 6;
const letter_rows = letters.len / columns;
/// Below the letters, each two columns wide.
const Wide = enum { Space, Delete, Clear };
/// Starts searching when nothing was typed for this long.
const delay_ms = 300;

pub const Search = struct {
    io: std.Io,
    client: *jellyfin.Client,
    /// Wakes the main loop. Called from the searching thread.
    wake: *const fn () void,
    /// How many folders were open before. Those above came from a result.
    base: usize,
    /// Only changes while no search is running, which reads it.
    text_buf: [64]u8 = undefined,
    text_len: usize = 0,
    /// `field` is for real keyboards: select then leads to the results.
    focus: enum { keys, field, results } = .keys,
    key_row: usize = 0,
    key_column: usize = 0,
    /// Null until something was found, or not found.
    listing: ?jellyfin.Listing = null,
    selected: usize = 0,
    scroll: Scroll = .{},
    /// Go to the results as soon as they are there.
    eager: bool = false,
    /// Progress may have changed, so ask again.
    stale: bool = false,
    delay: bool = false,
    done: std.atomic.Value(bool) = .init(false),
    task: ?std.Io.Future(anyerror!jellyfin.Listing) = null,

    pub fn deinit(self: *Search) void {
        self.stop();
        if (self.listing) |*listing| listing.deinit();
    }

    pub fn text(self: *const Search) []const u8 {
        return self.text_buf[0..self.text_len];
    }

    pub fn items(self: *const Search) []jellyfin.Item {
        return if (self.listing) |listing| listing.items else &.{};
    }

    /// The highlighted result.
    pub fn current(self: *const Search) ?jellyfin.Item {
        return if (self.focus == .results) self.items()[self.selected] else null;
    }

    fn start(self: *Search, delay: bool) void {
        self.stop();
        self.stale = false;
        if (std.mem.trim(u8, self.text(), " ").len == 0) {
            if (self.listing) |*listing| listing.deinit();
            self.listing = null;
            return;
        }
        self.delay = delay;
        self.done.store(false, .release);
        self.task = self.io.concurrent(work, .{self}) catch |err| {
            std.log.err("search: {t}", .{err});
            return;
        };
    }

    fn work(self: *Search) anyerror!jellyfin.Listing {
        defer {
            self.done.store(true, .release);
            self.wake();
        }
        if (self.delay) try self.io.sleep(.fromMilliseconds(delay_ms), .awake);
        return self.client.search(std.mem.trim(u8, self.text(), " "));
    }

    fn stop(self: *Search) void {
        if (self.task) |*task| {
            if (task.cancel(self.io)) |result| {
                var unused = result;
                unused.deinit();
            } else |_| {}
            self.task = null;
        }
    }

    /// Takes over new results, which frees the old ones. Returns true if
    /// something changed.
    pub fn poll(self: *Search) !bool {
        if (self.stale and self.task == null) self.start(false);
        if (self.task == null or !self.done.load(.acquire)) return false;
        const result = self.task.?.await(self.io);
        self.task = null;
        const eager = self.eager;
        self.eager = false;
        const new = try result;
        var selected: usize = 0;
        if (self.current()) |old| for (new.items, 0..) |item, i| {
            if (std.mem.eql(u8, item.Id, old.Id)) selected = i;
        };
        if (self.listing) |*listing| listing.deinit();
        self.listing = new;
        self.selected = selected;
        if (self.delay) self.scroll = .{}; // another text
        if (new.items.len == 0) {
            if (self.focus == .results) self.focus = .keys;
        } else if (eager) self.focus = .results;
        return true;
    }

    /// Text from a real keyboard.
    pub fn typed(self: *Search, string: []const u8) void {
        self.focus = .field;
        self.append(string);
    }

    /// Backspace on a real keyboard. Returns false if there was no text.
    pub fn erase(self: *Search) bool {
        if (self.text_len == 0) return false;
        self.focus = .field;
        self.delete();
        return true;
    }

    fn append(self: *Search, string: []const u8) void {
        if (string.len > self.text_buf.len - self.text_len) return;
        if (!std.unicode.utf8ValidateSlice(string)) return;
        for (string) |byte| if (std.ascii.isControl(byte)) return;
        self.stop();
        @memcpy(self.text_buf[self.text_len..][0..string.len], string);
        self.text_len += string.len;
        self.changed();
    }

    fn delete(self: *Search) void {
        if (self.text_len == 0) return;
        self.stop();
        self.text_len -= 1;
        while (self.text_len > 0 and self.text_buf[self.text_len] & 0xc0 == 0x80) self.text_len -= 1; // whole character
        self.changed();
    }

    fn changed(self: *Search) void {
        self.eager = false;
        self.start(true);
    }

    fn toResults(self: *Search) void {
        if (self.items().len > 0) self.focus = .results;
    }

    /// Everything but `back` and selecting a result.
    pub fn handle(self: *Search, action: Action) void {
        switch (self.focus) {
            .keys => self.handleKeys(action),
            .field => switch (action) {
                // The results on the screen may still be those of an older text.
                .select, .down, .right => if (self.task != null) {
                    self.eager = true;
                } else self.toResults(),
                .up, .left, .search => self.focus = .keys,
                else => {},
            },
            .results => {
                const last = self.items().len - 1;
                switch (action) {
                    // At either end, jump to the other one.
                    .up => self.selected = if (self.selected == 0) last else self.selected - 1,
                    .down => self.selected = if (self.selected == last) 0 else self.selected + 1,
                    .left, .search => {
                        self.focus = .keys;
                        self.key_column = columns - 1;
                    },
                    else => {},
                }
            },
        }
    }

    pub fn clickKey(self: *Search, row: usize, column: usize) void {
        self.focus = .keys;
        self.key_row = row;
        self.key_column = column;
        self.handleKeys(.select);
    }

    pub fn clickResult(self: *Search, index: usize) void {
        self.focus = .results;
        self.selected = index;
        self.scroll.pinned = true;
    }

    fn handleKeys(self: *Search, action: Action) void {
        const wide = self.key_row == letter_rows;
        switch (action) {
            .up => self.key_row = if (self.key_row == 0) letter_rows else self.key_row - 1,
            .down => self.key_row = if (wide) 0 else self.key_row + 1,
            .left => self.key_column -|= if (wide) 2 else 1,
            .right => {
                const next = if (wide) (self.key_column / 2 + 1) * 2 else self.key_column + 1;
                if (next < columns) self.key_column = next else self.toResults();
            },
            .select => if (!wide) {
                self.append(letters[self.key_row * columns + self.key_column ..][0..1]);
            } else switch (@as(Wide, @enumFromInt(self.key_column / 2))) {
                .Space => self.append(" "),
                .Delete => self.delete(),
                .Clear => {
                    self.stop();
                    self.text_len = 0;
                    self.changed();
                },
            },
            else => {},
        }
    }

    const field_h = 56;
    const key_size = 48;
    const key_gap = 6;
    const keyboard_w = columns * (key_size + key_gap) - key_gap;
    const row_h = 76;

    pub fn layoutField(self: *const Search, a: std.mem.Allocator, s: f32, w: f32) void {
        const b = 3 * s;
        var border = ui.box(w, field_h * s, if (self.focus == .field) ui.accent else ui.none, 10 * s);
        border.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        mouse.spot(&border, .field);
        ui.open(border);
        defer ui.close();
        var field = ui.box(w - 2 * b, field_h * s - 2 * b, if (self.focus == .field) ui.panel else ui.dim, 8 * s);
        field.backgroundColor.a = 255;
        field.layout.childAlignment.y = c.CLAY_ALIGN_Y_CENTER;
        field.layout.padding.left = @intFromFloat(16 * s);
        field.layout.childGap = @intFromFloat(if (self.text_len > 0) 2 * s else 8 * s);
        ui.open(field);
        defer ui.close();
        if (self.text_len > 0) ui.text(fit(a, self.text(), 26 * s, w - 48 * s), 26 * s, ui.white);
        ui.leaf(ui.box(2 * s, 30 * s, ui.white, 0));
        if (self.text_len == 0) ui.text(fit(a, "Search for movies, shows and episodes", 22 * s, w - 48 * s), 22 * s, ui.grey);
    }

    /// Keyboard and results next to each other.
    pub fn layout(self: *Search, images: *Images, a: std.mem.Allocator, s: f32, w: f32, h: f32) void {
        const gap = 32 * s;
        var both = ui.box(w, h, ui.none, 0);
        both.layout.childGap = @intFromFloat(gap);
        ui.open(both);
        defer ui.close();
        self.layoutKeys(s);
        self.layoutResults(images, a, s, @max(w - keyboard_w * s - gap, 1), h);
    }

    fn layoutKeys(self: *const Search, s: f32) void {
        var keys = ui.box(keyboard_w * s, (letter_rows + 1) * (key_size + key_gap) * s, ui.none, 0);
        keys.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        keys.layout.childGap = @intFromFloat(key_gap * s);
        ui.open(keys);
        defer ui.close();
        for (0..letter_rows + 1) |r| {
            var row = std.mem.zeroes(c.Clay_ElementDeclaration);
            row.layout.childGap = @intFromFloat(key_gap * s);
            ui.open(row);
            defer ui.close();
            const here = self.focus == .keys and r == self.key_row;
            if (r < letter_rows) {
                for (0..columns) |i| key(letters[r * columns + i ..][0..1], key_size * s, here and i == self.key_column, .{ .key = .{ .row = r, .column = i } }, s);
            } else for (std.enums.values(Wide), 0..) |wide, i| {
                key(@tagName(wide), (2 * key_size + key_gap) * s, here and i == self.key_column / 2, .{ .key = .{ .row = r, .column = 2 * i } }, s);
            }
        }
    }

    fn key(label: []const u8, w: f32, active: bool, target: mouse.Target, s: f32) void {
        var d = ui.box(w, key_size * s, if (active) ui.accent else if (mouse.over(target)) ui.hover else ui.dim, 8 * s);
        mouse.spot(&d, target);
        d.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        ui.open(d);
        ui.text(label, if (label.len == 1) 22 * s else 18 * s, ui.white);
        ui.close();
    }

    fn layoutResults(self: *Search, images: *Images, a: std.mem.Allocator, s: f32, w: f32, h: f32) void {
        const all = self.items();
        if (all.len == 0) {
            const hint = if (self.task != null) "Searching …" else if (self.listing != null) "No results" else return;
            return ui.text(hint, 24 * s, ui.grey);
        }
        // Only the visible rows are declared; the selection stays centered.
        const visible: usize = @intFromFloat(@max(h / (row_h * s), 1));
        self.scroll.update(@floatFromInt((self.selected -| visible / 2) * row_h), @floatFromInt((all.len -| visible) * row_h));
        const window = self.scroll.window(row_h, @floatFromInt(visible * row_h), all.len);
        var list = ui.box(w, @as(f32, @floatFromInt(visible * row_h)) * s, ui.none, 0);
        list.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        ui.openClip(list, 0, -window.hidden * s);
        defer ui.closeClip();
        for (all[window.first..window.end], window.first..) |item, i| {
            const active = self.focus == .results and i == self.selected;
            const cover_w = 44;
            const cover_h = 66;
            const pad = 6 * s;
            const gap = 16 * s;
            var row = ui.box(w, row_h * s, if (active) ui.accent else if (mouse.over(.{ .item = i })) ui.dim else ui.none, 8 * s);
            mouse.spot(&row, .{ .item = i });
            row.layout.childAlignment.y = c.CLAY_ALIGN_Y_CENTER;
            row.layout.padding.left = @intFromFloat(pad);
            row.layout.childGap = @intFromFloat(gap);
            ui.open(row);
            defer ui.close();

            var picture = ui.box(cover_w * s, cover_h * s, ui.dim, 4 * s);
            // Few fixed sizes, so resizing the window does not reload everything.
            const q = @ceil(s * 2) / 2;
            if (item.cover(a, false, @intFromFloat(cover_w * q), @intFromFloat(cover_h * q))) |path| if (images.get(path)) |image| {
                picture.backgroundColor = ui.none;
                picture.image.imageData = image;
            };
            ui.leaf(picture);

            const text_w = @max(w - 2 * pad - gap - cover_w * s, 1);
            var labels = std.mem.zeroes(c.Clay_ElementDeclaration);
            labels.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
            labels.layout.childGap = @intFromFloat(4 * s);
            ui.open(labels);
            ui.text(fit(a, item.Name orelse "?", 22 * s, text_w), 22 * s, ui.white);
            ui.text(fit(a, facts(a, item, active) catch "", 16 * s, text_w), 16 * s, if (active) ui.white else ui.grey);
            ui.close();
        }
    }

    /// With the end time for the selected one.
    fn facts(a: std.mem.Allocator, item: jellyfin.Item, selected: bool) ![]const u8 {
        const dot = "  ·  ";
        var out: std.Io.Writer.Allocating = .init(a);
        const w = &out.writer;
        if (!item.folder() and item.played()) try w.writeAll("Played" ++ dot);
        if (item.is("Episode")) {
            try w.writeAll(item.SeriesName orelse "Episode");
            if (item.ParentIndexNumber) |season| if (item.IndexNumber) |n| try w.print(dot ++ "S{d}:E{d}", .{ season, n });
        } else {
            try w.writeAll(if (item.is("Series")) "Show" else item.Type);
            if (item.ProductionYear) |year| try w.print(dot ++ "{d}", .{year});
        }
        if (selected) if (item.timing()) |t| {
            var buf: [64]u8 = undefined;
            try w.print(dot ++ "{s}", .{pause.untilEnd(&buf, t.duration, t.position)});
            return out.written();
        };
        if (item.timing()) |t| {
            var buf: [24]u8 = undefined;
            try w.print(dot ++ "{s}", .{clock.length(&buf, clock.wholeMinutes(t.duration))});
        }
        return out.written();
    }
};
