// SPDX-License-Identifier: GPL-3.0-or-later
//! Small Jellyfin client: login, listings, images, stream URLs.
//! Calls block, but may run on several threads at once.
const std = @import("std");
const Config = @import("config.zig").Config;
const media_info = @import("media_info.zig");
const language = @import("language.zig");
const Scroll = @import("scroll.zig").Scroll;
const profiles = @import("profiles.zig");

pub const ticks_per_second = 10_000_000;

pub const Item = struct {
    Id: []const u8,
    Name: ?[]const u8 = null,
    Type: []const u8 = "",
    CollectionType: ?[]const u8 = null,
    MediaType: ?[]const u8 = null,
    LocationType: ?[]const u8 = null,
    IsFolder: ?bool = null,
    SeriesId: ?[]const u8 = null,
    SeriesName: ?[]const u8 = null,
    ParentIndexNumber: ?i64 = null,
    IndexNumber: ?i64 = null,
    ProductionYear: ?i64 = null,
    RunTimeTicks: ?i64 = null,
    UserData: ?struct { PlaybackPositionTicks: ?i64 = null, PlayedPercentage: ?f64 = null, Played: ?bool = null } = null,
    ImageTags: ?struct { Primary: ?[]const u8 = null, Thumb: ?[]const u8 = null } = null,
    BackdropImageTags: ?[]const []const u8 = null,
    SeriesPrimaryImageTag: ?[]const u8 = null,
    ParentThumbItemId: ?[]const u8 = null,
    ParentThumbImageTag: ?[]const u8 = null,
    ParentBackdropItemId: ?[]const u8 = null,
    ParentBackdropImageTags: ?[]const []const u8 = null,

    pub fn folder(item: Item) bool {
        return item.IsFolder orelse false;
    }

    pub fn played(item: Item) bool {
        const data = item.UserData orelse return false;
        return data.Played orelse false;
    }

    /// Stopped somewhere in the middle.
    pub fn started(item: Item) bool {
        const data = item.UserData orelse return false;
        return !item.folder() and (data.PlaybackPositionTicks orelse 0) > 0;
    }

    /// Length and where it was stopped, in seconds; null for folders and
    /// videos without a known length.
    pub fn timing(item: Item) ?struct { duration: f64, position: f64 } {
        if (item.folder()) return null;
        const ticks = item.RunTimeTicks orelse return null;
        if (ticks <= 0) return null;
        const at = if (item.started()) item.UserData.?.PlaybackPositionTicks.? else 0;
        const per: f64 = ticks_per_second;
        return .{ .duration = @as(f64, @floatFromInt(ticks)) / per, .position = @as(f64, @floatFromInt(@min(at, ticks))) / per };
    }

    pub fn is(item: Item, kind: []const u8) bool {
        return std.mem.eql(u8, item.Type, kind);
    }

    fn collection(item: Item, kind: []const u8) bool {
        return std.mem.eql(u8, item.CollectionType orelse return false, kind);
    }

    const Image = struct { id: []const u8, kind: []const u8, tag: []const u8 };

    fn image(item: Item, wide: bool) ?Image {
        const episode = item.is("Episode");
        if (!wide and (episode or item.is("Season"))) {
            if (item.SeriesId) |id| if (item.SeriesPrimaryImageTag) |tag| return .{ .id = id, .kind = "Primary", .tag = tag };
        }
        const tags = item.ImageTags;
        const primary: ?Image = if (tags) |t| if (t.Primary) |tag| .{ .id = item.Id, .kind = "Primary", .tag = tag } else null else null;
        // The primary image of an episode is a still, otherwise it is a poster.
        if (!wide or episode) if (primary) |p| return p;
        if (wide) {
            if (tags) |t| if (t.Thumb) |tag| return .{ .id = item.Id, .kind = "Thumb", .tag = tag };
            if (firstTag(item.BackdropImageTags)) |tag| return .{ .id = item.Id, .kind = "Backdrop", .tag = tag };
            if (item.ParentThumbItemId) |id| if (item.ParentThumbImageTag) |tag| return .{ .id = id, .kind = "Thumb", .tag = tag };
            if (item.ParentBackdropItemId) |id| if (firstTag(item.ParentBackdropImageTags)) |tag| return .{ .id = id, .kind = "Backdrop", .tag = tag };
        }
        return primary;
    }

    fn firstTag(tags: ?[]const []const u8) ?[]const u8 {
        const list = tags orelse return null;
        return if (list.len > 0) list[0] else null;
    }

    /// Path of the best cover that fills the given size. SDL only decodes PNG.
    pub fn cover(item: Item, arena: std.mem.Allocator, wide: bool, w: u32, h: u32) ?[]const u8 {
        const i = item.image(wide) orelse return null;
        return std.fmt.allocPrint(arena, "/Items/{s}/Images/{s}?fillWidth={d}&fillHeight={d}&format=Png&tag={s}", .{ i.id, i.kind, w, h, i.tag }) catch null;
    }

    /// Folders and videos that exist on disk.
    fn usable(item: Item) bool {
        for ([_][]const u8{ "music", "books", "livetv", "photos" }) |kind| {
            if (item.collection(kind)) return false;
        }
        if (item.folder()) return true;
        if (std.mem.eql(u8, item.LocationType orelse "", "Virtual")) return false;
        return std.mem.eql(u8, item.MediaType orelse "", "Video");
    }
};

pub const Listing = struct {
    arena: std.heap.ArenaAllocator,
    items: []Item,

    pub fn deinit(self: *Listing) void {
        self.arena.deinit();
    }
};

pub const Row = struct {
    title: []const u8,
    kind: enum { libraries, wide, posters },
    items: []Item,
    selected: usize = 0,
    scroll: Scroll = .{},
    next_up: bool = false,
    /// One of the rows of what was recently added.
    latest: bool = false,
};

