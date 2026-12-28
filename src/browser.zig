// SPDX-License-Identifier: GPL-3.0-or-later
//! Start page with covers, and below it the library browser: a stack of
//! lists. Everything is loaded in the background.
const std = @import("std");
const c = @import("c");
const ui = @import("ui.zig");
const Icon = @import("icons.zig").Icon;
const hidden = @import("hidden.zig");
const Search = @import("search.zig").Search;
const QuickConnect = @import("quickconnect.zig").QuickConnect;
const picker_page = @import("picker.zig");
const Picker = picker_page.Picker;
const Controllers = @import("controllers.zig").Controllers;
const profiles = @import("profiles.zig");
const Info = @import("media_info.zig").Info;
const fit = @import("text.zig").fit;
const drawnWidth = @import("text.zig").drawnWidth;
const textWidth = @import("text.zig").drawnWidth;
const pause = @import("pause.zig");
const clock = @import("clock.zig");
const jellyfin = @import("jellyfin.zig");
const images = @import("images.zig");
const Images = images.Images;
const Image = images.Image;
const mouse = @import("mouse.zig");
const apps = @import("apps.zig");
const Scroll = @import("scroll.zig").Scroll;
const notch = @import("scroll.zig").notch;
const Action = @import("keymap.zig").Action;
const language = @import("language.zig");
const remote = @import("remote.zig");
const wol = @import("wol.zig");

const RowKind = @FieldType(jellyfin.Row, "kind");
const Level = struct { title: []const u8, listing: jellyfin.Listing, selected: usize = 0, scroll: Scroll = .{} };
const Target = union(enum) {
    home,
    folder: jellyfin.Item,
    video: jellyfin.Item,
    /// A video from its beginning.
    restart: jellyfin.Item,
    /// The first new episode of a series or season.
    first: jellyfin.Item,
    info: jellyfin.Item,
    /// A video with another audio track than the languages would choose.
    audio: struct { item: jellyfin.Item, aid: i64 },
    /// Asked for by another device.
    remote: remote.Command.Play,
};

const Entry = enum {
    restart,
    audio,
    reset,
    played,
    unplayed,
    library,
    hide,
    info,
    // Of the menu to leave Clayfin.
    quit,
    profiles,
    controllers,
    cancel,

    fn label(entry: Entry) []const u8 {
        return switch (entry) {
            .restart => "Play from the beginning",
            .audio => "Audio track …",
            .reset => "Reset progress",
            .played => "Mark as played",
            .unplayed => "Mark as unplayed",
            .library => "Show in library",
            .hide => "Remove from Next Up",
            .info => "Media info",
            .quit => "Quit Clayfin",
            .profiles => "Switch profile",
            .controllers => "Controllers",
            .cancel => "Cancel",
        };
    }
};

