//! Start page with covers, and below it the library browser: a stack of
//! lists. Everything is loaded in the background.
const std = @import("std");
const c = @import("c");
const ui = @import("ui.zig");
const renderer = @import("renderer.zig");
const hidden = @import("hidden.zig");
const Search = @import("search.zig").Search;
const Info = @import("media_info.zig").Info;
const fit = @import("text.zig").fit;
const jellyfin = @import("jellyfin.zig");
const Images = @import("images.zig").Images;
const Action = @import("keymap.zig").Action;

const RowKind = @FieldType(jellyfin.Row, "kind");
const Level = struct { title: []const u8, listing: jellyfin.Listing, selected: usize = 0 };
const Target = union(enum) {
    home,
    folder: jellyfin.Item,
    video: jellyfin.Item,
    /// A video from its beginning.
    restart: jellyfin.Item,
    /// The first new episode of a series or season.
    first: jellyfin.Item,
    info: jellyfin.Item,
};

const Entry = enum {
    restart,
    reset,
    played,
    unplayed,
    library,
    hide,
    info,

    fn label(entry: Entry) []const u8 {
        return switch (entry) {
            .restart => "Play from the beginning",
            .reset => "Reset progress",
            .played => "Mark as played",
            .unplayed => "Mark as unplayed",
            .library => "Show in library",
            .hide => "Remove from Next Up",
            .info => "Media info",
        };
    }
};

/// Context menu of an item.
const Menu = struct {
    item: jellyfin.Item,
    entries: [std.enums.values(Entry).len]Entry = undefined,
    count: usize = 0,
    selected: usize = 0,

    /// `direct`: select plays shows on this page instead of opening them.
    fn init(item: jellyfin.Item, direct: bool, next_up: bool) Menu {
        var menu: Menu = .{ .item = item };
        if (item.folder()) {
            if (direct and show(item)) menu.add(.library);
            return menu;
        }
        if (item.started()) {
            menu.add(.restart);
            menu.add(.reset);
        }
        if (item.started() or !item.played()) menu.add(.played);
        if (item.played()) menu.add(.unplayed);
        if (direct and item.SeriesId != null) menu.add(.library);
        if (next_up and item.SeriesId != null) menu.add(.hide);
        menu.add(.info);
        return menu;
    }

    fn add(self: *Menu, entry: Entry) void {
        self.entries[self.count] = entry;
        self.count += 1;
    }
};

/// Saving a changed played state or progress, independent of what is loaded.
const Mark = struct {
    id_buf: [64]u8 = undefined,
    id_len: usize = 0,
    what: jellyfin.Client.Change = .played,
    done: std.Io.Event = .unset,
    task: ?std.Io.Future(anyerror!void) = null,

    fn id(self: *const Mark) []const u8 {
        return self.id_buf[0..self.id_len];
    }
};