/// The start page.
pub const Home = struct {
    arena: std.heap.ArenaAllocator,
    rows: []Row,
    /// Who is signed in.
    user: User = .{},

    pub fn deinit(self: *Home) void {
        self.arena.deinit();
    }
};

/// A subtitle file next to the video, so not part of its stream.
pub const Subtitle = struct { url: [:0]const u8, title: [:0]const u8, lang: [:0]const u8, forced: bool = false };

/// A part of a video that can be skipped, as found by a plugin on the server.
pub const Segment = struct {
    kind: Kind,
    /// In seconds.
    start: f64,
    end: f64,

    pub const Kind = enum {
        recap,
        intro,
        outro,

        pub fn label(kind: Kind) []const u8 {
            return switch (kind) {
                .recap => "Skip recap",
                .intro => "Skip intro",
                .outro => "Skip credits",
            };
        }
    };
};

/// Jellyfin's trickplay images: thumbnails at a fixed interval, in tiles of
/// `columns` × `rows`. Made by the server when the library has them switched on.
pub const Trickplay = struct {
    /// The media source and the width of the thumbnails, for the URLs.
    source: []const u8,
    width: u32,
    height: u32,
    columns: u32,
    rows: u32,
    count: u32,
    /// Seconds between two thumbnails.
    interval: f64,

    /// The path of the tile with the thumbnail for `seconds`, and where that
    /// thumbnail is in the tile.
    pub fn find(self: Trickplay, buf: []u8, id: []const u8, seconds: f64) ?struct { path: []const u8, column: u32, row: u32 } {
        if (self.count == 0 or self.columns == 0 or self.rows == 0) return null;
        const n: u32 = @intFromFloat(std.math.clamp(@floor(seconds / self.interval), 0, @as(f64, @floatFromInt(self.count - 1))));
        const per_tile = self.columns * self.rows;
        const path = std.fmt.bufPrint(buf, "/Videos/{s}/Trickplay/{d}/{d}.jpg?mediaSourceId={s}", .{ id, self.width, n / per_tile, self.source }) catch return null;
        return .{ .path = path, .column = n % per_tile % self.columns, .row = n % per_tile / self.columns };
    }
};

pub const Chapter = struct {
    /// In seconds.
    start: f64,
    name: []const u8,
};

/// What is needed to start a video.
pub const Play = struct {
    arena: std.heap.ArenaAllocator,
    id: []const u8,
    /// Where to resume.
    ticks: i64,
    subtitles: []const Subtitle,
    segments: []const Segment = &.{},
    /// Only of an episode.
    series: ?[]const u8 = null,
    /// Neighbours of an episode.
    previous: ?Item = null,
    next: ?Item = null,
    /// mpv's `aid` to start with instead of choosing by language.
    audio: ?i64 = null,
    trickplay: ?Trickplay = null,
    /// In order.
    chapters: []const Chapter = &.{},
    /// The media source that is streamed, for the reports.
    source: []const u8 = "",
    /// The audio and subtitle streams Jellyfin knows, with mpv's track ids.
    streams: []const Stream = &.{},
    /// The subtitles to start with instead of choosing by language.
    subtitle: ?SubtitleChoice = null,
    /// Frames per second of the video, if Jellyfin knows them.
    fps: ?f64 = null,
    /// Started from another device, by this user (empty if unknown).
    started_by: ?[]const u8 = null,
    /// The show or the film, and below it season, episode and title, or the year.
    name: []const u8 = "",
    about: []const u8 = "",

    pub const Stream = struct { kind: StreamKind, index: i64, mpv: i64 };
    pub const SubtitleChoice = union(enum) { off, track: i64 };

    /// mpv's id of the stream with Jellyfin's `index`, if it is of `kind`.
    pub fn mpvTrack(self: *const Play, kind: StreamKind, index: i64) ?i64 {
        for (self.streams) |stream| {
            if (stream.kind == kind and stream.index == index) return stream.mpv;
        }
        return null;
    }

    /// Jellyfin's index of mpv's track `id`.
    pub fn streamIndex(self: *const Play, kind: StreamKind, id: i64) ?i64 {
        for (self.streams) |stream| {
            if (stream.kind == kind and stream.mpv == id) return stream.index;
        }
        return null;
    }

    pub fn deinit(self: *Play) void {
        self.arena.deinit();
    }
};

pub const StreamKind = enum { audio, sub };

/// What another device asked to play ("Play on" in the Jellyfin apps). Jellyfin's
/// stream indices; a subtitle index of -1 means none. Without `ticks` it resumes.
pub const RemotePlay = struct {
    id: []const u8,
    ticks: ?i64 = null,
    audio: ?i64 = null,
    subtitle: ?i64 = null,
    user: []const u8 = "",
};

/// An audio track of the file, as the server knows it before playback.
pub const AudioTrack = struct { label: []const u8, lang: []const u8, default: bool, forced: bool };

/// In the order of the file, which is mpv's: the first one is `aid` 1.
pub const AudioTracks = struct {
    arena: std.heap.ArenaAllocator,
    tracks: []const AudioTrack,
    /// Of a series or season: the episode that would start.
    episode: ?Item = null,

    pub fn deinit(self: *AudioTracks) void {
        self.arena.deinit();
    }
};

/// The parts of an item that only matter for playback.
const Details = struct {
    Id: []const u8,
    Name: ?[]const u8 = null,
    Type: []const u8 = "",
    SeriesId: ?[]const u8 = null,
    SeriesName: ?[]const u8 = null,
    ParentIndexNumber: ?i64 = null,
    IndexNumber: ?i64 = null,
    ProductionYear: ?i64 = null,
    UserData: ?struct { PlaybackPositionTicks: ?i64 = null } = null,
    /// Media source → width → `TrickplayInfo`.
    Trickplay: ?std.json.Value = null,
    Chapters: ?[]const struct { StartPositionTicks: i64 = 0, Name: ?[]const u8 = null } = null,
    MediaSources: ?[]const struct {
        Id: ?[]const u8 = null,
        MediaStreams: ?[]const struct {
            Type: []const u8 = "",
            Index: i64 = 0,
            Codec: ?[]const u8 = null,
            Title: ?[]const u8 = null,
            DisplayTitle: ?[]const u8 = null,
            Language: ?[]const u8 = null,
            Channels: ?i64 = null,
            IsDefault: ?bool = null,
            IsForced: ?bool = null,
            IsExternal: ?bool = null,
            IsTextSubtitleStream: ?bool = null,
            RealFrameRate: ?f64 = null,
            AverageFrameRate: ?f64 = null,
        } = null,
    } = null,
};