/// Context menu of an item, or the one to leave Clayfin (`leave`).
const Menu = struct {
    item: jellyfin.Item,
    entries: [std.enums.values(Entry).len]Entry = undefined,
    count: usize = 0,
    selected: usize = 0,
    /// Where the mouse opened it, otherwise it is in the middle.
    at: ?struct { x: f32, y: f32 } = null,
    /// The audio tracks are shown instead of the entries.
    sub: bool = false,
    sub_selected: usize = 0,
    /// The track the preferred languages would choose.
    sub_marked: usize = 0,
    /// The first visible track.
    sub_top: usize = 0,
    /// The menu to leave Clayfin, over a video.
    over_video: bool = false,
    /// The mouse wheel moved the list away from the selection.
    sub_pinned: bool = false,
    sub_wheel: f32 = 0,

    /// `direct`: select plays shows on this page instead of opening them.
    fn init(item: jellyfin.Item, direct: bool, next_up: bool) Menu {
        var menu: Menu = .{ .item = item };
        if (appIndex(item) != null) return menu;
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

    fn leave(can_switch: bool) Menu {
        var menu: Menu = .{ .item = .{ .Id = "", .Name = "Clayfin" } };
        menu.add(.quit);
        if (can_switch) menu.add(.profiles);
        menu.add(.controllers);
        menu.add(.cancel);
        return menu;
    }

    fn add(self: *Menu, entry: Entry) void {
        self.entries[self.count] = entry;
        self.count += 1;
    }

    /// Once the tracks are known, after the other entries are already shown:
    /// the highlighted one stays.
    fn insertAudio(self: *Menu) void {
        const at: usize = if (self.count > 0 and self.entries[0] == .restart) 1 else 0;
        std.mem.copyBackwards(Entry, self.entries[at + 1 .. self.count + 1], self.entries[at..self.count]);
        self.entries[at] = .audio;
        self.count += 1;
        if (self.selected >= at) self.selected += 1;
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

/// Apps are shown as items of type "App", in a row of their own.
fn appIndex(item: jellyfin.Item) ?usize {
    if (!item.is("App")) return null;
    return std.fmt.parseInt(usize, item.Id["app:".len..], 10) catch null;
}

/// Adds the apps the user may see as a row of their own, before what was
/// recently added.
fn addApps(home: *jellyfin.Home) !void {
    const list = apps.all();
    const a = home.arena.allocator();
    var items: std.ArrayList(jellyfin.Item) = .empty;
    for (list, 0..) |app, i| {
        if (!apps.visibleFor(i, home.user.Name)) continue;
        try items.append(a, .{ .Id = try std.fmt.allocPrint(a, "app:{d}", .{i}), .Name = app.name, .Type = "App" });
    }
    if (items.items.len == 0) return;
    var at = home.rows.len;
    for (home.rows, 0..) |row, i| if (row.latest) {
        at = i;
        break;
    };
    const rows = try a.alloc(jellyfin.Row, home.rows.len + 1);
    @memcpy(rows[0..at], home.rows[0..at]);
    rows[at] = .{ .title = "Apps", .kind = .wide, .items = items.items };
    @memcpy(rows[at + 1 ..], home.rows[at..]);
    home.rows = rows;
}

/// What the preferred languages would choose, else what mpv would.
fn preferredTrack(tracks: []const jellyfin.AudioTrack, wanted: []const []const u8) usize {
    var candidates: [64]language.Candidate = undefined;
    const n = @min(tracks.len, candidates.len);
    for (tracks[0..n], candidates[0..n]) |track, *candidate| {
        candidate.* = .{ .lang = track.lang, .default = track.default, .forced = track.forced };
    }
    return language.preferredAudio(candidates[0..n], wanted);
}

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
    /// Of the rows on the start page.
    scroll: Scroll = .{},
    /// How many cards are visible per kind of row.
    row_fits: [std.enums.values(RowKind).len]usize = @splat(1),
    /// A button behind the libraries is selected instead of one of them.
    button: enum { none, search, profile } = .none,
    /// The start page should be reloaded when it is shown next.
    stale: bool = false,
    /// Open folders. Empty: the start page is shown.
    levels: std.ArrayList(Level) = .empty,
    /// Lies between the folders opened before and after it.
    search: ?Search = null,
    loading: ?std.Io.Future(anyerror!Result) = null,
    loaded: std.atomic.Value(bool) = .init(false),
    /// The server did not answer the load, and Wake-on-LAN is waking it.
    waking: std.atomic.Value(bool) = .init(false),
    /// What the page shows of `waking`.
    waking_shown: bool = false,
    /// The load only refreshes the visible start page.
    silent: bool = false,
    loading_title: []const u8 = "",
    chosen: ?jellyfin.Play = null,
    /// Its item belongs to the page below, which must not change meanwhile.
    menu: ?Menu = null,
    mark: Mark = .{},
    /// Shown on top of the page.
    info: ?Info = null,
    /// The audio tracks of the menu's video, loaded when it opens.
    audio_load: ?std.Io.Future(anyerror!jellyfin.AudioTracks) = null,
    audio_loaded: std.atomic.Value(bool) = .init(false),
    /// Only with more than one track.
    audio: ?jellyfin.AudioTracks = null,
    message_buf: [256]u8 = undefined,
    message: []const u8 = "",
    /// Formatted strings of the current frame.
    frame: std.heap.ArenaAllocator,
    page: usize = 1,
    /// An app was chosen; Clayfin quits for it.
    launch: ?usize = null,
    /// Chosen in the menu; Clayfin quits.
    quit: bool = false,
    /// Shows its code instead of a page, until it logged in.
    quick: ?QuickConnect = null,
    /// Leads the phone to Jellyfin's Quick Connect page, with the code.
    qr: Image = .{},
    /// "Who is watching?", instead of everything else.
    picker: ?Picker = null,
    /// Over everything else, also over the picker.
    controllers: ?Controllers = null,
    /// Another profile is in use since the last `takeSwitched`.
    switched: bool = false,

    pub fn deinit(self: *Browser) void {
        self.closeControllers();
        self.cancel();
        self.closeMenu();
        if (self.quick) |*quick| quick.deinit();
        images.dropTexture(&self.qr);
        if (self.picker) |*picker| picker.deinit();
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
            .audio => |chosen| chosen.item.Name orelse "",
            .remote => "Jellyfin",
        };
        if (target == .home) {
            self.stale = false;
            self.images.retry();
        }
        self.loaded.store(false, .release);
        self.waking.store(false, .release);
        self.loading = self.io.concurrent(work, .{ self, target, self.silent }) catch |err| return self.fail(err);
    }

    fn work(self: *Browser, target: Target, silent: bool) anyerror!Result {
        defer {
            self.loaded.store(true, .release);
            self.wake();
        }
        return switch (target) {
            // A refresh behind a page that is shown does not wake anything.
            .home => .{ .home = if (silent) try self.client.home() else try self.homeWaking() },
            .folder => |item| .{ .folder = try self.client.list(item) },
            .video => |item| .{ .video = try self.client.play(item) },
            .restart => |item| blk: {
                var play = try self.client.play(item);
                play.ticks = 0;
                break :blk .{ .video = play };
            },
            .first => |item| .{ .video = try self.client.playFirst(item) },
            .info => |item| .{ .info = try self.client.mediaInfo(item) },
            .audio => |chosen| blk: {
                // A show starts the same episode as its tracks came from.
                var play = try if (show(chosen.item)) self.client.playFirst(chosen.item) else self.client.play(chosen.item);
                play.audio = chosen.aid;
                break :blk .{ .video = play };
            },
            .remote => |wanted| .{ .video = try self.client.playRemote(wanted.request()) },
        };
    }

    /// How long a sleeping server may take until Jellyfin answers: waking from
    /// standby takes seconds, booting a minute or more.
    const wake_timeout_ms = 3 * std.time.ms_per_min;
    /// A packet can get lost, or the machine was still going to sleep.
    const wake_repeat_ms = 20 * std.time.ms_per_s;

    /// The start page, from a server that may first have to be woken up.
    fn homeWaking(self: *Browser) !jellyfin.Home {
        const mac = self.client.config.server_mac orelse return self.client.home();
        var last = if (self.client.home()) |home| return home else |err| err;
        if (!asleep(last)) return last;
        self.waking.store(true, .release);
        self.wake();
        const start = c.SDL_GetTicks();
        var sent: u64 = 0;
        while (c.SDL_GetTicks() - start < wake_timeout_ms) {
            if (sent == 0 or c.SDL_GetTicks() - sent >= wake_repeat_ms) {
                wol.send(mac, "server");
                sent = c.SDL_GetTicks();
            }
            try self.io.sleep(.fromSeconds(2), .awake);
            last = if (self.client.home()) |home| return home else |err| err;
            // A starting Jellyfin answers 503 for a while.
            if (!asleep(last) and last != error.HttpStatus) return last;
        }
        return last;
    }

    /// The errors of a server that is off or still starting.
    fn asleep(err: anyerror) bool {
        return switch (err) {
            error.ConnectionRefused, error.HostUnreachable, error.NetworkUnreachable, error.Timeout, error.ConnectionTimedOut => true,
            else => false,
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
        const quick = self.pollQuick();
        const audio = self.pollAudio();
        const chose = if (self.picker) |*picker| picker.poll() else false;
        const paired = if (self.controllers) |*page| page.poll() else false;
        const waking = self.waking.load(.acquire) and self.loading != null;
        const woke = waking != self.waking_shown;
        self.waking_shown = waking;
        return self.pollSearch() or loaded or marked or quick or audio or woke or chose or paired;
    }

    /// Instead of everything else, as nothing works without a login.
    fn startQuickConnect(self: *Browser) void {
        if (self.quick != null) return;
        self.clearPages();
        self.quick = .{ .io = self.io, .gpa = self.gpa, .client = self.client, .wake = self.wake };
        self.quick.?.start() catch |err| {
            self.quick = null;
            self.fail(err);
        };
    }

    /// Forgets all pages, before another user signs in.
    fn clearPages(self: *Browser) void {
        self.cancel();
        self.closeMenu();
        if (self.info) |*info| info.deinit();
        self.info = null;
        if (self.search) |*search| search.deinit();
        self.search = null;
        for (self.levels.items) |*level| level.listing.deinit();
        self.levels.clearRetainingCapacity();
        if (self.home) |*home| home.deinit();
        self.home = null;
        self.row = 0;
        self.button = .none;
        self.stale = false;
        self.message = "";
        if (self.quick) |*quick| quick.deinit();
        self.quick = null;
        self.closePicker();
    }

    fn pollQuick(self: *Browser) bool {
        const quick = &(self.quick orelse return false);
        var changed = false;
        const polled = quick.poll(&changed);
        if (changed) self.makeQr(quick.code());
        const result = polled orelse return changed;
        self.quick = null;
        result catch |err| {
            self.fail(err);
            return true;
        };
        // The new profile is in use.
        self.signedIn();
        self.load(.home);
        return true;
    }

    /// Shows "Who is watching?" over the start page, or instead of it when no
    /// profile is in use.
    pub fn openPicker(self: *Browser) void {
        if (self.picker != null) return;
        self.closeMenu();
        if (self.info) |*info| info.deinit();
        self.info = null;
        self.cancel();
        self.message = "";
        self.picker = .{ .io = self.io, .gpa = self.gpa, .client = self.client, .wake = self.wake };
        self.picker.?.start(self.client.userId());
    }

    fn openControllers(self: *Browser) void {
        self.controllers = .{ .io = self.io, .wake = self.wake };
        self.controllers.?.start();
    }

    fn closeControllers(self: *Browser) void {
        if (self.controllers) |*page| page.deinit();
        self.controllers = null;
    }

    fn closePicker(self: *Browser) void {
        if (self.picker) |*picker| picker.deinit();
        self.picker = null;
    }

    fn picked(self: *Browser, outcome: picker_page.Outcome) void {
        switch (outcome) {
            .none => {},
            // Without a profile in use there is no page to go back to.
            .back => if (self.client.userId() != null) {
                self.closePicker();
                if (self.home == null) self.load(.home) else self.refresh();
            } else self.backAtRoot(),
            .add => self.startQuickConnect(),
            .chosen => |profile| {
                const same = if (self.client.userId()) |id| std.mem.eql(u8, id, profile.id()) else false;
                if (same and self.home != null) return self.picked(.back);
                self.clearPages();
                self.client.useProfile(profile) catch |err| return self.fail(err);
                self.signedIn();
                self.load(.home);
            },
        }
    }

    /// After another user signed in: what belongs to the profile.
    fn signedIn(self: *Browser) void {
        hidden.load(self.io, self.client.userId());
        self.switched = true;
    }

    /// Whether another profile came into use since the last call.
    pub fn takeSwitched(self: *Browser) bool {
        defer self.switched = false;
        return self.switched;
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
            if (err == error.QuickConnectNeeded or err == error.ProfileNeeded) {
                self.fail(err);
                return true;
            }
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

    /// Who starts the app, for its command.
    pub fn appUser(self: *Browser) apps.User {
        const name = if (self.home) |home| home.user.Name else "";
        return .{ .name = name, .id = self.client.userId() orelse "" };
    }

    /// The video to play, once after it was chosen. The caller owns it.
    pub fn takeLaunch(self: *Browser) ?usize {
        defer self.launch = null;
        return self.launch;
    }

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

    /// Starts what another device asked for, over whatever is open.
    pub fn playRemote(self: *Browser, wanted: remote.Command.Play) void {
        self.closeMenu();
        self.closeControllers();
        if (self.info) |*info| info.deinit();
        self.info = null;
        self.outdate();
        self.load(.{ .remote = wanted });
    }

    /// Goes straight on to another video. `item` must live until it was taken.
    pub fn playNext(self: *Browser, item: jellyfin.Item) void {
        self.outdate();
        self.load(.{ .video = item });
    }

    fn refresh(self: *Browser) void {
        if (self.quick != null or self.picker != null) return;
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
        if (self.client.usesProfiles()) if (self.client.userId()) |id| profiles.rename(id, new.user.Name);
        removeHidden(&new);
        addApps(&new) catch |err| std.log.err("apps: {t}", .{err});
        var row: ?usize = null;
        if (self.home) |*old| {
            for (new.rows, 0..) |*r, i| for (old.rows, 0..) |o, k| {
                if (!std.mem.eql(u8, r.title, o.title)) continue;
                if (k == self.row) row = i;
                r.selected = @min(o.selected, r.items.len - 1);
                r.scroll = o.scroll;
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
        if (err == error.QuickConnectNeeded) return self.startQuickConnect();
        if (err == error.ProfileNeeded) {
            // The server rejected the profile in use.
            self.clearPages();
            self.openPicker();
            self.picker.?.dropped += 1;
            return;
        }
        std.log.err("jellyfin: {t}", .{err});
        self.say(switch (err) {
            error.LoginRejected => "Login rejected. Check username and password in the config.",
            error.QuickConnectDisabled => "Quick Connect is off. Enable it in the dashboard (General), or put a login into the config.",
            error.NotPlayable => "This cannot be played here.",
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
        return self.button != .none and row.kind == .libraries;
    }

    fn currentMenu(self: *const Browser) ?Menu {
        const item = self.current() orelse return null;
        const on_home = self.currentPage() == .home;
        const menu = Menu.init(item, self.currentPage() != .list, on_home and self.home.?.rows[self.row].next_up);
        return if (menu.count > 0) menu else null;
    }

    /// Whether there is a context menu to open.
    pub fn hasMenu(self: *const Browser) bool {
        if (self.menu != null or self.controllers != null) return false;
        if (self.picker) |picker| return picker.removing == null and picker.selected < profiles.len();
        return self.currentMenu() != null;
    }

    fn handleMenu(self: *Browser, menu: *Menu, action: Action) void {
        if (menu.sub) return self.handleAudioMenu(menu, action);
        const last = menu.count - 1;
        switch (action) {
            .up => menu.selected = if (menu.selected == 0) last else menu.selected - 1,
            .down => menu.selected = if (menu.selected == last) 0 else menu.selected + 1,
            .back, .menu => self.dismiss(),
            .select => {
                const item = menu.item;
                const entry = menu.entries[menu.selected];
                if (entry == .audio) {
                    menu.sub = true;
                    menu.sub_selected = menu.sub_marked;
                    menu.sub_pinned = false;
                    return;
                }
                if (entry == .cancel) return self.dismiss();
                self.closeMenu();
                switch (entry) {
                    .audio, .cancel => unreachable,
                    .quit => self.quit = true,
                    .profiles => self.openPicker(),
                    .controllers => self.openControllers(),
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

    /// The tracks of the video, to start it with one of them.
    fn handleAudioMenu(self: *Browser, menu: *Menu, action: Action) void {
        const last = self.audio.?.tracks.len - 1;
        menu.sub_pinned = false;
        switch (action) {
            .up => menu.sub_selected = if (menu.sub_selected == 0) last else menu.sub_selected - 1,
            .down => menu.sub_selected = if (menu.sub_selected == last) 0 else menu.sub_selected + 1,
            .back => menu.sub = false,
            .menu => self.dismiss(),
            .select => {
                const item = menu.item;
                // mpv counts the audio tracks of the file from 1, in the same order.
                const aid: i64 = @intCast(menu.sub_selected + 1);
                self.closeMenu();
                self.load(.{ .audio = .{ .item = item, .aid = aid } });
            },
            else => {},
        }
    }

    /// Closes the menu, also from within the tracks.
    fn dismiss(self: *Browser) void {
        const over_video = if (self.menu) |menu| menu.over_video else false;
        self.closeMenu();
        if (self.picker == null and !over_video) self.pageFree();
    }

    /// The same menu from the user's picture, on the entry that is about it.
    fn openProfileMenu(self: *Browser) void {
        self.message = "";
        self.openLeave();
        const menu = &self.menu.?;
        menu.selected = std.mem.indexOfScalar(Entry, menu.entries[0..menu.count], .profiles) orelse 0;
    }

    /// Back, where there is no page to go to.
    fn backAtRoot(self: *Browser) void {
        if (self.client.config.back_opens_menu) self.openLeave();
    }

    /// The key for the menu to leave Clayfin; again, it closes it.
    pub fn quitMenu(self: *Browser, over_video: bool) void {
        if (self.menu) |menu| if (menu.entries[0] == .quit) return self.dismiss();
        self.closeControllers();
        self.closeMenu();
        if (self.picker) |*picker| picker.removing = null;
        self.openLeave();
        if (!over_video) return;
        // The other pages cannot be shown over a video.
        const menu = &self.menu.?;
        menu.over_video = true;
        menu.count = 0;
        menu.add(.quit);
        menu.add(.cancel);
    }

    /// Whether the menu is open over a video, and gets the keys.
    pub fn overVideo(self: *const Browser) bool {
        return if (self.menu) |menu| menu.over_video else false;
    }

    pub fn layoutOverVideo(self: *Browser, w: f32, h: f32) void {
        _ = self.frame.reset(.retain_capacity);
        self.layoutMenu(&self.menu.?, w, h, h / 720);
    }

    /// The menu to leave Clayfin.
    fn openLeave(self: *Browser) void {
        self.menu = .leave(self.picker == null and self.home != null and self.client.usesProfiles());
    }

    fn closeMenu(self: *Browser) void {
        self.menu = null;
        if (self.audio_load) |*future| {
            if (future.cancel(self.io)) |result| {
                var unused = result;
                unused.deinit();
            } else |_| {}
            self.audio_load = null;
        }
        if (self.audio) |*audio| audio.deinit();
        self.audio = null;
    }

    /// Asks for the audio tracks of the video whose menu just opened, or of
    /// the episode a show would start where select plays it (`direct`).
    fn loadAudio(self: *Browser, item: jellyfin.Item, direct: bool) void {
        if (appIndex(item) != null) return;
        if (item.folder() and !(direct and show(item))) return;
        self.audio_loaded.store(false, .release);
        self.audio_load = self.io.concurrent(workAudio, .{ self, item }) catch |err| {
            std.log.warn("jellyfin: audio tracks: {t}", .{err});
            return;
        };
    }

    fn workAudio(self: *Browser, item: jellyfin.Item) anyerror!jellyfin.AudioTracks {
        defer {
            self.audio_loaded.store(true, .release);
            self.wake();
        }
        return self.client.audioTracks(item);
    }

    /// Adds the entry to the open menu if there is a choice.
    fn pollAudio(self: *Browser) bool {
        if (self.audio_load == null or !self.audio_loaded.load(.acquire)) return false;
        const result = self.audio_load.?.await(self.io);
        self.audio_load = null;
        var audio = result catch |err| {
            // The menu works without; a lost login shows up elsewhere.
            std.log.warn("jellyfin: audio tracks: {t}", .{err});
            return false;
        };
        if (audio.tracks.len < 2) {
            audio.deinit();
            return false;
        }
        // Loads end with the menu, so it is still the one they belong to.
        const menu = &self.menu.?;
        menu.insertAudio();
        menu.sub_marked = preferredTrack(audio.tracks, self.client.config.audio);
        self.audio = audio;
        return true;
    }

    /// Catches up on what had to wait for the menu.
    fn pageFree(self: *Browser) void {
        _ = self.pollLoad();
        self.refresh();
    }

    /// Keys and buttons.
    pub fn handle(self: *Browser, action: Action) void {
        if (self.menu == null and self.info == null) self.follow();
        self.act(action);
    }

    /// Scrolls back to the selection, after the mouse scrolled somewhere else.
    fn follow(self: *Browser) void {
        switch (self.currentPage()) {
            .home => if (self.home) |home| {
                self.scroll.pinned = false;
                if (home.rows.len > 0) home.rows[self.row].scroll.pinned = false;
            },
            .list => self.levels.items[self.levels.items.len - 1].scroll.pinned = false,
            .search => self.search.?.scroll.pinned = false,
        }
    }

    /// The left mouse button.
    pub fn click(self: *Browser, target: mouse.Target, clicks: u8) void {
        if (self.controllers) |*page| {
            if (!page.click(target)) self.closeControllers();
            return;
        }
        if (self.menu == null) if (self.picker) |*picker| return self.picked(picker.click(target));
        if (self.menu != null or self.info != null) switch (target) {
            .panel => return,
            .entry => |i| {
                const menu = &self.menu.?;
                if (menu.sub) menu.sub_selected = i else menu.selected = i;
                return self.act(.select);
            },
            else => return if (self.menu != null) self.dismiss() else self.act(.back),
        };
        // The second half of a double click may hit the page that just opened.
        if (clicks > 1 and (target == .card or target == .item)) return;
        if (self.select(target)) return self.act(.select);
        switch (target) {
            .back => self.act(.back),
            .search => self.act(.search),
            .profiles => self.openProfileMenu(),
            .retry => self.act(.select),
            .field => self.search.?.focus = .field,
            .key => |key| {
                self.message = "";
                self.search.?.clickKey(key.row, key.column);
            },
            .shift => |shift| {
                // Almost everything that is visible, to keep some context.
                const row = &self.home.?.rows[shift.row];
                const step = cardStep(row.kind) * @as(f32, @floatFromInt(@max(self.row_fits[@intFromEnum(row.kind)] -| 1, 1)));
                row.scroll.by(if (shift.forward) step else -step);
            },
            else => {},
        }
    }

    /// The right mouse button opens the context menu.
    pub fn rightClick(self: *Browser, target: ?mouse.Target) void {
        if (self.controllers != null) return;
        if (self.menu == null) if (self.picker) |*picker| return picker.rightClick(target);
        if (self.menu != null or self.info != null) {
            if (target != null and target.? == .panel) return;
            return if (self.menu != null) self.dismiss() else self.act(.back);
        }
        if (!self.select(target orelse return)) return;
        self.act(.menu);
        if (self.menu) |*menu| menu.at = .{ .x = mouse.x, .y = mouse.y };
    }

    /// Positive steps lead right and down. Touchpads send fractions.
    pub fn wheel(self: *Browser, target: ?mouse.Target, right: f32, down: f32) void {
        if (self.picker != null or self.controllers != null) return;
        if (self.menu) |*menu| {
            if (!menu.sub) return;
            // Whole tracks, but touchpads send fractions.
            menu.sub_wheel += down;
            while (@abs(menu.sub_wheel) >= 1) {
                const forward = menu.sub_wheel > 0;
                menu.sub_wheel -= if (forward) 1 else -1;
                menu.sub_top = if (forward) menu.sub_top + 1 else menu.sub_top -| 1;
                menu.sub_pinned = true;
            }
            return;
        }
        if (self.info) |*info| return info.scroll.by(down * notch);
        if (self.busy()) return;
        switch (self.currentPage()) {
            .list => self.levels.items[self.levels.items.len - 1].scroll.by(down * notch),
            .search => self.search.?.scroll.by(down * notch),
            .home => {
                const home = self.home orelse return;
                if (down != 0) self.scroll.by(down * notch);
                const row = switch (target orelse return) {
                    .card => |card_| card_.row,
                    .shift => |shift| shift.row,
                    else => return,
                };
                if (right != 0 and row < home.rows.len) home.rows[row].scroll.by(right * notch);
            },
        }
    }

    /// Selects an item without scrolling. Returns false for anything else.
    fn select(self: *Browser, target: mouse.Target) bool {
        switch (target) {
            .card => |card_| {
                const row = &self.home.?.rows[card_.row];
                self.row = card_.row;
                self.scroll.pinned = true;
                row.selected = card_.item;
                row.scroll.pinned = true;
                if (row.kind == .libraries) self.button = .none;
            },
            .item => |i| if (self.currentPage() == .search) self.search.?.clickResult(i) else {
                const level = &self.levels.items[self.levels.items.len - 1];
                level.selected = i;
                level.scroll.pinned = true;
            },
            else => return false,
        }
        return true;
    }

    /// The server as the phone reaches it.
    fn phoneAddress(self: *const Browser) []const u8 {
        const config = self.client.config;
        return if (config.external_url.len > 0) config.external_url else config.server;
    }

    fn makeQr(self: *Browser, code: []const u8) void {
        images.dropTexture(&self.qr);
        if (code.len == 0) return;
        var buf: [512]u8 = undefined;
        // The web app fills in the code, also after signing in first.
        const url = std.fmt.bufPrint(&buf, "{s}/web/#/quickconnect?code={s}", .{ self.phoneAddress(), code }) catch "";
        images.setQr(&self.qr, url) catch std.log.warn("quick connect: the address is too long for a QR code", .{});
    }

    fn act(self: *Browser, action: Action) void {
        if (self.controllers) |*page| {
            if (!page.handle(action)) self.closeControllers();
            return;
        }
        if (self.menu) |*menu| return self.handleMenu(menu, action);
        if (self.picker) |*picker| return self.picked(picker.handle(action));
        if (self.quick != null) {
            // Back to the profiles, if Quick Connect was to add one.
            if (action != .back) return;
            if (profiles.len() == 0) return self.backAtRoot();
            self.quick.?.deinit();
            self.quick = null;
            return self.openPicker();
        }
        if (self.info) |*info| {
            if (info.handle(action)) return;
            info.deinit();
            self.info = null;
            return self.refresh();
        }
        if (action == .menu) {
            self.message = "";
            self.menu = self.currentMenu();
            if (self.menu) |menu| self.loadAudio(menu.item, self.currentPage() != .list);
            return;
        }
        if (self.busy()) {
            if (action == .back and (self.home != null or self.search != null)) {
                self.cancel();
                self.refresh();
            } else if (action == .back) self.backAtRoot();
            return;
        }
        if (self.currentPage() == .search) return self.handleSearch(action);
        if (action == .search) return self.openSearch();
        if (self.currentPage() == .list) return self.handleList(action);
        if (action == .back) return self.backAtRoot();
        if (self.home == null) {
            if (action == .select) self.load(.home); // retry
            return;
        }
        self.message = "";
        const rows = self.home.?.rows;
        if (rows.len == 0) return;
        const row = &rows[self.row];
        // Up and down stop at the first and last row; within a row, either
        // end jumps to the other one.
        switch (action) {
            .up => self.row -|= 1,
            .down => self.row = @min(self.row + 1, rows.len - 1),
            .left, .right => self.moveInRow(row, action == .right),
            .select => {
                if (self.onButton(row.*)) return if (self.button == .search) self.openSearch() else self.openProfileMenu();
                const item = row.items[row.selected];
                if (appIndex(item)) |i| {
                    self.launch = i;
                } else if (show(item)) self.load(.{ .first = item }) else self.choose(item);
            },
            else => {},
        }
    }

    fn moveInRow(self: *Browser, row: *jellyfin.Row, forward: bool) void {
        // Behind the libraries: the search button, then the user's picture.
        const buttons: usize = if (row.kind != .libraries) 0 else if (self.client.usesProfiles()) 2 else 1;
        const n = row.items.len;
        const total = n + buttons;
        const at: usize = switch (self.button) {
            .none => row.selected,
            .search => n,
            .profile => n + 1,
        };
        const to = if (forward) (at + 1) % total else (at + total - 1) % total;
        if (to < n) {
            if (row.kind == .libraries) self.button = .none;
            row.selected = to;
        } else self.button = if (to == n) .search else .profile;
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
        return self.picker == null and self.controllers == null and self.searchFree();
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

    /// The selected one says how long it takes from now and when it would end.
    fn detail(self: *Browser, item: jellyfin.Item, selected: bool) []const u8 {
        const a = self.frame.allocator();
        const text = if (selected) self.endFacts(item) orelse self.facts(item) else self.facts(item);
        if (item.folder() or !item.played()) return text;
        if (text.len == 0) return "Played";
        return std.fmt.allocPrint(a, "Played  ·  {s}", .{text}) catch text;
    }

    fn endFacts(self: *Browser, item: jellyfin.Item) ?[]const u8 {
        const t = item.timing() orelse return null;
        const a = self.frame.allocator();
        var buf: [64]u8 = undefined;
        const end = pause.untilEnd(&buf, t.duration, t.position);
        const year = if (item.is("Movie")) item.ProductionYear else null;
        if (year) |y| return std.fmt.allocPrint(a, "{d}  ·  {s}", .{ y, end }) catch null;
        return a.dupe(u8, end) catch null;
    }

    fn facts(self: *Browser, item: jellyfin.Item) []const u8 {
        const a = self.frame.allocator();
        if (item.timing()) |t| {
            var buf: [24]u8 = undefined;
            const minutes = clock.length(&buf, clock.wholeMinutes(t.duration));
            const year = if (item.is("Movie")) item.ProductionYear else null;
            if (year) |y| return std.fmt.allocPrint(a, "{d}  ·  {s}", .{ y, minutes }) catch "";
            return a.dupe(u8, minutes) catch "";
        }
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

        if (self.controllers != null or self.picker != null) return self.layoutOver(a, w, h, s, pad, inner);
        const loading = self.busy();
        const page = self.currentPage();
        const on_home = !loading and page == .home and self.home != null;
        // On the home page the gap at the top scrolls with the rows, so they
        // go up to the edge of the screen.
        const scrolled_gap: f32 = if (on_home and self.message.len == 0 and self.home.?.rows.len > 0) 24 else 0;
        const top = if (on_home) 24 * s - scrolled_gap * s else pad;
        const time = Clock.now(a, s);
        const head_w = @max(inner - time.room(s), 1);

        var root = ui.box(w, h, ui.none, 0);
        root.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        root.layout.padding = .{ .left = @intFromFloat(pad), .right = @intFromFloat(pad), .top = @intFromFloat(top), .bottom = 0 };
        ui.open(root);
        defer ui.close();

        // Clay allows only 10 clip containers, so long texts are shortened instead.
        if (!loading and page == .search) {
            const room = self.layoutBack(head_w, search_field_h * s, s);
            self.search.?.layoutField(a, s, room);
            ui.close();
            ui.leaf(line(inner, 20 * s));
        } else if (!on_home) {
            const title = if (loading) self.loading_title else if (self.levels.getLastOrNull()) |l| l.title else "Jellyfin";
            const room = self.layoutBack(inner, 64 * s, s);
            self.textLine(title, 34 * s, ui.white, room, 64 * s);
            ui.close();
        }
        defer if (self.menu) |*menu| self.layoutMenu(menu, w, h, s);
        defer if (self.info) |*info| info.layout(a, w, h, s);
        // After the page, so it lies over the rows, and before menu and info.
        // The shade fades in as the rows scroll up; before, the corner is the
        // page's empty top.
        defer time.layout(w, pad, s, if (on_home) std.math.clamp(self.scroll.position / row_title_h, 0, 1) else 0);
        if (loading) return ui.text(if (self.waking_shown) "Waking up the server …" else "Loading …", 24 * s, ui.grey);
        const message_h = if (self.message.len > 0) 52 * s else 0;
        if (self.message.len > 0) self.textLine(self.message, 24 * s, ui.white, if (on_home) head_w else inner, message_h);

        if (page == .search) {
            self.search.?.layout(self.images, a, s, inner, h - pad - 76 * s - message_h - 12 * s);
        } else if (page == .list) {
            self.layoutList(&self.levels.items[self.levels.items.len - 1], a, s, inner, h - pad - 64 * s - message_h);
        } else if (self.home) |home| {
            self.layoutHome(home.rows, s, inner, inner + pad, h - top - message_h, scrolled_gap);
        } else if (self.quick) |*quick| {
            self.layoutQuick(quick.code(), s, inner, h - top - 64 * s - message_h);
        } else {
            var retry = line(inner, 40 * s);
            mouse.spot(&retry, .retry);
            ui.open(retry);
            ui.text(if (mouse.enabled) "Click here to try again" else "Press select to try again", 24 * s, if (mouse.over(.retry)) ui.white else ui.grey);
            ui.close();
        }
    }

    const search_field_h = 56;

    /// The time of day at the top right, on every page in the same place: on
    /// the line of the start page's first title, above the search button.
    const Clock = struct {
        time: []const u8,
        w: f32,

        const size = 24;

        /// `a` keeps the text until the frame is drawn.
        fn now(a: std.mem.Allocator, s: f32) Clock {
            const buf = a.alloc(u8, 8) catch return .{ .time = "", .w = 0 };
            const time = clock.timeOfDay(buf, pause.wallNow().minute);
            return .{ .time = time, .w = @ceil(drawnWidth(time, size * s)) };
        }

        /// The width lines up there have to leave for it.
        fn room(self: Clock, s: f32) f32 {
            return self.w + 24 * s;
        }

        /// The rows of the start page scroll up under it; `shade` (0 to 1)
        /// darkens the corner behind it then.
        fn layout(self: Clock, w: f32, pad: f32, s: f32, shade: f32) void {
            const time = self.time;
            const time_w = self.w;
            const y = 24 * s;
            const line_h = row_title_h * s;
            if (shade > 0) {
                // Over the whole width, dark behind the digits and fading out
                // downwards. Beyond the top and the sides, so it fades only
                // into the page.
                const fade = 48 * s;
                const black = c.Clay_Color{ .r = 0, .g = 0, .b = 0, .a = 200 * @min(shade, 1) };
                var dark = ui.box(w + 2 * fade, y + line_h + 2 * fade, black, fade);
                dark.floating.attachTo = c.CLAY_ATTACH_TO_ROOT;
                dark.floating.offset = .{ .x = -fade, .y = -fade };
                ui.fadeOut(&dark);
                ui.leaf(dark);
            }
            var at = line(time_w, line_h);
            at.floating.attachTo = c.CLAY_ATTACH_TO_ROOT;
            at.floating.offset = .{ .x = w - pad - time_w, .y = y };
            ui.open(at);
            ui.outlinedText(time, size * s, ui.white);
            ui.close();
        }
    };

    /// The controllers, or "Who is watching?".
    fn layoutOver(self: *Browser, a: std.mem.Allocator, w: f32, h: f32, s: f32, pad: f32, inner: f32) void {
        var root = ui.box(w, h, ui.none, 0);
        root.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        root.layout.padding = .{ .left = @intFromFloat(pad), .right = @intFromFloat(pad), .top = @intFromFloat(pad), .bottom = 0 };
        ui.open(root);
        defer ui.close();
        // The mouse's way back to the start page.
        const back_h = 64 * s;
        defer if (self.menu) |*menu| self.layoutMenu(menu, w, h, s);
        defer Clock.now(a, s).layout(w, pad, s, 0);
        const top = line(inner, back_h);
        ui.open(top);
        if (mouse.enabled and (self.controllers != null or self.client.userId() != null)) roundButton(.back, .back, 44 * s, 24 * s, false);
        ui.close();
        const room = @max(h - pad - back_h, 1);
        if (self.controllers) |*page| page.layout(a, inner, room, w, h, s) else self.picker.?.layout(self.images, a, inner, room, w, h, s);
    }

    fn layoutQuick(self: *Browser, code: []const u8, s: f32, w: f32, h: f32) void {
        const with_qr = code.len > 0 and self.qr.texture != 0;
        // Whole pixels per module, so all modules are equally wide.
        const modules = self.qr.w;
        const qr_size = if (with_qr) @floor(@min(300 * s, h - 40 * s, w / 3) / modules) * modules else 0;
        const gap = 48 * s;
        var row = ui.box(w, @max(h, 1), ui.none, 0);
        row.layout.childGap = @intFromFloat(gap);
        ui.open(row);
        defer ui.close();

        const text_w = if (with_qr) @max(w - qr_size - gap, 1) else w;
        var column = ui.box(text_w, @max(h, 1), ui.none, 0);
        column.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        ui.open(column);
        ui.leaf(line(text_w, 40 * s));
        self.textLine("Sign in with Quick Connect", 28 * s, ui.white, text_w, 48 * s);
        ui.open(line(text_w, 150 * s));
        if (code.len > 0) ui.text(code, 120 * s, ui.white) else ui.text("Connecting …", 24 * s, ui.grey);
        ui.close();
        if (with_qr) {
            self.textLine("Scan the QR code with your phone, sign in and press Authorize.", 22 * s, ui.grey, text_w, 40 * s);
            self.textLine("Or enter the code in a Jellyfin app: Settings → Quick Connect.", 22 * s, ui.grey, text_w, 40 * s);
        } else {
            self.textLine("Enter this code in a Jellyfin app where you are signed in: Settings → Quick Connect.", 22 * s, ui.grey, text_w, 40 * s);
        }
        self.textLine(self.phoneAddress(), 22 * s, ui.grey, text_w, 40 * s);
        ui.close();

        if (!with_qr) return;
        // Level with the title, below the same empty line as the text.
        var spaced = ui.box(qr_size, qr_size + 40 * s, ui.none, 0);
        spaced.layout.padding.top = @intFromFloat(40 * s);
        ui.open(spaced);
        var picture = ui.box(qr_size, qr_size, ui.none, 8 * s);
        picture.image.imageData = &self.qr;
        ui.leaf(picture);
        ui.close();
    }

    /// Opens a line that starts with a back button for the mouse, if there is
    /// a way back. Returns the width that is left.
    fn layoutBack(self: *const Browser, w: f32, h: f32, s: f32) f32 {
        const gap = 16 * s;
        var outer = line(w, h);
        outer.layout.childGap = @intFromFloat(gap);
        ui.open(outer);
        // On the Quick Connect page back leads to the profiles, if there are any.
        const useful = if (self.quick != null) profiles.len() > 0 else if (self.busy()) self.home != null or self.search != null else self.currentPage() != .home;
        if (!mouse.enabled or !useful) return w;
        const size = 44 * s;
        roundButton(.back, .back, size, 24 * s, false);
        return @max(w - size - gap, 1);
    }

    fn roundButton(target: mouse.Target, icon: Icon, size: f32, icon_size: f32, faint: bool) void {
        var face = ui.box(size, size, if (mouse.over(target) and !faint) ui.hover else ui.dim, size / 2);
        face.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        mouse.spot(&face, target);
        ui.open(face);
        ui.icon(icon, icon_size, if (faint) ui.grey else ui.white);
        ui.close();
    }

    fn layoutMenu(self: *Browser, menu: *Menu, w: f32, h: f32, s: f32) void {
        const row_h = 44 * s;
        const pad = 12 * s;
        const p: u16 = @intFromFloat(pad);
        const inner = 400 * s;
        const title_h = 40 * s;
        const panel_w = inner + 2 * pad;
        const a = self.frame.allocator();
        const tracks = if (menu.sub) self.audio.?.tracks else &.{};
        const total = if (menu.sub) tracks.len else menu.count;
        // Only the tracks can be too many for the screen.
        const fits: usize = @intFromFloat(@max((h - 2 * pad - title_h - 48 * s) / row_h, 1));
        const visible = @min(total, fits);
        var first: usize = 0;
        if (menu.sub) {
            if (!menu.sub_pinned) {
                if (menu.sub_selected < menu.sub_top) menu.sub_top = menu.sub_selected;
                if (menu.sub_selected >= menu.sub_top + visible) menu.sub_top = menu.sub_selected + 1 - visible;
            }
            menu.sub_top = @min(menu.sub_top, total - visible);
            first = menu.sub_top;
        }
        const panel_h = title_h + @as(f32, @floatFromInt(visible)) * row_h + 2 * pad;

        var shade = ui.box(w, h, ui.none, 0);
        shade.floating.attachTo = c.CLAY_ATTACH_TO_ROOT;
        if (menu.at) |at| {
            shade.layout.padding.left = @intFromFloat(@max(@min(at.x, w - panel_w), 0));
            shade.layout.padding.top = @intFromFloat(@max(@min(at.y, h - panel_h), 0));
        } else {
            // Dims the page and centers the menu on it.
            shade.backgroundColor = .{ .r = 0, .g = 0, .b = 0, .a = 150 };
            shade.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        }
        mouse.spot(&shade, .outside);
        ui.open(shade);
        defer ui.close();

        var panel = ui.box(panel_w, panel_h, ui.panel, 12 * s);
        if (menu.at != null) panel.backgroundColor.a = 255;
        mouse.spot(&panel, .panel);
        panel.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        panel.layout.padding = .{ .left = p, .right = p, .top = p, .bottom = p };
        ui.open(panel);
        defer ui.close();
        var title = line(inner, title_h);
        title.layout.padding.left = @intFromFloat(16 * s);
        ui.open(title);
        const name = menu.item.Name orelse "?";
        const heading = if (!menu.sub) name else if (self.audio.?.episode) |episode|
            // Which episode the show would start.
            std.fmt.allocPrint(a, "Audio track  ·  S{d}:E{d} {s}", .{ episode.ParentIndexNumber orelse 0, episode.IndexNumber orelse 0, episode.Name orelse "?" }) catch name
        else
            std.fmt.allocPrint(a, "Audio track  ·  {s}", .{name}) catch name;
        ui.text(fit(a, heading, 18 * s, inner - 32 * s), 18 * s, ui.grey);
        ui.close();
        const selected = if (menu.sub) menu.sub_selected else menu.selected;
        for (first..first + visible) |i| {
            var row = ui.box(inner, row_h, if (i == selected) ui.accent else if (mouse.over(.{ .entry = i })) ui.dim else ui.none, 8 * s);
            mouse.spot(&row, .{ .entry = i });
            row.layout.childAlignment.y = c.CLAY_ALIGN_Y_CENTER;
            row.layout.padding.left = @intFromFloat(16 * s);
            row.layout.childGap = @intFromFloat(14 * s);
            ui.open(row);
            if (menu.sub) {
                // A dot marks what the preferred languages would choose.
                ui.leaf(ui.box(10 * s, 10 * s, if (i == menu.sub_marked) ui.white else ui.none, 5 * s));
                ui.text(fit(a, tracks[i].label, 20 * s, inner - 56 * s), 20 * s, ui.white);
            } else ui.text(menu.entries[i].label(), 20 * s, ui.white);
            ui.close();
        }
    }

    fn textLine(self: *Browser, string: []const u8, size: f32, color: c.Clay_Color, w: f32, h: f32) void {
        ui.open(line(w, h));
        ui.text(fit(self.frame.allocator(), string, size, w), size, color);
        ui.close();
    }

    const row_title_h = 40;
    const search_w = 45; // search button, as high as the libraries
    const card_gap = 12;
    const frame_w = 4; // border around the selected card

    /// Libraries are as wide as their names, with about the room around them
    /// that the search button has around its icon. In units.
    const library_pad = 14;
    const library_text = 17;
    fn libraryWidth(item: jellyfin.Item, s: f32) f32 {
        const name = item.Name orelse "?";
        const text_w = drawnWidth(name, library_text * s) / s;
        return std.math.clamp(text_w + 2 * library_pad, search_w, 260);
    }

    fn cardSize(kind: RowKind) struct { w: f32, h: f32, labels: f32 } {
        return switch (kind) {
            .libraries => .{ .w = 160, .h = search_w, .labels = 0 }, // w: on average
            .wide => .{ .w = 240, .h = 135, .labels = 66 },
            .posters => .{ .w = 140, .h = 210, .labels = 66 },
        };
    }

    fn rowHeight(row: jellyfin.Row) f32 {
        const size = cardSize(row.kind);
        return row_title_h + size.h + 2 * frame_w + size.labels + 10;
    }

    /// From one card to the next.
    fn cardStep(kind: RowKind) f32 {
        return cardSize(kind).w + 2 * frame_w + card_gap;
    }

    /// `inner` is the width without the margins, `edge` up to the right edge
    /// of the screen.
    /// `gap` is empty room above the first row that scrolls with them.
    fn layoutHome(self: *Browser, rows: []jellyfin.Row, s: f32, inner: f32, edge: f32, height: f32, gap: f32) void {
        if (rows.len == 0) return ui.text("No videos", 24 * s, ui.grey);
        // Scroll only as far as needed to show the selected row completely.
        const room = height / s - gap;
        self.scroll.update(rowTop(rows, firstRow(rows, self.row, room)), rowTop(rows, firstRow(rows, rows.len - 1, room)));
        var first: usize = 0;
        var y = gap - self.scroll.position;
        while (first < rows.len - 1 and y + rowHeight(rows[first]) <= 0) : (first += 1) y += rowHeight(rows[first]);

        var all = ui.box(edge, height, ui.none, 0);
        all.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        ui.openClip(all, 0, y * s);
        defer ui.closeClip();
        for (rows[first..], first..) |*row, i| {
            if (y * s >= height or !ui.canClip()) break;
            y += rowHeight(row.*);
            self.layoutRow(row, i, s, inner, edge);
        }
    }

    fn layoutRow(self: *Browser, row: *jellyfin.Row, i: usize, s: f32, inner: f32, edge: f32) void {
        const step = cardStep(row.kind);
        const libraries = row.kind == .libraries;
        const gap = card_gap * s;
        const buttons: f32 = if (self.client.usesProfiles()) 2 else 1;
        const room = if (libraries) @max(inner - buttons * ((search_w + 2 * frame_w) * s + gap), 1) else inner;
        const fits: usize = @intFromFloat(@max((room / s + card_gap) / step, 1));
        self.row_fits[@intFromEnum(row.kind)] = fits;
        if (libraries) {
            // Of different widths: the selected one as near the middle as it goes.
            var total: f32 = 0;
            var selected_mid: f32 = 0;
            for (row.items, 0..) |item, n| {
                const card_w = libraryWidth(item, s) + 2 * frame_w;
                if (n == row.selected) selected_mid = total + card_w / 2;
                total += card_w + card_gap;
            }
            const last = @max(total - card_gap - room / s, 0);
            row.scroll.update(@max(selected_mid - room / s / 2, 0), last);
        } else row.scroll.update(step * @as(f32, @floatFromInt(row.selected -| fits / 2)), step * @as(f32, @floatFromInt(row.items.len -| fits)));

        var outer = ui.box(edge, rowHeight(row.*) * s, ui.none, 0);
        outer.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        ui.open(outer);
        defer ui.close();
        self.layoutRowTitle(row, i, inner, s);

        var below = std.mem.zeroes(c.Clay_ElementDeclaration);
        below.layout.childGap = @intFromFloat(gap);
        ui.open(below);
        defer ui.close();
        // Beyond the margin, so it is visible that the row goes on.
        const view = if (libraries) room else edge;
        // Libraries are few: all of them, the clip hides the rest.
        var window = row.scroll.window(step, view / s, row.items.len);
        if (libraries) window = .{ .first = 0, .end = row.items.len, .hidden = row.scroll.position };
        var cards = ui.box(view, (rowHeight(row.*) - row_title_h) * s, ui.none, 0);
        cards.layout.childGap = @intFromFloat(gap);
        ui.openClip(cards, -window.hidden * s, 0);
        const on_button = self.onButton(row.*);
        for (row.items[window.first..window.end], window.first..) |item, n| {
            self.card(row.*, item, i == self.row and n == row.selected and !on_button, .{ .card = .{ .row = i, .item = n } }, s);
        }
        ui.closeClip();
        if (libraries) searchButton(i == self.row and on_button and self.button == .search, s);
        if (libraries and self.client.usesProfiles()) self.profileButton(i == self.row and on_button and self.button == .profile, s);
    }

    fn rowTop(rows: []const jellyfin.Row, index: usize) f32 {
        var y: f32 = 0;
        for (rows[0..index]) |row| y += rowHeight(row);
        return y;
    }

    /// The first row to show so that `last` is completely visible.
    fn firstRow(rows: []const jellyfin.Row, last: usize, height: f32) usize {
        var first = last;
        var used = rowHeight(rows[first]);
        while (first > 0) : (first -= 1) {
            used += rowHeight(rows[first - 1]);
            if (used > height) break;
        }
        return first;
    }

    /// With arrows for the mouse if the row goes on.
    fn layoutRowTitle(self: *Browser, row: *const jellyfin.Row, i: usize, w: f32, s: f32) void {
        const h = row_title_h * s;
        const size = 28 * s;
        const gap = 8 * s;
        var outer = line(w, h);
        outer.layout.childGap = @intFromFloat(gap);
        ui.open(outer);
        defer ui.close();
        const arrows = mouse.enabled and row.scroll.last > 0;
        const title_w = if (arrows) @max(w - 2 * (size + gap), 1) else w;
        self.textLine(row.title, 20 * s, if (i == self.row) ui.white else ui.grey, title_w, h);
        if (!arrows) return;
        roundButton(.{ .shift = .{ .row = i, .forward = false } }, .scroll_left, size, 18 * s, row.scroll.goal <= 0);
        roundButton(.{ .shift = .{ .row = i, .forward = true } }, .scroll_right, size, 18 * s, row.scroll.goal >= row.scroll.last);
    }

    fn searchButton(active: bool, s: f32) void {
        const b = frame_w * s;
        var border = ui.box(search_w * s + 2 * b, search_w * s + 2 * b, if (active) ui.accent else if (mouse.over(.search)) ui.hover else ui.none, search_w * s / 2 + b);
        mouse.spot(&border, .search);
        border.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        ui.open(border);
        defer ui.close();
        var face = ui.box(search_w * s, search_w * s, ui.dim, search_w * s / 2);
        face.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        ui.open(face);
        defer ui.close();
        ui.icon(.search, 21 * s, ui.white);
    }

    /// The picture of the user, to switch to another profile.
    fn profileButton(self: *Browser, active: bool, s: f32) void {
        const b = frame_w * s;
        var border = ui.box(search_w * s + 2 * b, search_w * s + 2 * b, if (active) ui.accent else if (mouse.over(.profiles)) ui.hover else ui.none, search_w * s / 2 + b);
        mouse.spot(&border, .profiles);
        border.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        ui.open(border);
        defer ui.close();
        var face = ui.box(search_w * s, search_w * s, ui.dim, search_w * s / 2);
        face.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        const user = self.home.?.user;
        const id = self.client.userId() orelse "";
        const path = user.picture(self.frame.allocator(), id, @intFromFloat(search_w * @ceil(s * 2) / 2));
        const image = if (path) |p| self.images.get(p) else null;
        if (image) |img| {
            face.backgroundColor = ui.none;
            face.image.imageData = img;
        }
        ui.open(face);
        defer ui.close();
        if (image == null) ui.icon(.profile, 21 * s, ui.white);
    }

    fn card(self: *Browser, row: jellyfin.Row, item: jellyfin.Item, active: bool, target: mouse.Target, s: f32) void {
        const a = self.frame.allocator();
        const size = cardSize(row.kind);
        const w = (if (row.kind == .libraries) libraryWidth(item, s) else size.w) * s;
        const h = size.h * s;
        const b = frame_w * s;

        var outer = ui.box(w + 2 * b, h + 2 * b + size.labels * s, ui.none, 0);
        outer.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        mouse.spot(&outer, target);
        ui.open(outer);
        defer ui.close();

        var border = ui.box(w + 2 * b, h + 2 * b, if (active) ui.accent else if (mouse.over(target)) ui.hover else ui.none, 10 * s);
        border.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        ui.open(border);
        var picture = ui.box(w, h, ui.dim, 7 * s);
        picture.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        const name = item.Name orelse "?";
        if (row.kind == .libraries) {
            ui.open(picture);
            ui.text(fit(a, name, library_text * s, w - 2 * library_pad * s), library_text * s, ui.white);
            ui.close();
            ui.close();
            return;
        }
        // Few fixed sizes, so resizing the window does not reload everything.
        const q = @ceil(s * 2) / 2;
        const app = appIndex(item);
        const path = if (app) |i| apps.cover(i) else item.cover(a, row.kind == .wide, @intFromFloat(size.w * q), @intFromFloat(size.h * q));
        const cover = if (path) |p| self.images.get(p) else null;
        const percent: f64 = if (item.UserData) |data| data.PlayedPercentage orelse 0 else 0;
        const started = !item.folder() and percent > 0 and percent < 100;
        if (cover) |image| {
            picture.backgroundColor = ui.none;
            picture.image.imageData = image;
        }
        if (started) picture.layout.childAlignment.y = c.CLAY_ALIGN_Y_BOTTOM;
        picture.layout.padding.bottom = @intFromFloat(8 * s);
        ui.open(picture);
        // Without a cover, an app shows its name.
        if (app != null and cover == null) ui.text(fit(a, name, 20 * s, w - 16 * s), 20 * s, ui.white);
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
        // Below the selected one, how long it takes and when it would end. It
        // may reach under the next card, whose third line is empty.
        if (active) if (item.timing()) |t| {
            const buf = a.alloc(u8, 64) catch return ui.close();
            ui.open(line(w, 20 * s));
            ui.text(pause.untilEnd(buf, t.duration, t.position), 13 * s, ui.white);
            ui.close();
        };
        ui.close();
    }

    fn layoutList(self: *Browser, l: *Level, a: std.mem.Allocator, s: f32, inner: f32, height: f32) void {
        const pad = 48 * s;
        const row_u = 52;
        const row_h = row_u * s;
        const items = l.listing.items;
        if (items.len == 0) return ui.text("No videos", 24 * s, ui.grey);

        // Only the visible rows are declared; the selection stays centered.
        self.page = @intFromFloat(@max((height - pad / 2) / row_h, 1));
        l.scroll.update(@floatFromInt((l.selected -| self.page / 2) * row_u), @floatFromInt((items.len -| self.page) * row_u));
        const window = l.scroll.window(row_u, @floatFromInt(self.page * row_u), items.len);
        var list = ui.box(inner, @as(f32, @floatFromInt(self.page)) * row_h, ui.none, 0);
        list.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        ui.openClip(list, 0, -window.hidden * s);
        defer ui.closeClip();
        for (items[window.first..window.end], window.first..) |item, i| {
            const active = i == l.selected;
            var row = ui.box(inner, row_h, if (active) ui.accent else if (mouse.over(.{ .item = i })) ui.dim else ui.none, 8 * s);
            mouse.spot(&row, .{ .item = i });
            row.layout.childAlignment.y = c.CLAY_ALIGN_Y_CENTER;
            row.layout.padding.left = @intFromFloat(16 * s);
            row.layout.childGap = @intFromFloat(16 * s);
            ui.open(row);
            const right_text = self.detail(item, active);
            // The end time of the selected one takes the room it needs, up to half.
            const side = std.math.clamp(textWidth(right_text, 20 * s) + 4 * s, 180 * s, inner / 2);
            const name_w = @max(inner - side - 48 * s, 1);
            ui.open(line(name_w, row_h));
            ui.text(fit(a, self.label(item), 24 * s, name_w), 24 * s, ui.white);
            ui.close();
            var right = ui.box(side, row_h, ui.none, 0);
            right.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_RIGHT, .y = c.CLAY_ALIGN_Y_CENTER };
            ui.open(right);
            ui.text(fit(a, right_text, 20 * s, side), 20 * s, if (active) ui.white else ui.grey);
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