fn show(item: jellyfin.Item) bool {
    return item.is("Series") or item.is("Season");
}
const Result = union(enum) {
    home: jellyfin.Home,
    folder: jellyfin.Listing,
    video: jellyfin.Play,
    info: Info,

    fn deinit(self: *Result) void {
        switch (self.*) {
            .home => |*home| home.deinit(),
            .folder => |*listing| listing.deinit(),
            .video => |*play| play.deinit(),
            .info => |*info| info.deinit(),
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
    /// The search button is selected in the row of the libraries.
    search_button: bool = false,
    /// The start page should be reloaded when it is shown next.
    stale: bool = false,
    /// Open folders. Empty: the start page is shown.
    levels: std.ArrayList(Level) = .empty,
    /// Lies between the folders opened before and after it.
    search: ?Search = null,
    loading: ?std.Io.Future(anyerror!Result) = null,
    loaded: std.atomic.Value(bool) = .init(false),
    /// The load only refreshes the visible start page.
    silent: bool = false,
    loading_title: []const u8 = "",
    chosen: ?jellyfin.Play = null,
    /// Its item belongs to the page below, which must not change meanwhile.
    menu: ?Menu = null,
    mark: Mark = .{},
    /// Shown on top of the page.
    info: ?Info = null,
    message_buf: [256]u8 = undefined,
    message: []const u8 = "",
    /// Formatted strings of the current frame.
    frame: std.heap.ArenaAllocator,
    page: usize = 1,

    pub fn deinit(self: *Browser) void {
        self.cancel();
        if (self.mark.task) |*task| {
            const patience: std.Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(3), .clock = .awake } };
            self.mark.done.waitTimeout(self.io, patience) catch std.log.warn("jellyfin: played state not saved", .{});
            task.cancel(self.io) catch {};
        }
        if (self.search) |*search| search.deinit();
        for (self.levels.items) |*level| level.listing.deinit();
        self.levels.deinit(self.gpa);
        if (self.home) |*home| home.deinit();
        if (self.chosen) |*play| play.deinit();
        if (self.info) |*info| info.deinit();
        self.frame.deinit();
    }

    pub fn load(self: *Browser, target: Target) void {
        self.cancel();
        self.silent = target == .home and self.home != null;
        if (!self.silent) self.message = "";
        self.loading_title = switch (target) {
            .home => "Jellyfin",
            .folder, .video, .restart, .first, .info => |item| item.Name orelse "",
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
            .restart => |item| blk: {
                var play = try self.client.play(item);
                play.ticks = 0;
                break :blk .{ .video = play };
            },
            .first => |item| .{ .video = try self.client.playFirst(item) },
            .info => |item| .{ .info = try self.client.mediaInfo(item) },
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
        const marked = self.pollMark();
        const loaded = self.pollLoad();
        return self.pollSearch() or loaded or marked;
    }

    /// What is shown below menu and media info.
    fn currentPage(self: *const Browser) enum { home, list, search } {
        if (self.search) |search| if (search.base == self.levels.items.len) return .search;
        return if (self.levels.items.len > 0) .list else .home;
    }

    fn busy(self: *const Browser) bool {
        return self.loading != null and !self.silent;
    }

    /// New results have to wait while anything still uses an old one.
    fn searchFree(self: *const Browser) bool {
        return self.currentPage() == .search and !self.busy() and self.menu == null and self.info == null;
    }

    fn pollSearch(self: *Browser) bool {
        if (!self.searchFree()) return false;
        return self.search.?.poll() catch |err| {
            self.fail(err);
            return true;
        };
    }

    fn pollLoad(self: *Browser) bool {
        if (self.menu != null) return false; // taken over when it closes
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
            .info => |info| self.info = info,
        }
        return true;
    }

    fn change(self: *Browser, item: jellyfin.Item, what: jellyfin.Client.Change) void {
        if (self.mark.task != null) return self.say("Still saving the last change, please try again.");
        if (item.Id.len > self.mark.id_buf.len) return self.fail(error.InvalidId);
        @memcpy(self.mark.id_buf[0..item.Id.len], item.Id);
        self.mark.id_len = item.Id.len;
        self.mark.what = what;
        self.mark.done.reset();
        self.mark.task = self.io.concurrent(sendMark, .{self}) catch |err| return self.fail(err);
    }

    fn sendMark(self: *Browser) anyerror!void {
        defer {
            self.mark.done.set(self.io);
            self.wake();
        }
        return self.client.change(self.mark.id(), self.mark.what);
    }

    fn pollMark(self: *Browser) bool {
        if (self.mark.task == null or !self.mark.done.isSet()) return false;
        const result = self.mark.task.?.await(self.io);
        self.mark.task = null;
        result catch |err| {
            std.log.err("jellyfin: saving the played state: {t}", .{err});
            self.say("Could not save the change.");
            return true;
        };
        for (self.levels.items) |level| self.applyMark(level.listing.items);
        if (self.search) |*search| self.applyMark(search.items());
        // Continue Watching and Next Up are different now.
        self.stale = true;
        if (self.silent and self.menu == null) self.cancel(); // may have been too early
        self.refresh();
        return true;
    }

    fn applyMark(self: *const Browser, items: []jellyfin.Item) void {
        for (items) |*item| {
            if (std.mem.eql(u8, item.Id, self.mark.id())) item.UserData = .{ .Played = switch (self.mark.what) {
                .played => true,
                .unplayed => false,
                .reset => item.played(),
            } };
        }
    }

    /// The video to play, once after it was chosen. The caller owns it.
    pub fn takeChosen(self: *Browser) ?jellyfin.Play {
        defer self.chosen = null;
        return self.chosen;
    }

    /// Call after a video: progress and "next up" have changed.
    pub fn playbackEnded(self: *Browser) void {
        self.outdate();
        self.refresh();
    }

    fn outdate(self: *Browser) void {
        self.stale = true;
        if (self.search) |*search| search.stale = true;
    }

    /// Goes straight on to another video. `item` must live until it was taken.
    pub fn playNext(self: *Browser, item: jellyfin.Item) void {
        self.outdate();
        self.load(.{ .video = item });
    }

    fn refresh(self: *Browser) void {
        if (self.stale and self.loading == null and self.menu == null and self.currentPage() == .home) self.load(.home);
        _ = self.pollSearch();
    }

    /// More are requested, to make up for the hidden ones.
    const max_next_up = 20;

    /// Takes the hidden episodes out of Next Up.
    fn removeHidden(home: *jellyfin.Home) void {
        for (home.rows, 0..) |*row, i| {
            if (!row.next_up) continue;
            var n: usize = 0;
            for (row.items) |item| {
                if (hidden.contains(item.Id)) continue;
                if (n == max_next_up) break;
                row.items[n] = item;
                n += 1;
            }
            row.items = row.items[0..n];
            row.selected = @min(row.selected, n -| 1);
            if (n > 0) return;
            // Rows are never empty.
            std.mem.copyForwards(jellyfin.Row, home.rows[i..], home.rows[i + 1 ..]);
            home.rows.len -= 1;
            return;
        }
    }

    /// Replaces the start page, but keeps the selection where possible.
    fn setHome(self: *Browser, loaded: jellyfin.Home) void {
        var new = loaded;
        removeHidden(&new);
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

    /// The highlighted item, if the page can be used right now.
    fn current(self: *const Browser) ?jellyfin.Item {
        if (self.info != null) return null;
        if (self.busy()) return null;
        if (self.currentPage() == .search) return self.search.?.current();
        if (self.levels.getLastOrNull()) |level| {
            const items = level.listing.items;
            return if (items.len > 0) items[level.selected] else null;
        }
        const home = self.home orelse return null;
        if (home.rows.len == 0) return null;
        const row = home.rows[self.row];
        if (self.onButton(row)) return null;
        return row.items[row.selected];
    }

    fn onButton(self: *const Browser, row: jellyfin.Row) bool {
        return self.search_button and row.kind == .libraries;
    }

    fn currentMenu(self: *const Browser) ?Menu {
        const item = self.current() orelse return null;
        const on_home = self.currentPage() == .home;
        const menu = Menu.init(item, self.currentPage() != .list, on_home and self.home.?.rows[self.row].next_up);
        return if (menu.count > 0) menu else null;
    }

    /// Whether holding select should open the context menu.
    pub fn hasMenu(self: *const Browser) bool {
        return self.menu == null and self.currentMenu() != null;
    }

    fn handleMenu(self: *Browser, menu: *Menu, action: Action) void {
        const last = menu.count - 1;
        switch (action) {
            .up => menu.selected = if (menu.selected == 0) last else menu.selected - 1,
            .down => menu.selected = if (menu.selected == last) 0 else menu.selected + 1,
            .back, .menu => {
                self.menu = null;
                self.pageFree();
            },
            .select => {
                const item = menu.item;
                const entry = menu.entries[menu.selected];
                self.menu = null;
                switch (entry) {
                    .restart => self.load(.{ .restart = item }),
                    .info => self.load(.{ .info = item }),
                    .reset, .played, .unplayed => {
                        self.change(item, switch (entry) {
                            .reset => .reset,
                            .played => .played,
                            else => .unplayed,
                        });
                        self.pageFree();
                    },
                    .hide => {
                        if (!hidden.add(self.io, item.Id, item.SeriesId.?)) self.say("Could not save the change.");
                        const home = &self.home.?;
                        removeHidden(home);
                        self.row = @min(self.row, home.rows.len -| 1);
                        self.pageFree();
                    },
                    .library => self.load(.{ .folder = if (item.folder()) item else .{
                        .Id = item.SeriesId.?,
                        .Name = item.SeriesName,
                        .Type = "Series",
                        .IsFolder = true,
                    } }),
                }
            },
            else => {},
        }
    }

    /// Catches up on what had to wait for the menu.
    fn pageFree(self: *Browser) void {
        _ = self.pollLoad();
        self.refresh();
    }

    pub fn handle(self: *Browser, action: Action) void {
        if (self.menu) |*menu| return self.handleMenu(menu, action);
        if (self.info) |*info| {
            if (info.handle(action)) return;
            info.deinit();
            self.info = null;
            return self.refresh();
        }
        if (action == .menu) {
            self.message = "";
            self.menu = self.currentMenu();
            return;
        }
        if (self.busy()) {
            if (action == .back and (self.home != null or self.search != null)) {
                self.cancel();
                self.refresh();
            }
            return;
        }
        if (self.currentPage() == .search) return self.handleSearch(action);
        if (action == .search) return self.openSearch();
        if (self.currentPage() == .list) return self.handleList(action);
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
            .left, .right => self.moveInRow(row, action == .right),
            .select => {
                if (self.onButton(row.*)) return self.openSearch();
                const item = row.items[row.selected];
                if (show(item)) self.load(.{ .first = item }) else self.choose(item);
            },
            else => {},
        }
    }

    fn moveInRow(self: *Browser, row: *jellyfin.Row, forward: bool) void {
        const last = row.items.len - 1;
        const button = row.kind == .libraries; // behind the last one
        if (self.onButton(row.*)) {
            self.search_button = false;
            row.selected = if (forward) 0 else last;
        } else if (row.selected == if (forward) last else 0) {
            if (button) self.search_button = true else row.selected = if (forward) 0 else last;
        } else if (forward) {
            row.selected += 1;
        } else row.selected -= 1;
    }

    fn openSearch(self: *Browser) void {
        self.message = "";
        if (self.search) |search| {
            // Back from a folder that was opened there.
            while (self.levels.items.len > search.base) self.closeLevel();
            return self.refresh();
        }
        self.search = .{ .io = self.io, .client = self.client, .wake = self.wake, .base = self.levels.items.len };
    }

    fn handleSearch(self: *Browser, action: Action) void {
        self.message = "";
        const search = &self.search.?;
        switch (action) {
            .back => {
                search.deinit();
                self.search = null;
                self.refresh();
            },
            .select => if (search.current()) |item| {
                self.load(if (show(item)) .{ .first = item } else .{ .video = item });
            } else search.handle(action),
            else => search.handle(action),
        }
    }

    /// Whether a real keyboard writes into the search field right now.
    pub fn typing(self: *const Browser) bool {
        return self.searchFree();
    }

    pub fn typed(self: *Browser, string: []const u8) void {
        self.message = "";
        self.search.?.typed(string);
    }

    /// Returns false if there is nothing to erase.
    pub fn erase(self: *Browser) bool {
        self.message = "";
        return self.search.?.erase();
    }

    fn closeLevel(self: *Browser) void {
        var level = self.levels.pop() orelse return;
        level.listing.deinit();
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
                self.closeLevel();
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
        const text = self.facts(item);
        if (item.folder() or !item.played()) return text;
        if (text.len == 0) return "Played";
        return std.fmt.allocPrint(a, "Played  ·  {s}", .{text}) catch text;
    }

    fn facts(self: *Browser, item: jellyfin.Item) []const u8 {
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

        const loading = self.busy();
        const page = self.currentPage();
        const on_home = !loading and page == .home and self.home != null;
        const top = if (on_home) 24 * s else pad;

        var root = ui.box(w, h, ui.none, 0);
        root.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        root.layout.padding = .{ .left = @intFromFloat(pad), .right = @intFromFloat(pad), .top = @intFromFloat(top), .bottom = 0 };
        ui.open(root);
        defer ui.close();

        // Clay allows only 10 clip containers, so long texts are shortened instead.
        if (!loading and page == .search) {
            self.search.?.layoutField(a, s, inner);
            ui.leaf(line(inner, 20 * s));
        } else if (!on_home) {
            const title = if (loading) self.loading_title else if (self.levels.getLastOrNull()) |l| l.title else "Jellyfin";
            self.textLine(title, 34 * s, ui.white, inner, 64 * s);
        }
        defer if (self.menu) |*menu| self.layoutMenu(menu, w, h, s);
        defer if (self.info) |*info| info.layout(a, w, h, s);
        if (loading) return ui.text("Loading …", 24 * s, ui.grey);
        const message_h = if (self.message.len > 0) 52 * s else 0;
        if (self.message.len > 0) self.textLine(self.message, 24 * s, ui.white, inner, message_h);

        if (page == .search) {
            self.search.?.layout(self.images, a, s, inner, h - pad - 76 * s - message_h - 12 * s);
        } else if (page == .list) {
            self.layoutList(&self.levels.items[self.levels.items.len - 1], a, s, inner, h - pad - 64 * s - message_h);
        } else if (self.home) |home| {
            self.layoutHome(home.rows, s, inner, h - top - message_h);
        } else ui.text("Press select to try again", 24 * s, ui.grey);
    }

    fn layoutMenu(self: *Browser, menu: *const Menu, w: f32, h: f32, s: f32) void {
        // Dims the page and centers the menu on it.
        var shade = ui.box(w, h, .{ .r = 0, .g = 0, .b = 0, .a = 150 }, 0);
        shade.floating.attachTo = c.CLAY_ATTACH_TO_ROOT;
        shade.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        ui.open(shade);
        defer ui.close();

        const row_h = 44 * s;
        const pad = 12 * s;
        const p: u16 = @intFromFloat(pad);
        const inner = 400 * s;
        const title_h = 40 * s;
        var panel = ui.box(inner + 2 * pad, title_h + @as(f32, @floatFromInt(menu.count)) * row_h + 2 * pad, ui.panel, 12 * s);
        panel.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        panel.layout.padding = .{ .left = p, .right = p, .top = p, .bottom = p };
        ui.open(panel);
        defer ui.close();
        var title = line(inner, title_h);
        title.layout.padding.left = @intFromFloat(16 * s);
        ui.open(title);
        ui.text(fit(self.frame.allocator(), menu.item.Name orelse "?", 18 * s, inner - 32 * s), 18 * s, ui.grey);
        ui.close();
        for (menu.entries[0..menu.count], 0..) |entry, i| {
            var row = ui.box(inner, row_h, if (i == menu.selected) ui.accent else ui.none, 8 * s);
            row.layout.childAlignment.y = c.CLAY_ALIGN_Y_CENTER;
            row.layout.padding.left = @intFromFloat(16 * s);
            ui.open(row);
            ui.text(entry.label(), 20 * s, ui.white);
            ui.close();
        }
    }

    fn textLine(self: *Browser, string: []const u8, size: f32, color: c.Clay_Color, w: f32, h: f32) void {
        ui.open(line(w, h));
        ui.text(fit(self.frame.allocator(), string, size, w), size, color);
        ui.close();
    }

    const row_title_h = 40;
    const search_w = 56; // search button, as high as the libraries
    const frame_w = 4; // border around the selected card

    fn cardSize(kind: RowKind) struct { w: f32, h: f32, labels: f32 } {
        return switch (kind) {
            .libraries => .{ .w = 200, .h = 56, .labels = 0 },
            .wide => .{ .w = 240, .h = 135, .labels = 46 },
            .posters => .{ .w = 140, .h = 210, .labels = 46 },
        };
    }

    fn rowHeight(row: jellyfin.Row) f32 {
        const size = cardSize(row.kind);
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
            const step = (cardSize(row.kind).w + 2 * frame_w) * s + gap;
            const button_w = (search_w + 2 * frame_w) * s;
            const room = if (row.kind == .libraries) @max(inner - button_w - gap, 1) else inner;
            ui.open(std.mem.zeroes(c.Clay_ElementDeclaration));
            defer ui.close();
            var cards = std.mem.zeroes(c.Clay_ElementDeclaration);
            if (row.kind == .libraries) cards.layout.sizing.width = ui.fixed(room);
            cards.layout.childGap = @intFromFloat(gap);
            ui.open(cards);
            // One more than fits, so it is visible that the row goes on.
            const fits: usize = @intFromFloat(@max((room + gap) / step, 1));
            const from = @min(row.selected -| fits / 2, row.items.len -| fits);
            for (row.items[from..@min(from + fits + 1, row.items.len)], from..) |item, n| {
                self.card(row, item, i == self.row and n == row.selected and !self.onButton(row), s);
            }
            ui.close();
            if (row.kind == .libraries) searchButton(i == self.row and self.onButton(row), gap, s);
            ui.close();
        }
    }

    /// Right-aligned. Its background, up to the edge of the screen, hides a
    /// library that does not fit.
    fn searchButton(active: bool, gap: f32, s: f32) void {
        const b = frame_w * s;
        var cover = ui.box(gap + search_w * s + 2 * b + 48 * s, cardSize(.libraries).h * s + 2 * b, .{ .r = 0, .g = 0, .b = 0, .a = 255 }, 0);
        cover.layout.padding.left = @intFromFloat(gap);
        ui.open(cover);
        defer ui.close();
        var border = ui.box(search_w * s + 2 * b, search_w * s + 2 * b, if (active) ui.accent else ui.none, search_w * s / 2 + b);
        border.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        ui.open(border);
        defer ui.close();
        var face = ui.box(search_w * s, search_w * s, ui.dim, search_w * s / 2);
        face.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        ui.open(face);
        defer ui.close();
        var icon = ui.box(26 * s, 26 * s, ui.white, 0);
        icon.custom.customData = @constCast(&renderer.magnifier);
        ui.leaf(icon);
    }

    fn card(self: *Browser, row: jellyfin.Row, item: jellyfin.Item, active: bool, s: f32) void {
        const a = self.frame.allocator();
        const size = cardSize(row.kind);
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
        const played = !item.folder() and item.played();
        self.textLine(if (played) std.fmt.allocPrint(a, "Played  ·  {s}", .{second}) catch second else second, 13 * s, ui.grey, w, 18 * s);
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