const Session = struct { token: []const u8, user_id: []const u8 };

/// A Jellyfin user, as far as Clayfin shows it.
pub const User = struct {
    Name: []const u8 = "",
    PrimaryImageTag: ?[]const u8 = null,

    /// Path of the user's picture, if there is one; the server gives it
    /// without a login.
    pub fn picture(user: User, arena: std.mem.Allocator, id: []const u8, size: u32) ?[]const u8 {
        const tag = user.PrimaryImageTag orelse return null;
        return std.fmt.allocPrint(arena, "/Users/{s}/Images/Primary?fillWidth={d}&fillHeight={d}&format=Png&tag={s}", .{ id, size, size, tag }) catch null;
    }
};

/// The Quick Connect code to show, and the secret to ask whether it was entered.
pub const QuickConnectCode = struct { Code: []const u8, Secret: []const u8 };

pub const Client = struct {
    /// Lives as long as the process; holds the session. Threadsafe.
    arena: std.mem.Allocator,
    gpa: std.mem.Allocator,
    http: std.http.Client,
    config: Config,
    host: []const u8,
    mutex: std.Io.Mutex = .init, // for the session
    session: ?Session = null,
    /// Set unless a playback report is still on its way.
    reported: std.Io.Event = .is_set,

    pub fn init(io: std.Io, gpa: std.mem.Allocator, arena: std.mem.Allocator, config: Config) !Client {
        var buf: [std.posix.HOST_NAME_MAX]u8 = undefined;
        const host = std.posix.gethostname(&buf) catch "linux";
        return .{
            .arena = arena,
            .gpa = gpa,
            .http = .{ .allocator = gpa, .io = io },
            .config = config,
            .host = try arena.dupe(u8, host),
        };
    }

    pub fn deinit(self: *Client) void {
        self.http.deinit();
    }

    /// Children of `parent`.
    pub fn list(self: *Client, parent: Item) !Listing {
        return self.withSession(Listing, fetchList, parent);
    }

    /// Films and series whose name contains `term`, then episodes.
    pub fn search(self: *Client, term: []const u8) !Listing {
        try self.reported.wait(self.http.io);
        return self.withSession(Listing, fetchSearch, term);
    }

    pub fn home(self: *Client) !Home {
        // Otherwise the server would still return the old progress.
        try self.reported.wait(self.http.io);
        return self.withSession(Home, fetchHome, {});
    }

    /// Asks for the current position, the listed one may be outdated.
    pub fn play(self: *Client, item: Item) !Play {
        try self.reported.wait(self.http.io);
        return self.withSession(Play, fetchPlay, item);
    }

    /// Starts a series or season: the first episode that was not watched yet,
    /// or the very first one if all were.
    pub fn playFirst(self: *Client, item: Item) !Play {
        try self.reported.wait(self.http.io);
        return self.withSession(Play, fetchFirst, item);
    }

    /// What another device asked for. A series or season starts as `playFirst`.
    pub fn playRemote(self: *Client, wanted: RemotePlay) !Play {
        try self.reported.wait(self.http.io);
        return self.withSession(Play, fetchRemote, wanted);
    }

    fn fetchRemote(self: *Client, session: Session, wanted: RemotePlay) !Play {
        var scratch = std.heap.ArenaAllocator.init(self.gpa);
        defer scratch.deinit();
        const a = scratch.allocator();
        const item = try self.request(a, Item, session, try std.fmt.allocPrint(a, "/Items/{s}?userId={s}", .{ wanted.id, session.user_id }), null);
        const show = item.is("Series") or item.is("Season");
        if (!show and (item.folder() or !item.usable())) return error.NotPlayable;
        var result = try if (show) self.fetchFirst(session, item) else self.fetchPlay(session, item);
        errdefer result.deinit();
        if (!show) if (wanted.ticks) |ticks| {
            result.ticks = @max(ticks, 0);
        };
        // The indices are of the requested video, so not for a show.
        if (!show) if (wanted.audio) |index| {
            result.audio = result.mpvTrack(.audio, index);
        };
        if (!show) if (wanted.subtitle) |index| {
            result.subtitle = if (index < 0) .off else if (result.mpvTrack(.sub, index)) |id| .{ .track = id } else null;
        };
        const user = if (wanted.user.len == 0) User{} else self.request(a, User, session, try std.fmt.allocPrint(a, "/Users/{s}", .{wanted.user}), null) catch |err| switch (err) {
            error.Canceled => return err,
            else => User{},
        };
        result.started_by = try result.arena.allocator().dupe(u8, user.Name);
        return result;
    }

    /// The commands another device may send through the websocket. Names
    /// of Jellyfin's `GeneralCommandType`: an unknown one fails the request.
    const supported_commands = [_][]const u8{
        "MoveUp",     "MoveDown",            "MoveLeft",               "MoveRight",
        "Select",     "Back",                "ToggleContextMenu",      "VolumeUp",
        "VolumeDown", "Mute",                "Unmute",                 "ToggleMute",
        "SetVolume",  "SetAudioStreamIndex", "SetSubtitleStreamIndex", "DisplayMessage",
        "Play",       "PlayState",
    };

    /// Tells the server that other devices can control Clayfin.
    pub fn reportCapabilities(self: *Client) !void {
        return self.withSession(void, sendCapabilities, {});
    }

    fn sendCapabilities(self: *Client, session: Session, _: void) !void {
        var scratch = std.heap.ArenaAllocator.init(self.gpa);
        defer scratch.deinit();
        const a = scratch.allocator();
        const body = try std.json.Stringify.valueAlloc(a, .{
            .PlayableMediaTypes = [_][]const u8{"Video"},
            .SupportedCommands = supported_commands,
            .SupportsMediaControl = true,
            .SupportsPersistentIdentifier = true,
        }, .{});
        _ = try self.send(a, session, "/Sessions/Capabilities/Full", body);
    }

    /// Where the websocket of the session is, and the header to log in. Null
    /// before the login. Lives in `arena`.
    pub fn socket(self: *Client, arena: std.mem.Allocator) !?struct { url: []const u8, auth: []const u8 } {
        const session = try self.currentSession() orelse return null;
        return .{
            .url = try std.fmt.allocPrint(arena, "{s}/socket?api_key={s}&deviceId=clayfin-{s}", .{ self.config.server, session.token, self.host }),
            .auth = try self.authorization(arena, session),
        };
    }

    pub fn mediaInfo(self: *Client, item: Item) !media_info.Info {
        return self.withSession(media_info.Info, fetchMediaInfo, item);
    }

    /// The audio tracks in the file of the first source, the one that is streamed.
    /// Of a series or season those of the episode `playFirst` would start.
    pub fn audioTracks(self: *Client, item: Item) !AudioTracks {
        return self.withSession(AudioTracks, fetchAudioTracks, item);
    }

    fn fetchAudioTracks(self: *Client, session: Session, item: Item) !AudioTracks {
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        const show = item.is("Series") or item.is("Season");
        const episode = if (show) try self.firstOf(a, session, item) else item;
        const path = try std.fmt.allocPrint(a, "/Items/{s}?userId={s}", .{ episode.Id, session.user_id });
        const details = try self.request(a, Details, session, path, null);
        var found: std.ArrayList(AudioTrack) = .empty;
        const sources = details.MediaSources orelse &.{};
        if (sources.len > 0) for (sources[0].MediaStreams orelse &.{}) |stream| {
            // mpv only gets the file, not the audio files next to it.
            if (!std.mem.eql(u8, stream.Type, "Audio") or stream.IsExternal == true) continue;
            var label: std.Io.Writer.Allocating = .init(a);
            const forced = stream.IsForced orelse false;
            try language.writeLabel(&label.writer, .{
                .title = stream.Title,
                .lang = stream.Language,
                .forced = forced,
                .codec = stream.Codec,
                .channels = stream.Channels,
            }, @intCast(found.items.len + 1));
            try found.append(a, .{
                .label = label.written(),
                .lang = stream.Language orelse "",
                .default = stream.IsDefault orelse false,
                .forced = forced,
            });
        };
        return .{ .arena = arena, .tracks = found.items, .episode = if (show) episode else null };
    }

    /// `reset` only forgets the position, the others do that as well.
    pub const Change = enum { played, unplayed, reset };

    pub fn change(self: *Client, id: []const u8, what: Change) !void {
        // A late report from the last video would overwrite it.
        try self.reported.wait(self.http.io);
        return self.withSession(void, sendChange, .{ id, what });
    }

    fn sendChange(self: *Client, session: Session, arg: struct { []const u8, Change }) !void {
        var scratch = std.heap.ArenaAllocator.init(self.gpa);
        defer scratch.deinit();
        const a = scratch.allocator();
        const id, const what = arg;
        const played = try std.fmt.allocPrint(a, "/UserPlayedItems/{s}?userId={s}", .{ id, session.user_id });
        const data = try std.fmt.allocPrint(a, "/UserItems/{s}/UserData?userId={s}", .{ id, session.user_id });
        _ = switch (what) {
            .played => try self.send(a, session, played, ""),
            .unplayed => try self.sendAs(.DELETE, a, session, played, null),
            .reset => try self.send(a, session, data, "{\"PlaybackPositionTicks\":0}"),
        };
    }

    /// Returns the bytes of a PNG, owned by the caller.
    /// Pictures of users also work before the login.
    pub fn image(self: *Client, path: []const u8) ![]u8 {
        var scratch = std.heap.ArenaAllocator.init(self.gpa);
        defer scratch.deinit();
        const session = try self.currentSession();
        if (session == null and !std.mem.startsWith(u8, path, "/Users/")) return error.Unauthorized;
        return self.gpa.dupe(u8, try self.send(scratch.allocator(), session, path, null));
    }

    /// POST without an interesting answer.
    pub fn post(self: *Client, path: []const u8, body: anytype) !void {
        var scratch = std.heap.ArenaAllocator.init(self.gpa);
        defer scratch.deinit();
        const a = scratch.allocator();
        const session = try self.currentSession() orelse return error.Unauthorized;
        _ = try self.send(a, session, path, try std.json.Stringify.valueAlloc(a, body, .{}));
    }

    pub fn streamUrl(self: *const Client, buf: []u8, id: []const u8) ![:0]const u8 {
        return std.fmt.bufPrintZ(buf, "{s}/Videos/{s}/stream?static=true", .{ self.config.server, id });
    }

    /// Header for mpv. Must not contain commas, mpv splits the option there.
    pub fn streamHeader(self: *Client, buf: []u8) ![:0]const u8 {
        const session = try self.currentSession() orelse return error.Unauthorized;
        return std.fmt.bufPrintZ(buf, "Authorization: MediaBrowser Token=\"{s}\"", .{session.token});
    }

    fn currentSession(self: *Client) !?Session {
        try self.mutex.lock(self.http.io);
        defer self.mutex.unlock(self.http.io);
        return self.session;
    }

    /// Logs in when needed, also if the session has expired. Without a login
    /// in the config: error.ProfileNeeded, or error.QuickConnectNeeded if
    /// there is no profile yet.
    fn withSession(self: *Client, T: type, function: anytype, arg: anytype) !T {
        const session = try self.currentSession() orelse try self.login();
        return function(self, session, arg) catch |err| {
            if (err != error.Unauthorized) return err;
            return function(self, try self.relogin(session), arg);
        };
    }

    fn quick(self: *const Client) bool {
        return self.config.username.len == 0;
    }

    /// Without a login in the config, the users that signed in with Quick
    /// Connect are profiles to choose from.
    pub fn usesProfiles(self: *const Client) bool {
        return self.quick();
    }

    /// Without a profile: no session, until one is chosen.
    fn missingProfile() anyerror {
        return if (profiles.len() == 0) error.QuickConnectNeeded else error.ProfileNeeded;
    }

    /// Requests from now on go out as this user.
    pub fn useProfile(self: *Client, profile: profiles.Profile) !void {
        _ = try self.adopt(profile.token(), profile.id());
        profiles.setLast(profile.id());
    }

    /// The user the requests go out as, if one is chosen. Lives as long as the
    /// client.
    pub fn userId(self: *Client) ?[]const u8 {
        const session = self.currentSession() catch return null;
        return if (session) |s| s.user_id else null;
    }

    /// Name and picture of a profile, with its own token. error.Unauthorized
    /// if the server does not accept the token any more.
    pub fn profileUser(self: *Client, arena: std.mem.Allocator, profile: *const profiles.Profile) !User {
        const session: Session = .{ .token = profile.token(), .user_id = profile.id() };
        return self.request(arena, User, session, try std.fmt.allocPrint(arena, "/Users/{s}", .{profile.id()}), null);
    }

    fn login(self: *Client) !Session {
        if (self.quick()) return missingProfile();
        var scratch = std.heap.ArenaAllocator.init(self.gpa);
        defer scratch.deinit();
        const a = scratch.allocator();
        const body = try std.json.Stringify.valueAlloc(a, .{
            .Username = self.config.username,
            .Pw = self.config.password,
        }, .{});
        const reply = self.request(a, Authenticated, null, "/Users/AuthenticateByName", body) catch |err|
            return if (err == error.Unauthorized) error.LoginRejected else err;
        return self.adopt(reply.AccessToken, reply.User.Id);
    }

    /// After the server rejected `old`. A token from Quick Connect is gone
    /// for good, e.g. because the device was removed in Jellyfin: so is the
    /// profile.
    fn relogin(self: *Client, old: Session) !Session {
        if (!self.quick()) return self.login();
        {
            try self.mutex.lock(self.http.io);
            defer self.mutex.unlock(self.http.io);
            if (self.session) |current| {
                // Another profile was chosen meanwhile.
                if (!std.mem.eql(u8, current.token, old.token)) return current;
                self.session = null;
            }
        }
        if (profiles.remove(old.user_id, old.token)) std.log.warn("jellyfin: the server rejected the login of a profile, it is removed", .{});
        return missingProfile();
    }

    const Authenticated = struct { AccessToken: []const u8, User: struct { Id: []const u8, Name: []const u8 = "" } };

    fn adopt(self: *Client, token: []const u8, user_id: []const u8) !Session {
        try self.mutex.lock(self.http.io);
        defer self.mutex.unlock(self.http.io);
        // The arena only grows, but logins are rare.
        const session: Session = .{ .token = try self.arena.dupe(u8, token), .user_id = try self.arena.dupe(u8, user_id) };
        self.session = session;
        return session;
    }

    pub fn quickConnectEnabled(self: *Client) !bool {
        var scratch = std.heap.ArenaAllocator.init(self.gpa);
        defer scratch.deinit();
        return self.request(scratch.allocator(), bool, null, "/QuickConnect/Enabled", null);
    }

    /// A new code, which the server forgets after a few minutes.
    pub fn quickConnectInitiate(self: *Client, arena: std.mem.Allocator) !QuickConnectCode {
        return self.request(arena, QuickConnectCode, null, "/QuickConnect/Initiate", "");
    }

    /// Whether the code was entered. error.NotFound once it has expired.
    pub fn quickConnectEntered(self: *Client, secret: []const u8) !bool {
        var scratch = std.heap.ArenaAllocator.init(self.gpa);
        defer scratch.deinit();
        const a = scratch.allocator();
        const path = try std.fmt.allocPrint(a, "/QuickConnect/Connect?secret={s}", .{secret});
        const Reply = struct { Authenticated: bool };
        return (try self.request(a, Reply, null, path, null)).Authenticated;
    }

    /// Logs in with the entered code. The user becomes a profile, which is
    /// used from now on.
    pub fn quickConnectLogin(self: *Client, secret: []const u8) !void {
        var scratch = std.heap.ArenaAllocator.init(self.gpa);
        defer scratch.deinit();
        const a = scratch.allocator();
        const body = try std.json.Stringify.valueAlloc(a, .{ .Secret = secret }, .{});
        const reply = try self.request(a, Authenticated, null, "/Users/AuthenticateWithQuickConnect", body);
        _ = try self.adopt(reply.AccessToken, reply.User.Id);
        if (!profiles.add(reply.User.Id, reply.AccessToken, reply.User.Name)) std.log.warn("jellyfin: profile not saved, Quick Connect is needed again at the next start", .{});
    }

    const Items = struct { Items: []Item };

    fn usableItems(all: []Item) []Item {
        var n: usize = 0;
        for (all) |item| {
            if (!item.usable()) continue;
            all[n] = item;
            n += 1;
        }
        return all[0..n];
    }

    fn fetchPlay(self: *Client, session: Session, item: Item) !Play {
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        const path = try std.fmt.allocPrint(a, "/Items/{s}?userId={s}", .{ item.Id, session.user_id });
        const details = try self.request(a, Details, session, path, null);

        var subtitles: std.ArrayList(Subtitle) = .empty;
        var streams: std.ArrayList(Play.Stream) = .empty;
        // The first source is the one that gets streamed.
        if (details.MediaSources) |sources| if (sources.len > 0) {
            const source = sources[0];
            // mpv numbers the tracks of the file per kind in their order, then
            // the subtitles added from outside, in the order they are added.
            var audio_n: i64 = 0;
            var sub_n: i64 = 0;
            for (source.MediaStreams orelse &.{}) |stream| {
                if (stream.IsExternal == true) continue;
                const kind: StreamKind = if (std.mem.eql(u8, stream.Type, "Audio")) .audio else if (std.mem.eql(u8, stream.Type, "Subtitle")) .sub else continue;
                const n = if (kind == .audio) &audio_n else &sub_n;
                n.* += 1;
                try streams.append(a, .{ .kind = kind, .index = stream.Index, .mpv = n.* });
            }
            for (source.MediaStreams orelse &.{}) |stream| {
                if (!std.mem.eql(u8, stream.Type, "Subtitle")) continue;
                if (stream.IsExternal != true or stream.IsTextSubtitleStream != true) continue;
                sub_n += 1;
                try streams.append(a, .{ .kind = .sub, .index = stream.Index, .mpv = sub_n });
                // The server converts everything else to SRT.
                const codec = stream.Codec orelse "";
                const format = for ([_][]const u8{ "ass", "ssa", "vtt" }) |f| {
                    if (std.mem.eql(u8, codec, f)) break f;
                } else "srt";
                try subtitles.append(a, .{
                    .url = try std.fmt.allocPrintSentinel(a, "{s}/Videos/{s}/{s}/Subtitles/{d}/Stream.{s}", .{
                        self.config.server, details.Id, source.Id orelse details.Id, stream.Index, format,
                    }, 0),
                    .title = try a.dupeZ(u8, stream.DisplayTitle orelse "External"),
                    .lang = try a.dupeZ(u8, stream.Language orelse ""),
                    // mpv cannot be told, so tracks.zig marks it.
                    .forced = stream.IsForced orelse false,
                });
            }
        };
        const ticks = if (details.UserData) |data| data.PlaybackPositionTicks orelse 0 else 0;
        var result: Play = .{ .arena = undefined, .id = details.Id, .ticks = ticks, .subtitles = subtitles.items, .streams = streams.items };
        const sources = details.MediaSources orelse &.{};
        const source_id = if (sources.len > 0) sources[0].Id orelse details.Id else details.Id;
        result.source = source_id;
        if (sources.len > 0) for (sources[0].MediaStreams orelse &.{}) |stream| {
            if (!std.mem.eql(u8, stream.Type, "Video")) continue;
            result.fps = stream.RealFrameRate orelse stream.AverageFrameRate;
            break;
        };
        if (details.Trickplay) |all| result.trickplay = trickplayOf(all, source_id);
        var chapters: std.ArrayList(Chapter) = .empty;
        for (details.Chapters orelse &.{}) |chapter| try chapters.append(a, .{
            .start = @as(f64, @floatFromInt(chapter.StartPositionTicks)) / ticks_per_second,
            .name = chapter.Name orelse "",
        });
        std.mem.sort(Chapter, chapters.items, {}, earlier);
        result.chapters = chapters.items;
        result.segments = self.fetchSegments(a, session, details.Id) catch |err| switch (err) {
            error.Canceled, error.Unauthorized => return err,
            else => blk: {
                std.log.warn("segments: {t}", .{err}); // still playable
                break :blk &.{};
            },
        };
        result.name, result.about = try titles(a, details);
        if (std.mem.eql(u8, details.Type, "Episode")) if (details.SeriesId) |series| {
            result.series = series;
            self.findNeighbours(a, session, series, &result) catch |err| switch (err) {
                error.Canceled, error.Unauthorized => return err,
                else => std.log.warn("neighbouring episodes: {t}", .{err}), // still playable
            };
        };
        result.arena = arena;
        return result;
    }

    /// "Alpha Show" and "S1:E2  ·  Pilot", or "Film" and "2019".
    fn titles(a: std.mem.Allocator, details: Details) !struct { []const u8, []const u8 } {
        const name = details.Name orelse "";
        if (!std.mem.eql(u8, details.Type, "Episode")) {
            const year = if (details.ProductionYear) |y| try std.fmt.allocPrint(a, "{d}", .{y}) else "";
            // Named after the file, the name may have it already.
            if (year.len > 0 and std.mem.indexOf(u8, name, year) != null) return .{ name, "" };
            return .{ name, year };
        }
        const series = details.SeriesName orelse return .{ name, "" };
        const season = details.ParentIndexNumber orelse return .{ series, name };
        const episode = details.IndexNumber orelse return .{ series, name };
        const number = try std.fmt.allocPrint(a, "S{d}:E{d}", .{ season, episode });
        if (name.len == 0) return .{ series, number };
        return .{ series, try std.fmt.allocPrint(a, "{s}  ·  {s}", .{ number, name }) };
    }

    fn earlier(_: void, a: Chapter, b: Chapter) bool {
        return a.start < b.start;
    }

    /// Thumbnails of the source that is streamed, in the width that is
    /// closest to 320 pixels (Jellyfin's default), which is drawn about that size.
    fn trickplayOf(all: std.json.Value, source_id: []const u8) ?Trickplay {
        if (all != .object) return null;
        const widths = all.object.get(source_id) orelse return null;
        if (widths != .object) return null;
        var best: ?Trickplay = null;
        for (widths.object.values()) |info| {
            if (info != .object) continue;
            const get = struct {
                fn number(o: std.json.ObjectMap, key: []const u8) u32 {
                    const v = o.get(key) orelse return 0;
                    return if (v == .integer) std.math.cast(u32, v.integer) orelse 0 else 0;
                }
            }.number;
            const found: Trickplay = .{
                .source = source_id,
                .width = get(info.object, "Width"),
                .height = get(info.object, "Height"),
                .columns = get(info.object, "TileWidth"),
                .rows = get(info.object, "TileHeight"),
                .count = get(info.object, "ThumbnailCount"),
                .interval = @as(f64, @floatFromInt(get(info.object, "Interval"))) / 1000,
            };
            if (found.width == 0 or found.height == 0 or found.count == 0 or found.interval <= 0) continue;
            const distance = @abs(@as(i64, found.width) - 320);
            if (best == null or distance < @abs(@as(i64, best.?.width) - 320)) best = found;
        }
        return best;
    }

    fn fetchFirst(self: *Client, session: Session, item: Item) !Play {
        var scratch = std.heap.ArenaAllocator.init(self.gpa);
        defer scratch.deinit();
        return self.fetchPlay(session, try self.firstOf(scratch.allocator(), session, item));
    }

    /// The episode a series or season starts with. Lives in `a`.
    fn firstOf(self: *Client, a: std.mem.Allocator, session: Session, item: Item) !Item {
        const season = item.is("Season");
        const series = if (season) item.SeriesId orelse return error.NoEpisodes else item.Id;
        const path = try std.fmt.allocPrint(a, "/Shows/{s}/Episodes?userId={s}&isMissing=false&enableImages=false{s}{s}", .{
            series, session.user_id, if (season) "&seasonId=" else "", if (season) item.Id else "",
        });
        const episodes = usableItems((try self.request(a, Items, session, path, null)).Items);
        return firstEpisode(episodes) orelse error.NoEpisodes;
    }

    fn firstEpisode(episodes: []const Item) ?Item {
        // Season 0 holds the specials, which are no good start.
        var first: ?Item = null;
        for (episodes) |episode| {
            if (episode.ParentIndexNumber == 0) continue;
            if (!episode.played()) return episode;
            if (first == null) first = episode;
        }
        return first orelse if (episodes.len > 0) episodes[0] else null;
    }

    fn fetchMediaInfo(self: *Client, session: Session, item: Item) !media_info.Info {
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        const path = try std.fmt.allocPrint(a, "/Items/{s}?userId={s}", .{ item.Id, session.user_id });
        const Reply = struct { MediaSources: ?[]const media_info.Source = null };
        const reply = try self.request(a, Reply, session, path, null);
        return media_info.init(arena, item.Name orelse "?", reply.MediaSources orelse &.{});
    }

    /// Empty unless a plugin on the server finds them, such as Intro Skipper.
    fn fetchSegments(self: *Client, a: std.mem.Allocator, session: Session, id: []const u8) ![]const Segment {
        const Reply = struct { Items: []const struct { Type: []const u8, StartTicks: i64, EndTicks: i64 } };
        const path = try std.fmt.allocPrint(a, "/MediaSegments/{s}", .{id});
        const reply = try self.request(a, Reply, session, path, null);
        var segments: std.ArrayList(Segment) = .empty;
        for (reply.Items) |item| {
            const kind: Segment.Kind = if (std.mem.eql(u8, item.Type, "Recap"))
                .recap
            else if (std.mem.eql(u8, item.Type, "Intro"))
                .intro
            else if (std.mem.eql(u8, item.Type, "Outro"))
                .outro
            else
                continue; // Preview and Commercial
            const per_second: f64 = ticks_per_second;
            try segments.append(a, .{
                .kind = kind,
                .start = @as(f64, @floatFromInt(item.StartTicks)) / per_second,
                .end = @as(f64, @floatFromInt(item.EndTicks)) / per_second,
            });
        }
        return segments.items;
    }

    fn findNeighbours(self: *Client, a: std.mem.Allocator, session: Session, series: []const u8, target: *Play) !void {
        const path = try std.fmt.allocPrint(a, "/Shows/{s}/Episodes?userId={s}&adjacentTo={s}&isMissing=false", .{ series, session.user_id, target.id });
        const episodes = usableItems((try self.request(a, Items, session, path, null)).Items);
        for (episodes, 0..) |episode, i| {
            if (!std.mem.eql(u8, episode.Id, target.id)) continue;
            if (i > 0) target.previous = episodes[i - 1];
            if (i + 1 < episodes.len) target.next = episodes[i + 1];
        }
    }

    fn fetchHome(self: *Client, session: Session, _: void) !Home {
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        const user = session.user_id;

        const views = usableItems((try self.request(a, Items, session, try std.fmt.allocPrint(a, "/UserViews?userId={s}", .{user}), null)).Items);
        var rows: std.ArrayList(Row) = .empty;
        try rows.append(a, .{ .title = "My Media", .kind = .libraries, .items = views });

        const resumable = try self.request(a, Items, session, try std.fmt.allocPrint(a, "/UserItems/Resume?userId={s}&mediaTypes=Video&limit=20", .{user}), null);
        try rows.append(a, .{ .title = "Continue Watching", .kind = .wide, .items = usableItems(resumable.Items) });

        const next = try self.request(a, Items, session, try std.fmt.allocPrint(a, "/Shows/NextUp?userId={s}&limit=50&enableResumable=false", .{user}), null);
        try rows.append(a, .{ .title = "Next Up", .kind = .wide, .next_up = true, .items = usableItems(next.Items) });

        for (views) |view| {
            if (view.collection("boxsets") or view.collection("playlists")) continue;
            const path = try std.fmt.allocPrint(a, "/Items/Latest?userId={s}&parentId={s}&limit=20", .{ user, view.Id });
            const latest = try self.request(a, []Item, session, path, null);
            try rows.append(a, .{
                .title = try std.fmt.allocPrint(a, "Recently Added in {s}", .{view.Name orelse "?"}),
                .kind = if (view.collection("homevideos") or view.collection("musicvideos")) .wide else .posters,
                .items = usableItems(latest),
                .latest = true,
            });
        }

        var n: usize = 0;
        for (rows.items) |row| {
            if (row.items.len == 0) continue;
            rows.items[n] = row;
            n += 1;
        }
        const me = try self.request(a, User, session, try std.fmt.allocPrint(a, "/Users/{s}", .{user}), null);
        return .{ .arena = arena, .rows = rows.items[0..n], .user = me };
    }

    fn fetchList(self: *Client, session: Session, p: Item) !Listing {
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        errdefer arena.deinit();
        const a = arena.allocator();

        const user = session.user_id;
        const path = blk: {
            if (p.is("Series")) break :blk try std.fmt.allocPrint(a, "/Shows/{s}/Seasons?userId={s}&isMissing=false", .{ p.Id, user });
            if (p.is("Season")) if (p.SeriesId) |series|
                break :blk try std.fmt.allocPrint(a, "/Shows/{s}/Episodes?seasonId={s}&userId={s}&isMissing=false", .{ series, p.Id, user });
            const filter = if (p.collection("movies"))
                "&recursive=true&includeItemTypes=Movie&sortBy=SortName"
            else if (p.collection("tvshows"))
                "&recursive=true&includeItemTypes=Series&sortBy=SortName"
            else if (p.is("Playlist") or p.is("BoxSet"))
                "" // keep the server's order
            else
                "&sortBy=SortName";
            break :blk try std.fmt.allocPrint(a, "/Items?userId={s}&parentId={s}&enableImages=false{s}", .{ user, p.Id, filter });
        };
        const reply = try self.request(a, Items, session, path, null);
        return .{ .arena = arena, .items = usableItems(reply.Items) };
    }

    fn fetchSearch(self: *Client, session: Session, term: []const u8) !Listing {
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        var encoded: std.Io.Writer.Allocating = .init(a);
        try std.Uri.Component.percentEncode(&encoded.writer, term, unreserved);

        var found: std.ArrayList(Item) = .empty;
        // Separately, so that many episodes cannot displace the rest.
        for ([_][]const u8{ "Movie,Series,Video&limit=50", "Episode&limit=30" }) |types| {
            const path = try std.fmt.allocPrint(a, "/Items?userId={s}&recursive=true&isMissing=false&searchTerm={s}&includeItemTypes={s}", .{ session.user_id, encoded.written(), types });
            try found.appendSlice(a, usableItems((try self.request(a, Items, session, path, null)).Items));
        }
        return .{ .arena = arena, .items = found.items };
    }

    fn unreserved(byte: u8) bool {
        return std.ascii.isAlphanumeric(byte) or std.mem.indexOfScalar(u8, "-._~", byte) != null;
    }

    /// Like `send`, but parses the answer.
    fn request(self: *Client, arena: std.mem.Allocator, T: type, session: ?Session, path: []const u8, body: ?[]const u8) !T {
        const reply = try self.send(arena, session, path, body);
        return std.json.parseFromSliceLeaky(T, arena, reply, .{ .ignore_unknown_fields = true });
    }

    /// GET, or POST if there is a body. The result lives in `arena`.
    fn send(self: *Client, arena: std.mem.Allocator, session: ?Session, path: []const u8, body: ?[]const u8) ![]const u8 {
        return self.sendAs(if (body != null) .POST else .GET, arena, session, path, body);
    }

    fn authorization(self: *const Client, arena: std.mem.Allocator, session: ?Session) ![]const u8 {
        // The fixed DeviceId makes every start reuse the same session.
        const auth = try std.fmt.allocPrint(
            arena,
            "MediaBrowser Client=\"clayfin\", Device=\"{s}\", DeviceId=\"clayfin-{s}\", Version=\"{s}\"",
            .{ self.host, self.host, @import("build_options").version },
        );
        const s = session orelse return auth;
        return std.fmt.allocPrint(arena, "{s}, Token=\"{s}\"", .{ auth, s.token });
    }

    fn sendAs(self: *Client, method: std.http.Method, arena: std.mem.Allocator, session: ?Session, path: []const u8, body: ?[]const u8) ![]const u8 {
        const url = try std.fmt.allocPrint(arena, "{s}{s}", .{ self.config.server, path });
        const auth = try self.authorization(arena, session);

        var reply: std.Io.Writer.Allocating = .init(arena);
        const result = try self.http.fetch(.{
            .location = .{ .url = url },
            .method = method,
            .payload = body,
            .headers = .{
                // Not privileged_headers: Zig 0.16 accepts but never sends them.
                .authorization = .{ .override = auth },
                .content_type = if (body != null) .{ .override = "application/json" } else .default,
            },
            // Following one could hand the token to another host.
            .redirect_behavior = .unhandled,
            .response_writer = &reply.writer,
            // Pooled connections would be stale after watching a film.
            .keep_alive = false,
        });
        if (result.status == .unauthorized) return error.Unauthorized;
        if (result.status == .not_found) {
            // Without the query, which may hold a Quick Connect secret.
            std.log.err("jellyfin: HTTP 404 for {s}", .{path[0 .. std.mem.indexOfScalar(u8, path, '?') orelse path.len]});
            return error.NotFound;
        }
        if (result.status.class() == .redirect) return error.ServerRedirects;
        if (result.status.class() != .success) {
            std.log.err("jellyfin: HTTP {d} for {s}", .{ @intFromEnum(result.status), path });
            return error.HttpStatus;
        }
        return reply.written();
    }
};

test "first episode" {
    const special: Item = .{ .Id = "s", .ParentIndexNumber = 0 };
    const seen: Item = .{ .Id = "1", .ParentIndexNumber = 1, .UserData = .{ .Played = true } };
    const new: Item = .{ .Id = "2", .ParentIndexNumber = 1 };
    const expect = std.testing.expectEqualStrings;
    try expect("2", Client.firstEpisode(&.{ special, seen, new }).?.Id);
    try expect("1", Client.firstEpisode(&.{ special, seen }).?.Id);
    try expect("s", Client.firstEpisode(&.{special}).?.Id);
    try std.testing.expect(Client.firstEpisode(&.{}) == null);
}
