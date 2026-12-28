// SPDX-License-Identifier: GPL-3.0-or-later
const std = @import("std");
const c = @import("c");
const renderer = @import("renderer.zig");
const keymap = @import("keymap.zig");
const text = @import("text.zig");
const ui = @import("ui.zig");
const icons = @import("icons.zig");
const config = @import("config.zig");
const jellyfin = @import("jellyfin.zig");
const Browser = @import("browser.zig").Browser;
const Images = @import("images.zig").Images;
const Reporter = @import("reporter.zig").Reporter;
const tracks = @import("tracks.zig");
const stats = @import("stats.zig");
const stick = @import("stick.zig");
const volume = @import("volume.zig");
const state = @import("state.zig");
const hidden = @import("hidden.zig");
const profiles = @import("profiles.zig");
const mouse = @import("mouse.zig");
const scroll = @import("scroll.zig");
const apps = @import("apps.zig");
const keyproxy = @import("keyproxy.zig");
const volume_overlay = @import("overlay.zig");
const seek = @import("seek.zig");
const remote = @import("remote.zig");
const wol = @import("wol.zig");
const pause = @import("pause.zig");
const display = @import("display.zig");
const Action = keymap.Action;

/// `offers` are the buttons above the bar, which skip an intro or the credits.
const Row = enum { offers, bar, buttons };
/// In the credits and the last seconds, the button for the next episode is offered instead.
const Offer = enum { skip };
const Button = enum { previous_episode, previous, play, next, audio, subtitles, next_episode };
var row: Row = .bar;
var selected: Button = .play;
/// Leaves the credits or the last seconds for the next episode, so this one counts as watched.
var finished = false;
var paused = false;
var idle = true;
var position: f64 = 0;
var duration: f64 = 0;
var overlay = false;
var hide_at: u64 = 0; // when the overlay disappears, in SDL ticks
const overlay_ms = 4000;
/// Where the mouse holds the progress bar, from 0 to 1.
var drag: ?f64 = null;
var playing: ?jellyfin.Play = null;
/// Starts as soon as the current video has ended. Lives in `playing`.
var queued: ?jellyfin.Item = null;
var file_loaded = false;
/// A key with a `hold` binding is down. Letting go before `at` (in SDL ticks)
/// is a tap, otherwise `hold` happens at `at`.
var held: ?struct { pad: bool, code: u32, at: u64, tap: ?Action, hold: Action } = null;
/// The key that is down, if SDL does not know it. Then SDL does not recognize
/// its repetitions either.
var raw_down: u16 = 0;
var always_fullscreen = false; // DRM has no windows
var settings: config.Config = .{};

/// Choosing the tracks of a new video by language: what it waits for.
var choosing: enum { off, audio, wait_subtitles, subtitles } = .off;
/// External subtitles that are still being added. Their replies carry
/// `sub_add_tag + generation`, so those of an earlier video do not count.
var subs_pending: usize = 0;
var generation: u64 = 0;
const sub_add_tag: u64 = 1 << 32;
/// The audio track chosen at the start; mpv's track list may not show it yet.
var audio_id: ?i64 = null;
/// Playback waits while the start asks for a track.
var paused_for_choice = false;
/// The display switched its refresh rate for the chosen video, which starts
/// at this time (SDL ticks), once the TV shows a picture again. 0: none.
var start_after_switch: u64 = 0;
/// Back to the normal refresh rate at this time, unless another video starts
/// before. 0: none.
var restore_rate_at: u64 = 0;
/// Answers to that question, tried for the next episodes of the same show.
const Answer = struct {
    buf: [16]u8 = undefined,
    len: usize = 0,
};
var answered_series: [64]u8 = undefined;
var answered_series_len: usize = 0;
var answer_audio: Answer = .{};
var answer_sub: Answer = .{};
var wake_event: u32 = 0;
/// Another device asked for this video while one was playing: it starts when
/// that one has ended.
var remote_queued: ?remote.Command.Play = null;
/// Reports the position at once, e.g. after a seek.
var report_soon = false;
/// A line at the top of the screen, e.g. a message from another device.
var notice_buf: [256]u8 = undefined;
var notice_len: usize = 0;
/// When it disappears, in SDL ticks. 0: not visible.
var notice_until: u64 = 0;
/// A key that only brought the dimmed picture back: its repetitions and its
/// text do nothing either, until it is released.
var waking_key: ?u32 = null;

fn check(ok: bool) !void {
    if (!ok) {
        std.log.err("SDL: {s}", .{c.SDL_GetError()});
        return error.Sdl;
    }
}

fn getProcAddress(_: ?*anyopaque, name: [*c]const u8) callconv(.c) ?*anyopaque {
    return @ptrCast(@constCast(c.SDL_GL_GetProcAddress(name)));
}

// Called from other threads: only wake the main loop.
fn onMpvUpdate(_: ?*anyopaque) callconv(.c) void {
    wake();
}

fn wake() void {
    var ev = std.mem.zeroes(c.SDL_Event);
    ev.type = wake_event;
    _ = c.SDL_PushEvent(&ev);
}

fn onClayError(err: c.Clay_ErrorData) callconv(.c) void {
    std.log.err("clay: {s}", .{err.errorText.chars[0..@intCast(err.errorText.length)]});
}

/// Episodes also get buttons for their neighbours.
fn available(button: Button) bool {
    const video = playing orelse return false;
    return switch (button) {
        .previous_episode => video.previous != null,
        .next_episode => video.next != null,
        else => true,
    };
}

/// Moves the focus to the next available button, if there is one.
fn moveFocus(step: i32) void {
    var i: i32 = @intFromEnum(selected);
    while (true) {
        i += step;
        if (i < 0 or i >= std.enums.values(Button).len) return;
        const button: Button = @enumFromInt(i);
        if (available(button)) {
            selected = button;
            return;
        }
    }
}

/// Ends the video and continues with a neighbouring episode, if there is one.
fn skip(mpv: *c.mpv_handle, to: enum { previous, next }) void {
    const video = playing orelse return;
    queued = (if (to == .next) video.next else video.previous) orelse return;
    if (to == .next and nearEnd()) finished = true;
    seek.cancel();
    command(mpv, &.{"stop"});
}

/// Previous and next on the remote and the buttons: first between chapters,
/// with the start of the video as one (also without chapters), before it and
/// after the last one to the neighbouring episode.
fn jump(mpv: *c.mpv_handle, to: enum { previous, next }) void {
    const video = playing orelse return;
    if (seek.chapterOrEpisode(video.chapters, if (to == .next) 1 else -1, position, duration)) return;
    // Without a next episode, next goes to the end of the video.
    if (to == .next and video.next == null) {
        if (duration > 0) seek.to(duration, duration);
        return;
    }
    skip(mpv, if (to == .next) .next else .previous);
}

/// The segment that can be skipped right now. Of overlapping ones, the one
/// that skips furthest, like a recap that contains the intro.
fn skippable() ?jellyfin.Segment {
    if (idle) return null;
    const video = playing orelse return null;
    var found: ?jellyfin.Segment = null;
    for (video.segments) |segment| {
        // Not in its last second, which would hardly be worth it.
        if (position < segment.start or position >= segment.end - 1) continue;
        // Credits until the end: the next episode does more than ending this one.
        if (segment.kind == .outro and video.next != null and duration > 0 and segment.end >= duration - 2) continue;
        if (found == null or segment.end > found.?.end) found = segment;
    }
    return found;
}

/// From the start of the credits on, and in the last `next_episode_before`
/// seconds also without them: the next episode is offered.
fn nearEnd() bool {
    if (idle) return false;
    const video = playing orelse return false;
    if (video.next == null) return false;
    const before: f64 = @floatFromInt(settings.next_episode_before);
    if (before > 0 and duration > before and position >= duration - before) return true;
    for (video.segments) |segment| {
        if (segment.kind == .outro and position >= segment.start) return true;
    }
    return false;
}

fn anyOffer() bool {
    return skippable() != null;
}

/// After the position changed.
fn checkOffers() void {
    if (row == .offers and !anyOffer()) row = .bar;
}

fn pressOffer(mpv: *c.mpv_handle, o: Offer) void {
    switch (o) {
        .skip => skipSegment(mpv),
    }
}

fn skipSegment(mpv: *c.mpv_handle) void {
    const segment = skippable() orelse return;
    // At the end of the video that ends it, as if it had run out.
    seek.cancel();
    seekTo(mpv, segment.end);
    row = .bar;
}

fn seekTo(mpv: *c.mpv_handle, seconds: f64) void {
    // Shown at once, before mpv gets there.
    position = seconds;
    report_soon = true;
    var buf: [32]u8 = undefined;
    command(mpv, &.{ "seek", std.fmt.bufPrintZ(&buf, "{d:.3}", .{seconds}) catch return, "absolute" });
}

/// Up and down jump between chapters while a seek gathers.
fn seekChapter(step: i32) bool {
    if (seek.target == null) return false;
    const video = playing orelse return false;
    return seek.chapter(video.chapters, step, position, duration);
}

/// Holding the key down only makes sense for these.
fn repeats(action: Action) bool {
    return switch (action) {
        .up, .down, .left, .right, .volume_up, .volume_down => true,
        else => false,
    };
}

/// Identifies a key, also one that only has a code of the system.
fn keyCode(key: c.SDL_KeyboardEvent) u32 {
    return if (key.key != c.SDLK_UNKNOWN) key.key else 1 << 31 | @as(u32, key.raw);
}

fn isRepeat(key: c.SDL_KeyboardEvent) bool {
    if (key.key != c.SDLK_UNKNOWN) return key.repeat;
    defer raw_down = key.raw;
    return raw_down == key.raw;
}

/// Keys for the search field: those with a character, which arrives as text,
/// and backspace. All others keep their action.
fn writes(browser: *Browser, key: c.SDL_KeyboardEvent) bool {
    if (key.key == c.SDLK_BACKSPACE) return browser.erase() or key.repeat;
    return key.key >= c.SDLK_SPACE and key.key != c.SDLK_DELETE and
        key.key & (c.SDLK_SCANCODE_MASK | c.SDLK_EXTENDED_MASK) == 0;
}

/// Whether holding a key for this action is worth waiting for now. If not, a
/// key bound to it acts at once.
fn canHold(browser: *const Browser, action: Action) bool {
    return switch (action) {
        .menu => idle and browser.hasMenu(),
        else => true,
    };
}

/// A key with a `hold` binding waits until it is clear whether it is held.
fn pressed(browser: *const Browser, pad: bool, code: u32, found: keymap.Found) ?Action {
    held = null;
    const hold = found.hold orelse return found.tap;
    if (!canHold(browser, hold)) return found.tap;
    held = .{ .pad = pad, .code = code, .at = c.SDL_GetTicks() + keymap.hold_ms, .tap = found.tap, .hold = hold };
    return null;
}

fn released(pad: bool, code: u32) ?Action {
    const hold = held orelse return null;
    if (hold.pad != pad or hold.code != code) return null;
    held = null;
    return hold.tap;
}

/// Carries out an action. Returns true if the screen has to be redrawn.
fn perform(mpv: *c.mpv_handle, window: *c.SDL_Window, browser: *Browser, a: Action, running: *bool) !bool {
    if (volume.handle(browser.io, mpv, a)) {
        // While a video runs, its next frame shows the change.
        // An extra redraw would take time from that frame.
        return idle or paused;
    } else if (a == .quit) {
        running.* = false;
    } else if (a == .quit_menu) {
        browser.quitMenu(!idle);
        mouse.stale = true;
    } else if (!idle and browser.overVideo()) {
        browser.handle(a);
    } else if (a == .stats) {
        stats.visible = !stats.visible;
        stats.reset();
    } else if (a == .fullscreen) {
        toggleFullscreen(window);
    } else if (idle) {
        browser.handle(a);
        mouse.stale = true;
    } else {
        const appeared = showOverlay();
        // Up and down bring up the controls with the buttons focused.
        if (appeared and (a == .up or a == .down)) {
            row = .buttons;
            return true;
        }
        const in_menu = switch (a) {
            .play_pause, .previous, .next => false, // always work
            else => tracks.isOpen(),
        };
        if (in_menu) {
            answerMenu(mpv, tracks.handle(a));
        } else switch (a) {
            .up => if (!seekChapter(1)) {
                row = if (row == .buttons or !anyOffer()) .bar else .offers;
            },
            .down => if (!seekChapter(-1)) {
                row = if (row == .offers) .bar else .buttons;
            },
            .left => if (row == .buttons) moveFocus(-1) else seek.by(-10, position, duration),
            .right => if (row == .buttons) moveFocus(1) else seek.by(10, position, duration),
            .play_pause => {
                // Pausing without the controls focuses its button, so select
                // continues the video. With the controls the focus stays.
                if (appeared and !paused) {
                    row = .buttons;
                    selected = .play;
                }
                command(mpv, &.{ "cycle", "pause" });
            },
            .select => switch (row) {
                .offers => pressOffer(mpv, .skip),
                .bar => command(mpv, &.{ "cycle", "pause" }),
                .buttons => press(mpv, selected),
            },
            .back => stopVideo(mpv),
            .previous => jump(mpv, .previous),
            .next => jump(mpv, .next),
            .menu, .search => {},
            .fullscreen, .stats, .quit, .quit_menu, .volume_up, .volume_down, .mute => unreachable,
        }
    }
    return true;
}

/// Whether the controls disappear at `hide_at`. While paused they stay.
fn controlsHide() bool {
    return overlay and !idle and !paused and drag == null and !tracks.isAsking();
}

/// Keeps the controls on the screen. Returns true if they were hidden.
fn showOverlay() bool {
    hide_at = c.SDL_GetTicks() + overlay_ms;
    if (overlay) return false;
    overlay = true;
    selected = .play;
    if (nearEnd()) {
        // The next episode is what most want; select starts it right away.
        row = .buttons;
        selected = .next_episode;
    } else {
        // Select skips right away, as long as there is something to skip.
        row = if (anyOffer()) .offers else .bar;
    }
    return true;
}

fn stopVideo(mpv: *c.mpv_handle) void {
    seek.cancel();
    command(mpv, &.{"stop"});
}

fn press(mpv: *c.mpv_handle, button: Button) void {
    switch (button) {
        .play => command(mpv, &.{ "cycle", "pause" }),
        .audio => toggleMenu(mpv, .audio),
        .subtitles => toggleMenu(mpv, .sub),
        .previous => jump(mpv, .previous),
        .next => jump(mpv, .next),
        .previous_episode => skip(mpv, .previous),
        .next_episode => skip(mpv, .next),
    }
}

fn toggleMenu(mpv: *c.mpv_handle, kind: tracks.Kind) void {
    if (tracks.openKind() == kind) tracks.close() else tracks.open(kind);
    answerMenu(mpv, .none);
}

/// `null` turns subtitles off.
fn setTrack(mpv: *c.mpv_handle, kind: tracks.Kind, id: ?i64) void {
    var buf: [24]u8 = undefined;
    const value = if (id) |i| std.fmt.bufPrintZ(&buf, "{d}", .{i}) catch unreachable else "no";
    command(mpv, &.{ "set", if (kind == .audio) "aid" else "sid", value });
}

/// After every action on the track menu, also when it closed without a choice.
fn answerMenu(mpv: *c.mpv_handle, choice: tracks.Choice) void {
    switch (choice) {
        .none => {},
        .off => setTrack(mpv, .sub, null),
        .track => |t| setTrack(mpv, t.kind, t.id),
    }
    if (tracks.isAsking()) return;
    switch (choosing) {
        .audio => {
            if (choice == .track) {
                audio_id = choice.track.id;
                remember(&answer_audio, tracks.languageOf(.audio, choice.track.id));
            }
            choosing = .wait_subtitles;
            chooseSubtitles(mpv);
        },
        .subtitles => {
            switch (choice) {
                .none => {},
                .off => {
                    remember(&answer_sub, "none");
                    showForced(mpv);
                },
                .track => |t| remember(&answer_sub, tracks.languageOf(.sub, t.id)),
            }
            finishChoice(mpv);
        },
        .off, .wait_subtitles => {},
    }
}

fn sameSeries() bool {
    const series = (playing orelse return false).series orelse return false;
    return std.mem.eql(u8, series, answered_series[0..answered_series_len]);
}

/// Keeps an answer for the rest of the show.
fn remember(answer: *Answer, lang: []const u8) void {
    const series = (playing orelse return).series orelse return;
    if (lang.len == 0 or lang.len > answer.buf.len or series.len > answered_series.len) return;
    if (!sameSeries()) {
        answer_audio = .{};
        answer_sub = .{};
        @memcpy(answered_series[0..series.len], series);
        answered_series_len = series.len;
    }
    @memcpy(answer.buf[0..lang.len], lang);
    answer.len = lang.len;
}

/// The preferred languages, then an earlier answer for this show.
fn wantedWith(buf: *[config.max_languages + 1][]const u8, list: []const []const u8, answer: *const Answer) []const []const u8 {
    const n = @min(list.len, config.max_languages);
    @memcpy(buf[0..n], list[0..n]);
    if (n == 0 or answer.len == 0 or !sameSeries()) return buf[0..n];
    buf[n] = answer.buf[0..answer.len];
    return buf[0 .. n + 1];
}

fn refreshTracks(mpv: *c.mpv_handle) void {
    var node: c.mpv_node = undefined;
    if (c.mpv_get_property(mpv, "track-list", c.MPV_FORMAT_NODE, &node) < 0) return;
    defer c.mpv_free_node_contents(&node);
    tracks.update(&node);
}

/// When the file is loaded: the audio track by language.
fn chooseAudio(mpv: *c.mpv_handle) void {
    refreshTracks(mpv);
    audio_id = null;
    choosing = .audio;
    // Chosen in the menu before the start.
    if (playing.?.audio) |id| if (tracks.has(.audio, id)) {
        audio_id = id;
        setTrack(mpv, .audio, id);
        choosing = .wait_subtitles;
        return chooseSubtitles(mpv);
    } else std.log.warn("mpv: no audio track {d}, choosing by language", .{id});
    var buf: [config.max_languages + 1][]const u8 = undefined;
    const wanted = wantedWith(&buf, settings.audio, &answer_audio);
    switch (tracks.pick(.audio, wanted)) {
        .index => |i| {
            audio_id = tracks.idAt(.audio, i);
            setTrack(mpv, .audio, audio_id);
        },
        .off, .nothing => if (wanted.len > 0 and tracks.count(.audio) > 1) return ask(mpv, .audio),
    }
    choosing = .wait_subtitles;
    chooseSubtitles(mpv);
}

/// Once the audio track and all subtitles are there: the subtitles by language.
fn chooseSubtitles(mpv: *c.mpv_handle) void {
    if (choosing != .wait_subtitles or subs_pending > 0) return;
    refreshTracks(mpv);
    // Chosen on the device that started it.
    if (playing.?.subtitle) |choice| switch (choice) {
        .off => return finishChoice(mpv),
        .track => |id| if (tracks.has(.sub, id)) {
            setTrack(mpv, .sub, id);
            return finishChoice(mpv);
        } else std.log.warn("mpv: no subtitle track {d}, choosing by language", .{id}),
    };
    var buf: [config.max_languages + 1][]const u8 = undefined;
    const wanted = wantedWith(&buf, settings.subtitlesFor(chosenAudioLanguage()), &answer_sub);
    switch (tracks.pick(.sub, wanted)) {
        .index => |i| setTrack(mpv, .sub, tracks.idAt(.sub, i)),
        .off => showForced(mpv), // every video starts without
        .nothing => if (wanted.len > 0 and tracks.count(.sub) > 0) return ask(mpv, .sub) else showForced(mpv),
    }
    finishChoice(mpv);
}

fn chosenAudioLanguage() []const u8 {
    return if (audio_id) |id| tracks.languageOf(.audio, id) else tracks.audioLanguage();
}

/// No full subtitles were chosen: those that only translate foreign parts, in
/// the language of the audio.
fn showForced(mpv: *c.mpv_handle) void {
    if (!settings.forced_subtitles) return;
    const id = tracks.forcedFor(chosenAudioLanguage()) orelse return;
    setTrack(mpv, .sub, id);
}

/// No preferred language fits: the menu asks, and the video waits.
fn ask(mpv: *c.mpv_handle, kind: tracks.Kind) void {
    choosing = if (kind == .audio) .audio else .subtitles;
    _ = showOverlay();
    tracks.ask(kind);
    if (!paused_for_choice) {
        paused_for_choice = true;
        command(mpv, &.{ "set", "pause", "yes" });
    }
}

fn finishChoice(mpv: *c.mpv_handle) void {
    choosing = .off;
    if (paused_for_choice) {
        paused_for_choice = false;
        command(mpv, &.{ "set", "pause", "no" });
    }
}

fn showNotice(message: []const u8, ms: u32) void {
    const t = remote.Text(256).init(message);
    notice_buf = t.buf;
    notice_len = t.len;
    notice_until = c.SDL_GetTicks() + ms;
}

/// Centred at the top, above everything else.
fn layoutNotice(s: f32) void {
    if (notice_until == 0) return;
    var panel = ui.box(0, 48 * s, ui.panel, 24 * s);
    panel.layout.sizing.width = std.mem.zeroes(c.Clay_SizingAxis); // fits the text
    const p: u16 = @intFromFloat(24 * s);
    panel.layout.padding = .{ .left = p, .right = p, .top = 0, .bottom = 0 };
    panel.layout.childAlignment.y = c.CLAY_ALIGN_Y_CENTER;
    panel.floating.attachTo = c.CLAY_ATTACH_TO_ROOT;
    panel.floating.attachPoints = .{ .element = c.CLAY_ATTACH_POINT_CENTER_TOP, .parent = c.CLAY_ATTACH_POINT_CENTER_TOP };
    panel.floating.offset = .{ .x = 0, .y = 24 * s };
    panel.floating.zIndex = 10;
    ui.open(panel);
    ui.text(notice_buf[0..notice_len], 20 * s, ui.white);
    ui.close();
}

fn actionOf(key: remote.Key) Action {
    return switch (key) {
        .up => .up,
        .down => .down,
        .left => .left,
        .right => .right,
        .select => .select,
        .back => .back,
        .menu => .menu,
        .volume_up => .volume_up,
        .volume_down => .volume_down,
    };
}

/// Carries out a command of another device. Returns true if the screen has
/// to be redrawn.
fn obey(mpv: *c.mpv_handle, window: *c.SDL_Window, browser: *Browser, order: remote.Command, running: *bool) !bool {
    switch (order) {
        .play => |wanted| if (idle) browser.playRemote(wanted) else {
            remote_queued = wanted;
            queued = null;
            seek.cancel();
            command(mpv, &.{"stop"});
        },
        .key => |key| return perform(mpv, window, browser, actionOf(key), running),
        .volume => |v| volume.set(browser.io, mpv, v, null, false),
        .mute => |m| volume.set(browser.io, mpv, null, m, m == null),
        .message => |m| showNotice(m.slice(), m.ms),
        else => {
            if (idle) return false;
            const video = playing orelse return false;
            switch (order) {
                .pause => command(mpv, &.{ "set", "pause", "yes" }),
                .unpause => command(mpv, &.{ "set", "pause", "no" }),
                .play_pause => command(mpv, &.{ "cycle", "pause" }),
                .stop => {
                    seek.cancel();
                    command(mpv, &.{"stop"});
                },
                .seek => |ticks| {
                    seek.cancel();
                    seekTo(mpv, @as(f64, @floatFromInt(@max(ticks, 0))) / jellyfin.ticks_per_second);
                },
                // The phone's "next" means the episode, the TV's first the chapter.
                .next => skip(mpv, .next),
                .previous => skip(mpv, .previous),
                .rewind => seek.by(-10, position, duration),
                .fast_forward => seek.by(10, position, duration),
                .audio => |index| if (video.mpvTrack(.audio, index)) |id| {
                    setTrack(mpv, .audio, id);
                    audio_id = id;
                },
                .subtitle => |index| if (index < 0) setTrack(mpv, .sub, null) else if (video.mpvTrack(.sub, index)) |id| setTrack(mpv, .sub, id),
                .play, .key, .volume, .mute, .message => unreachable,
            }
            // Shows on the screen what happened.
            _ = showOverlay();
        },
    }
    return true;
}

/// For the reports: Jellyfin's indices of the tracks that play, and the volume.
fn reportDetails() @import("reporter.zig").Details {
    const video = playing orelse return .{};
    const aid = tracks.selected(.audio);
    const sid = tracks.selected(.sub);
    return .{
        .audio = if (aid) |id| video.streamIndex(.audio, id) orelse -1 else -1,
        .subtitle = if (sid) |id| video.streamIndex(.sub, id) orelse -1 else -1,
        .volume = @intFromFloat(std.math.clamp(@round(volume.level), 0, 100)),
        .muted = volume.muted,
    };
}

fn toggleFullscreen(window: *c.SDL_Window) void {
    if (always_fullscreen) return;
    _ = c.SDL_SetWindowFullscreen(window, c.SDL_GetWindowFlags(window) & c.SDL_WINDOW_FULLSCREEN == 0);
}

/// The left mouse button while a video runs.
fn clickVideo(mpv: *c.mpv_handle, window: *c.SDL_Window, clicks: u8) !void {
    _ = showOverlay();
    if (mouse.pointed()) |target| switch (target) {
        .button => |i| {
            row = .buttons;
            selected = @enumFromInt(i);
            press(mpv, selected);
        },
        .bar => {
            row = .bar;
            drag = mouse.fraction(.bar);
        },
        .track => |i| answerMenu(mpv, tracks.choose(i)),
        .offer => |i| pressOffer(mpv, @enumFromInt(i)),
        .back => stopVideo(mpv),
        else => {},
    } else if (tracks.isOpen()) {
        tracks.close();
        answerMenu(mpv, .none);
    } else {
        // The second click of two undoes the first one.
        command(mpv, &.{ "cycle", "pause" });
        if (clicks == 2) toggleFullscreen(window);
    }
}

fn drawButton(button: Button, s: f32) void {
    // Without the controls only the next episode shows, and select presses it.
    const focused = if (overlay) row == .buttons and selected == button else button == .next_episode;
    const target: mouse.Target = .{ .button = @intFromEnum(button) };
    const color = if (focused) ui.accent else if (mouse.over(target)) ui.hover else ui.dim;
    if (button == .previous_episode or button == .next_episode) {
        // Words, as the icons of `previous` and `next` mean chapters first.
        var pill = ui.box(0, small_button * s, color, small_button / 2 * s);
        pill.layout.sizing.width = std.mem.zeroes(c.Clay_SizingAxis); // fits the text
        const p: u16 = @intFromFloat(16 * s);
        pill.layout.padding = .{ .left = p, .right = p, .top = 0, .bottom = 0 };
        pill.layout.childAlignment.y = c.CLAY_ALIGN_Y_CENTER;
        pill.layout.childGap = @intFromFloat(8 * s);
        // At the edges of the line, the others stay centred.
        const edge: c.Clay_FloatingAttachPointType = if (button == .next_episode) c.CLAY_ATTACH_POINT_RIGHT_CENTER else c.CLAY_ATTACH_POINT_LEFT_CENTER;
        pill.floating.attachTo = c.CLAY_ATTACH_TO_PARENT;
        pill.floating.attachPoints = .{ .element = edge, .parent = edge };
        mouse.spot(&pill, target);
        ui.open(pill);
        const next = button == .next_episode;
        if (next) ui.text("Next episode", 15 * s, ui.white);
        ui.icon(if (next) .next_episode else .previous_episode, 16 * s, ui.white);
        if (!next) ui.text("Previous episode", 15 * s, ui.white);
        ui.close();
        return;
    }
    // Play is the largest, the others are a little smaller.
    const size: f32 = if (button == .play) big_button else small_button;
    var d = ui.box(size * s, size * s, color, size / 2 * s);
    mouse.spot(&d, target);
    d.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
    ui.open(d);
    defer ui.close();
    const icon: icons.Icon = switch (button) {
        .previous => .previous,
        .play => if (paused) .play else .pause,
        .next => .next,
        .audio => .audio,
        .subtitles => .subtitles,
        .previous_episode, .next_episode => unreachable,
    };
    const faint = button == .subtitles and !tracks.active() and !focused;
    ui.icon(icon, size / 2 * s, if (faint) ui.grey else ui.white);
}

/// Sizes of the buttons below the bar, in units of a 720 line screen.
const big_button = 52;
const small_button = 35;

/// Right-aligned in a line of width `w`.
fn drawOffers(w: f32, s: f32) void {
    var line = ui.box(w, 52 * s, ui.none, 0);
    line.layout.childAlignment.x = c.CLAY_ALIGN_X_RIGHT;
    line.layout.childGap = @intFromFloat(16 * s);
    ui.open(line);
    defer ui.close();
    for (std.enums.values(Offer)) |o| {
        const label = switch (o) {
            .skip => (skippable() orelse continue).kind.label(),
        };
        // Without the controls select presses it, so it is focused then as well,
        // unless select starts the next episode.
        const focused = if (overlay) row == .offers else !nearEnd();
        const target: mouse.Target = .{ .offer = @intFromEnum(o) };
        var d = ui.box(0, 52 * s, if (focused) ui.accent else if (mouse.over(target)) ui.hover else ui.dim, 26 * s);
        d.layout.sizing.width = std.mem.zeroes(c.Clay_SizingAxis); // fits the text
        const p: u16 = @intFromFloat(28 * s);
        d.layout.padding = .{ .left = p, .right = p, .top = 0, .bottom = 0 };
        d.layout.childAlignment.y = c.CLAY_ALIGN_Y_CENTER;
        mouse.spot(&d, target);
        ui.open(d);
        ui.text(label, 20 * s, ui.white);
        ui.close();
    }
}

/// A line of width `w`: play in the middle, the chapters beside it, audio and
/// subtitles further right, the episodes at the edges. Without the controls
/// only the next episode, in the credits and the last seconds.
fn drawButtons(w: f32, s: f32) void {
    var line = ui.box(w, big_button * s, ui.none, 0);
    line.layout.childAlignment.y = c.CLAY_ALIGN_Y_CENTER;
    const gap = 12 * s;
    line.layout.childGap = @intFromFloat(gap);
    ui.open(line);
    defer ui.close();
    if (!overlay) {
        if (nearEnd() and available(.next_episode)) drawButton(.next_episode, s);
        return;
    }
    for ([_]Button{ .previous_episode, .next_episode }) |button| {
        if (available(button)) drawButton(button, s);
    }
    // Sides of the same width keep play in the middle.
    const side = @max((w - big_button * s) / 2 - gap, 1);
    var left = ui.box(side, big_button * s, ui.none, 0);
    left.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_RIGHT, .y = c.CLAY_ALIGN_Y_CENTER };
    ui.open(left);
    if (available(.previous)) drawButton(.previous, s);
    ui.close();
    drawButton(.play, s);
    var right = ui.box(side, big_button * s, ui.none, 0);
    right.layout.childAlignment.y = c.CLAY_ALIGN_Y_CENTER;
    right.layout.childGap = @intFromFloat(gap);
    ui.open(right);
    defer ui.close();
    if (available(.next)) drawButton(.next, s);
    ui.leaf(ui.box(28 * s, 1, ui.none, 0)); // apart from the chapters
    drawButton(.audio, s);
    drawButton(.subtitles, s);
}

/// Where the preview above the bar shows, in seconds: the place the mouse
/// holds or points at on the bar, or where the keys seek to.
fn previewAt() ?f64 {
    if (duration <= 0) return null;
    if (drag) |d| return d * duration;
    if (seek.target) |t| return t;
    if (mouse.active and mouse.over(.bar)) if (mouse.fraction(.bar)) |f| return f * duration;
    return null;
}

fn layout(browser: *Browser, thumbs: *Images, w: f32, h: f32) c.Clay_RenderCommandArray {
    c.Clay_SetLayoutDimensions(.{ .width = w, .height = h });
    c.Clay_BeginLayout();
    mouse.begin();
    scroll.begin();
    ui.begin();
    pause.beginFrame();
    if (idle) {
        browser.layout(w, h);
    } else if (browser.overVideo()) {
        browser.layoutOverVideo(w, h);
    } else if (overlay or anyOffer() or nearEnd()) {
        const s = h / 720; // same proportions on every screen
        const side: u16 = @intFromFloat(64 * s);
        const edge: u16 = @intFromFloat(48 * s);
        var root = ui.box(w, h, ui.none, 0);
        root.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        // The small buttons keep a distance from the bottom that is the side
        // one divided by the golden ratio; play reaches a bit further down.
        const bottom: u16 = @intFromFloat((64.0 / std.math.phi - @as(f32, big_button - small_button) / 2) * s);
        root.layout.padding = .{ .left = side, .right = side, .top = edge, .bottom = bottom };
        root.layout.childGap = @intFromFloat(24 * s);
        root.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_BOTTOM };
        ui.open(root);

        // Padding, gaps, bar and buttons take about 220 units, the offers 76.
        const track_w = @max(w - 128 * s, 1);
        const offers = anyOffer();
        const thick: f32 = if (row == .bar) 16 * s else 8 * s;
        // The line at the top takes about 110 units.
        if (overlay) tracks.layout(track_w, h - (if (offers) 296 * s else 220 * s) - (if (showInfo()) 110 * s else 0), s);
        if (offers) drawOffers(track_w, s);
        if (!overlay) {
            // Where the bar would be, so the buttons stay in place.
            ui.leaf(ui.box(1, thick, ui.none, 0));
            drawButtons(track_w, s);
            ui.close();
            return finishLayout(w, h);
        }
        var track = ui.box(track_w, thick, ui.dim, thick / 2);
        mouse.spotAround(&track, .bar, 10 * s);
        ui.open(track);
        const shown = if (drag) |d| d * duration else seek.target orelse position;
        const frac: f32 = if (duration > 0) @floatCast(std.math.clamp(shown / duration, 0, 1)) else 0;
        if (frac > 0) ui.leaf(ui.box(track_w * frac, thick, if (row == .bar) ui.accent else ui.white, thick / 2));
        if (playing) |*video| {
            seek.layoutMarks(video.chapters, duration, track_w, thick, s);
            if (previewAt()) |at| seek.layoutPreview(video, thumbs, at, duration, track_w, s);
        }
        ui.close();

        drawButtons(track_w, s);
        ui.close();
    }
    return finishLayout(w, h);
}

fn finishLayout(w: f32, h: f32) c.Clay_RenderCommandArray {
    if (showInfo()) {
        const video = playing.?;
        pause.layout(.{ .name = video.name, .about = video.about, .position = seek.target orelse position, .duration = duration, .back = mouse.enabled and mouse.active }, w, h / 720);
    }
    if (!idle) stats.layout(h / 720);
    volume.layout(w, h / 720);
    layoutNotice(h / 720);
    pause.layoutDim(w, h);
    return c.Clay_EndLayout();
}

/// What plays and when it ends, at the top: while paused, and with the controls.
/// Not while the start asks for a track.
fn showInfo() bool {
    if (idle or playing == null or tracks.isAsking()) return false;
    return paused or overlay;
}

/// Every key goes through here first. Returns true if it only brought the
/// dimmed picture back.
fn wakes(code: u32) bool {
    const was_dimmed = pause.activity();
    if (waking_key == code) return true;
    if (!was_dimmed) return false;
    waking_key = code;
    held = null;
    return true;
}

fn command(mpv: *c.mpv_handle, args: []const [*c]const u8) void {
    commandTagged(mpv, 0, args);
}

/// The reply event carries `tag`.
fn commandTagged(mpv: *c.mpv_handle, tag: u64, args: []const [*c]const u8) void {
    var cmd = [_][*c]const u8{null} ** 8; // null-terminated
    @memcpy(cmd[0..args.len], args);
    _ = c.mpv_command_async(mpv, tag, &cmd);
}

// Returns true if something visible changed.
fn pollMpv(mpv: *c.mpv_handle, browser: *Browser) bool {
    var changed = false;
    while (true) {
        const e: *c.mpv_event = c.mpv_wait_event(mpv, 0);
        switch (e.event_id) {
            c.MPV_EVENT_NONE => return changed,
            c.MPV_EVENT_END_FILE => {
                const end: *c.mpv_event_end_file = @ptrCast(@alignCast(e.data));
                if (end.reason == c.MPV_END_FILE_REASON_ERROR) browser.say("Playback failed.");
                idle = true;
                drag = null;
                seek.cancel();
                mouse.active = false;
                mouse.stale = true;
                tracks.reset();
                choosing = .off;
                subs_pending = 0;
                paused_for_choice = false;
            },
            c.MPV_EVENT_FILE_LOADED => file_loaded = true,
            c.MPV_EVENT_COMMAND_REPLY => {
                if (e.reply_userdata != sub_add_tag + generation or subs_pending == 0) continue;
                subs_pending -= 1;
                chooseSubtitles(mpv); // may ask
            },
            c.MPV_EVENT_SEEK, c.MPV_EVENT_PLAYBACK_RESTART => {
                stats.interrupt();
                continue;
            },
            c.MPV_EVENT_GET_PROPERTY_REPLY => {
                stats.reply(e);
                continue;
            },
            c.MPV_EVENT_PROPERTY_CHANGE => {
                const prop: *c.mpv_event_property = @ptrCast(@alignCast(e.data));
                const data = prop.data orelse continue;
                switch (e.reply_userdata) {
                    1 => {
                        position = @as(*f64, @ptrCast(@alignCast(data))).*;
                        // The next video frame redraws the bar anyway. Drawing
                        // everything twice per frame would cost too much time.
                        if (!paused) continue;
                    },
                    2 => duration = @as(*f64, @ptrCast(@alignCast(data))).*,
                    3 => {
                        paused = @as(*c_int, @ptrCast(@alignCast(data))).* != 0;
                        stats.interrupt();
                        // Paused, the controls stay; playing again, they hide
                        // after the usual time.
                        if (idle) {} else if (paused) {
                            _ = showOverlay();
                        } else if (overlay) hide_at = c.SDL_GetTicks() + overlay_ms;
                    },
                    4 => tracks.update(@ptrCast(@alignCast(data))),
                    5, 6 => {
                        if (e.reply_userdata == 5) {
                            volume.fromMpv(@as(*f64, @ptrCast(@alignCast(data))).*, null);
                        } else volume.fromMpv(null, @as(*c_int, @ptrCast(@alignCast(data))).* != 0);
                        if (!paused and !idle) continue; // as for 1
                    },
                    else => {},
                }
            },
            else => continue,
        }
        changed = true;
    }
}

/// The profile to start with, unless "Who is watching?" should ask. After an
/// app the one that was in use.
fn startProfile(after_app: bool) ?profiles.Profile {
    if (profiles.len() == 1) return profiles.get(0);
    if (after_app or settings.profile == .last) return profiles.get(profiles.last() orelse return null);
    return switch (settings.profile) {
        .ask, .last => null,
        .named => |name| profiles.get(profiles.named(name) orelse {
            std.log.warn("profiles: no profile '{s}' on this device, asking", .{name});
            return null;
        }),
    };
}

/// Returns `apps.exit_code` when an app should run.
pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    var drm = false;
    var config_path: []const u8 = "config.yml";
    var keys_path: []const u8 = "keys.yml";
    var apps_path: []const u8 = "apps.yml";
    var mpv_conf: [:0]const u8 = "mpv.conf";
    var mpv_conf_given = false;
    var only_volume = false;
    var args = init.minimal.args.iterate();
    _ = args.skip();
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--drm")) {
            drm = true;
            always_fullscreen = true;
        } else if (std.mem.eql(u8, arg, "--tv")) {
            mouse.enabled = false;
        } else if (std.mem.eql(u8, arg, "--key-proxy")) {
            // For deploy/session.sh while an app runs, not Clayfin itself.
            // `--key-proxy MAP [--no-mouse] [--pad-keys]`
            const map = args.next() orelse "";
            var no_mouse = false;
            var pads_as_keys = false;
            while (args.next()) |a| {
                if (std.mem.eql(u8, a, "--no-mouse")) no_mouse = true;
                if (std.mem.eql(u8, a, "--pad-keys")) pads_as_keys = true;
            }
            return keyproxy.run(init.io, map, !no_mouse, pads_as_keys, keymap.linuxName);
        } else if (std.mem.eql(u8, arg, "--volume-overlay")) {
            // Also for deploy/session.sh: the volume keys in an app. Takes
            // Clayfin's arguments for the icons in config.yml.
            only_volume = true;
        } else if (std.mem.eql(u8, arg, "--apps")) {
            apps_path = args.next() orelse return error.MissingAppsPath;
        } else if (std.mem.eql(u8, arg, "--keys")) {
            keys_path = args.next() orelse return error.MissingKeysPath;
        } else if (std.mem.eql(u8, arg, "--mpv-config")) {
            mpv_conf = args.next() orelse return error.MissingMpvConfigPath;
            mpv_conf_given = true;
        } else if (std.mem.eql(u8, arg, "--stats")) {
            stats.visible = true;
        } else if (std.mem.eql(u8, arg, "--config")) {
            config_path = args.next() orelse return error.MissingConfigPath;
        } else if (std.mem.eql(u8, arg, "--version")) {
            try std.Io.File.stdout().writeStreamingAll(init.io, "clayfin " ++ @import("build_options").version ++ "\n");
            return 0;
        } else {
            std.log.err("unknown argument '{s}'", .{arg});
            std.process.exit(2);
        }
    }
    if (only_volume) {
        const icons_from = config.load(init.io, init.arena.allocator(), config_path) catch config.Config{};
        return volume_overlay.run(init.io, gpa, icons_from);
    }
    settings = config.load(init.io, init.arena.allocator(), config_path) catch std.process.exit(1);
    pause.dim_after_ms = @as(u64, settings.dim_after) * std.time.ms_per_min;
    // Not when coming back from an app: the TV is on then, or was switched off on purpose.
    if (settings.tv_mac) |mac| if (init.environ_map.get("CLAYFIN_AFTER_APP") == null) wol.send(mac, "TV");

    // DRM vs. window is only a choice of SDL video driver.
    if (drm) {
        try check(c.SDL_SetHint(c.SDL_HINT_VIDEO_DRIVER, "kmsdrm"));
        // SDL's atomic mode lets the GPU start a frame only after the previous
        // one is on the screen. A frame of 35 ms then takes three whole
        // refreshes at 60 Hz, which is only 20 fps. The older way really has
        // three buffers, so the GPU can work ahead.
        _ = c.SDL_SetHint(c.SDL_HINT_KMSDRM_ATOMIC, "0");
    }
    try check(c.SDL_Init(c.SDL_INIT_VIDEO | c.SDL_INIT_GAMEPAD));
    defer c.SDL_Quit();

    try check(c.SDL_GL_SetAttribute(c.SDL_GL_CONTEXT_PROFILE_MASK, c.SDL_GL_CONTEXT_PROFILE_ES));
    try check(c.SDL_GL_SetAttribute(c.SDL_GL_CONTEXT_MAJOR_VERSION, 3));
    try check(c.SDL_GL_SetAttribute(c.SDL_GL_CONTEXT_MINOR_VERSION, 0));

    // VAAPI interop needs EGL, also on X11.
    _ = c.SDL_SetHint(c.SDL_HINT_VIDEO_FORCE_EGL, "1");

    var flags: c.SDL_WindowFlags = c.SDL_WINDOW_OPENGL;
    flags |= if (drm) c.SDL_WINDOW_FULLSCREEN else c.SDL_WINDOW_RESIZABLE;
    keymap.load(init.io, gpa, keys_path);
    apps.load(init.io, init.arena.allocator(), apps_path, init.environ_map);

    const window = c.SDL_CreateWindow("Clayfin", 1280, 720, flags) orelse return error.Window;
    defer c.SDL_DestroyWindow(window);
    if (!mouse.enabled) _ = c.SDL_HideCursor();
    display.init(window, settings.match_refresh_rate, drm, settings.refresh_rate_wait);
    const gl = c.SDL_GL_CreateContext(window) orelse return error.GlContext;
    defer _ = c.SDL_GL_DestroyContext(gl);
    _ = c.SDL_GL_SetSwapInterval(1);
    try renderer.init();
    try text.init(gpa);
    defer text.deinit(gpa);
    try text.initIcons(settings.icon_font, settings.icons);

    const clay_mem = try gpa.alloc(u8, c.Clay_MinMemorySize());
    defer gpa.free(clay_mem);
    _ = c.Clay_Initialize(
        c.Clay_CreateArenaWithCapacityAndMemory(clay_mem.len, clay_mem.ptr),
        .{ .width = 1280, .height = 720 },
        .{ .errorHandlerFunction = onClayError },
    );
    c.Clay_SetMeasureTextFunction(text.measure, null);

    const mpv = c.mpv_create() orelse return error.Mpv;
    defer c.mpv_terminate_destroy(mpv);
    _ = c.mpv_set_option_string(mpv, "terminal", "yes");
    _ = c.mpv_set_option_string(mpv, "msg-level", "all=warn,vd=info");
    // mpv's default scalers and HDR analysis are too slow for 4K on small
    // integrated GPUs: frames were dropped. This profile leaves them out.
    if (c.mpv_set_option_string(mpv, "profile", "fast") < 0) std.log.warn("mpv: no profile 'fast'", .{});
    _ = c.mpv_set_option_string(mpv, "hwdec", "vaapi,auto-safe");
    _ = c.mpv_set_option_string(mpv, "input-terminal", "no");
    _ = c.mpv_set_option_string(mpv, "keep-open", "no");
    _ = c.mpv_set_option_string(mpv, "volume-max", "100"); // louder would distort
    if (c.mpv_initialize(mpv) < 0) return error.MpvInit;
    // Only after the start, because mpv does not print mistakes in the file before.
    switch (c.mpv_load_config_file(mpv, mpv_conf)) {
        0 => std.log.info("using {s}", .{mpv_conf}),
        c.MPV_ERROR_INVALID_PARAMETER => if (mpv_conf_given) std.log.warn("cannot read {s}", .{mpv_conf}),
        else => std.log.warn("{s} has errors", .{mpv_conf}),
    }
    try state.init(init.arena.allocator(), init.environ_map);
    profiles.init(init.io);
    if (settings.username.len == 0) profiles.load(settings.server);
    volume.init(init.io, gpa, mpv);
    defer volume.deinit(init.io);
    // Set last: anything else would open its own window.
    _ = c.mpv_set_option_string(mpv, "vo", "libmpv");

    var gl_init: c.mpv_opengl_init_params = .{ .get_proc_address = getProcAddress };
    // Render node for VAAPI interop on DRM. Adjust the path if needed.
    const render_fd = if (drm) std.c.open("/dev/dri/renderD128", .{ .ACCMODE = .RDWR }) else -1;
    defer if (render_fd >= 0) {
        _ = std.c.close(render_fd);
    };
    var drm_params: c.mpv_opengl_drm_params_v2 = .{ .fd = -1, .crtc_id = -1, .connector_id = -1, .render_fd = render_fd };
    // Native display handle, needed for zero-copy VAAPI.
    var native: c.mpv_render_param = .{ .type = c.MPV_RENDER_PARAM_INVALID, .data = null };
    const props = c.SDL_GetWindowProperties(window);
    if (drm) {
        native = .{ .type = c.MPV_RENDER_PARAM_DRM_DISPLAY_V2, .data = &drm_params };
    } else if (c.SDL_GetPointerProperty(props, c.SDL_PROP_WINDOW_WAYLAND_DISPLAY_POINTER, null)) |d| {
        native = .{ .type = c.MPV_RENDER_PARAM_WL_DISPLAY, .data = d };
    } else if (c.SDL_GetPointerProperty(props, c.SDL_PROP_WINDOW_X11_DISPLAY_POINTER, null)) |d| {
        native = .{ .type = c.MPV_RENDER_PARAM_X11_DISPLAY, .data = d };
    }
    var params = [_]c.mpv_render_param{
        .{ .type = c.MPV_RENDER_PARAM_API_TYPE, .data = @ptrCast(@constCast(c.MPV_RENDER_API_TYPE_OPENGL_NEXT)) },
        .{ .type = c.MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, .data = &gl_init },
        native,
        .{ .type = c.MPV_RENDER_PARAM_INVALID, .data = null },
    };
    var mpv_gl: ?*c.mpv_render_context = null;
    if (c.mpv_render_context_create(&mpv_gl, mpv, &params) < 0) return error.MpvRender;
    // Must be freed before mpv_terminate_destroy (defers run in reverse).
    defer c.mpv_render_context_free(mpv_gl);

    wake_event = c.SDL_RegisterEvents(1);
    c.mpv_render_context_set_update_callback(mpv_gl, onMpvUpdate, null);
    c.mpv_set_wakeup_callback(mpv, onMpvUpdate, null);
    _ = c.mpv_observe_property(mpv, 1, "time-pos", c.MPV_FORMAT_DOUBLE);
    _ = c.mpv_observe_property(mpv, 2, "duration", c.MPV_FORMAT_DOUBLE);
    _ = c.mpv_observe_property(mpv, 3, "pause", c.MPV_FORMAT_FLAG);
    _ = c.mpv_observe_property(mpv, 4, "track-list", c.MPV_FORMAT_NODE);
    if (!volume.system) {
        _ = c.mpv_observe_property(mpv, 5, "volume", c.MPV_FORMAT_DOUBLE);
        _ = c.mpv_observe_property(mpv, 6, "mute", c.MPV_FORMAT_FLAG);
    }

    var client = try jellyfin.Client.init(init.io, gpa, init.arena.allocator(), settings);
    defer client.deinit();
    var images: Images = .{ .io = init.io, .gpa = gpa, .client = &client, .wake = wake };
    defer images.deinit();
    // Trickplay tiles are large (3200 × 1800 pixels at 320 wide), so only a few.
    var thumbs: Images = .{ .io = init.io, .gpa = gpa, .client = &client, .wake = wake, .max = 4 };
    defer thumbs.deinit();
    // Runs on every way out, so the position is never lost.
    var reporter: Reporter = .{ .io = init.io, .client = &client };
    defer reporter.finish();
    var browser: Browser = .{ .io = init.io, .gpa = gpa, .client = &client, .images = &images, .wake = wake, .frame = .init(gpa) };
    defer browser.deinit();
    defer if (playing) |*video| video.deinit();
    if (settings.username.len > 0) {
        hidden.load(init.io, null);
        browser.load(.home);
    } else if (startProfile(init.environ_map.get("CLAYFIN_AFTER_APP") != null)) |profile| {
        try client.useProfile(profile);
        hidden.load(init.io, profile.id());
        browser.load(.home);
    } else if (profiles.len() == 0) {
        browser.load(.home); // asks for Quick Connect
    } else browser.openPicker();
    // Commands of other devices, e.g. "Play on" in the Jellyfin app of a phone.
    var control: remote.Remote = .{ .io = init.io, .gpa = gpa, .client = &client, .wake = wake };
    control.start();
    defer control.stop();

    var dirty = true;
    var new_frame = false; // the next redraw shows a new video frame
    var running = true;
    var exit_code: u8 = 0;
    while (running) {
        var ev: c.SDL_Event = undefined;
        // Sleeps while there is nothing to do.
        var deadline: u64 = std.math.maxInt(u64);
        if (controlsHide()) deadline = hide_at;
        if (volume.hide_at != 0) deadline = @min(deadline, volume.hide_at);
        if (held) |hold| deadline = @min(deadline, hold.at);
        deadline = @min(deadline, stick.deadline());
        if (seek.target != null) deadline = @min(deadline, seek.send_at);
        if (notice_until != 0) deadline = @min(deadline, notice_until);
        if (start_after_switch != 0) deadline = @min(deadline, start_after_switch);
        if (restore_rate_at != 0) deadline = @min(deadline, restore_rate_at);
        deadline = @min(deadline, pause.deadline());
        // The clock at the top, end times on the pages; while a video runs, its frames redraw it.
        if (pause.showsClock() and (idle or paused)) deadline = @min(deadline, pause.nextMinute());
        var has = if (dirty)
            c.SDL_PollEvent(&ev)
        else if (deadline != std.math.maxInt(u64))
            c.SDL_WaitEventTimeout(&ev, @intCast(deadline -| c.SDL_GetTicks()))
        else
            c.SDL_WaitEvent(&ev);
        while (has) : (has = c.SDL_PollEvent(&ev)) {
            var action: ?Action = null;
            switch (ev.type) {
                c.SDL_EVENT_QUIT => running = false,
                c.SDL_EVENT_TEXT_INPUT => if (waking_key != null) {
                    continue;
                } else if (idle and browser.typing()) {
                    browser.typed(std.mem.span(ev.text.text));
                    dirty = true;
                },
                c.SDL_EVENT_KEY_DOWN => if (wakes(keyCode(ev.key))) {
                    _ = isRepeat(ev.key); // keeps track of keys SDL does not know
                    dirty = true;
                } else if (idle and browser.typing() and writes(&browser, ev.key)) {
                    held = null;
                    dirty = true;
                } else {
                    const repeat = isRepeat(ev.key);
                    const found = keymap.findKey(ev.key);
                    if (!found.any()) {
                        if (!repeat) keymap.logUnbound(ev.key);
                    } else if (!repeat) {
                        action = pressed(&browser, false, keyCode(ev.key), found);
                    } else if (held == null and found.hold == null) {
                        // A key that may be held does not repeat.
                        if (found.tap) |a| if (repeats(a)) {
                            action = a;
                        };
                    }
                },
                c.SDL_EVENT_KEY_UP => {
                    if (ev.key.key == c.SDLK_UNKNOWN) raw_down = 0;
                    if (waking_key == keyCode(ev.key)) {
                        waking_key = null;
                        continue;
                    }
                    action = released(false, keyCode(ev.key));
                },
                c.SDL_EVENT_GAMEPAD_BUTTON_DOWN => if (pause.activity()) {
                    held = null;
                    dirty = true;
                } else {
                    action = pressed(&browser, true, ev.gbutton.button, keymap.findButton(ev.gbutton.button));
                },
                c.SDL_EVENT_GAMEPAD_BUTTON_UP => action = released(true, ev.gbutton.button),
                c.SDL_EVENT_GAMEPAD_AXIS_MOTION => stick.moved(ev.gaxis.which, ev.gaxis.axis, ev.gaxis.value),
                c.SDL_EVENT_GAMEPAD_UPDATE_COMPLETE => if (stick.settled(ev.gdevice.which, c.SDL_GetTicks())) |a| {
                    held = null;
                    if (pause.activity()) {
                        stick.pause(); // it only brought the picture back
                        dirty = true;
                    } else action = a;
                },
                c.SDL_EVENT_GAMEPAD_ADDED => _ = c.SDL_OpenGamepad(ev.gdevice.which),
                c.SDL_EVENT_GAMEPAD_REMOVED => stick.removed(ev.gdevice.which),
                c.SDL_EVENT_MOUSE_MOTION => if (mouse.enabled) {
                    if (pause.activity()) dirty = true;
                    const density = c.SDL_GetWindowPixelDensity(window);
                    if (mouse.moveTo(ev.motion.x * density, ev.motion.y * density) and (idle or paused)) dirty = true;
                    if (idle or (ev.motion.xrel == 0 and ev.motion.yrel == 0)) continue;
                    if (!mouse.active) dirty = true; // the arrow back appears
                    mouse.active = true;
                    if (showOverlay()) dirty = true;
                    if (paused and mouse.over(.bar)) dirty = true; // the preview follows
                    if (drag != null) {
                        drag = mouse.fraction(.bar);
                        if (paused) dirty = true; // otherwise the next video frame shows it
                    }
                },
                c.SDL_EVENT_MOUSE_BUTTON_DOWN => if (mouse.enabled) {
                    held = null;
                    if (pause.activity()) {
                        dirty = true;
                        continue;
                    }
                    switch (ev.button.button) {
                        c.SDL_BUTTON_LEFT, c.SDL_BUTTON_RIGHT => {
                            if (mouse.stale) continue;
                            const left = ev.button.button == c.SDL_BUTTON_LEFT;
                            if (!idle and browser.overVideo()) {
                                if (left) if (mouse.pointed()) |t| browser.click(t, ev.button.clicks);
                            } else if (!idle) {
                                if (left) try clickVideo(mpv, window, ev.button.clicks);
                            } else {
                                mouse.stale = true;
                                if (!left) browser.rightClick(mouse.pointed()) else if (mouse.pointed()) |t| browser.click(t, ev.button.clicks);
                            }
                            dirty = true;
                        },
                        c.SDL_BUTTON_X1 => action = .back,
                        else => {},
                    }
                },
                c.SDL_EVENT_MOUSE_BUTTON_UP => if (ev.button.button == c.SDL_BUTTON_LEFT) if (drag) |d| {
                    drag = null;
                    dirty = true;
                    if (duration <= 0) continue;
                    seek.cancel();
                    seekTo(mpv, d * duration);
                },
                c.SDL_EVENT_MOUSE_WHEEL => if (mouse.enabled) {
                    if (pause.activity()) {
                        dirty = true;
                        continue;
                    }
                    var right = ev.wheel.x;
                    var down = -ev.wheel.y;
                    if (c.SDL_GetModState() & c.SDL_KMOD_SHIFT != 0 and right == 0) std.mem.swap(f32, &right, &down);
                    if (idle) {
                        browser.wheel(mouse.pointed(), right, down);
                        mouse.stale = true;
                        dirty = true;
                    } else if (tracks.isOpen()) {
                        _ = showOverlay();
                        tracks.scrollBy(down * scroll.notch);
                        dirty = true;
                    } else if (ev.wheel.integer_y != 0) action = if (ev.wheel.integer_y > 0) .volume_up else .volume_down;
                },
                c.SDL_EVENT_WINDOW_EXPOSED, c.SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED => dirty = true,
                else => {},
            }
            if (ev.type == wake_event) {
                if (c.mpv_render_context_update(mpv_gl) & c.MPV_RENDER_UPDATE_FRAME != 0) {
                    dirty = true;
                    new_frame = true;
                }
                const was_idle = idle;
                if (pollMpv(mpv, &browser) and (overlay or idle or volume.hide_at != 0)) dirty = true;
                if (!was_idle) reporter.update(if (finished and duration > 0) duration else position, paused, reportDetails());
                checkOffers();
                if (!was_idle and idle) {
                    // Another video follows at once: its rate is set when it starts.
                    if (queued == null and remote_queued == null) {
                        _ = display.restore();
                    } else if (display.enabled) restore_rate_at = c.SDL_GetTicks() + 5000;
                    reporter.stop();
                    if (queued) |item| browser.playNext(item) else if (remote_queued) |wanted| browser.playRemote(wanted) else browser.playbackEnded();
                    queued = null;
                    remote_queued = null;
                }
                while (control.take()) |order| {
                    // Another device does not need a key first.
                    if (pause.activity()) dirty = true;
                    if (try obey(mpv, window, &browser, order, &running)) dirty = true;
                }
                if (browser.poll()) {
                    dirty = true;
                    mouse.stale = true;
                }
                if (browser.takeSwitched()) {
                    // Commands from the devices of the new user, and its own answers.
                    control.restart();
                    answered_series_len = 0;
                    answer_audio = .{};
                    answer_sub = .{};
                }
                if (images.poll() and idle) dirty = true;
                if (thumbs.poll() and !idle) dirty = true;
                if (file_loaded) {
                    file_loaded = false;
                    if (playing) |video| {
                        // "auto" only adds them, without selecting one.
                        generation += 1;
                        subs_pending = video.subtitles.len;
                        for (video.subtitles, 0..) |sub, i| {
                            if (sub.forced and i < 64) tracks.forced_external |= @as(u64, 1) << @intCast(i);
                        }
                        for (video.subtitles) |s| commandTagged(mpv, sub_add_tag + generation, &.{ "sub-add", s.url, "auto", s.title, s.lang });
                        chooseAudio(mpv);
                        dirty = true;
                    }
                }
                // A switch of the refresh rate first, then the video, so nothing of it is missed.
                const may_start = if (start_after_switch != 0)
                    c.SDL_GetTicks() >= start_after_switch
                else if (browser.chosen) |video| blk: {
                    if (!display.fit(video.fps) or display.wait_ms == 0) break :blk true;
                    start_after_switch = c.SDL_GetTicks() + display.wait_ms;
                    break :blk false;
                } else true;
                if (may_start) if (browser.takeChosen()) |video| {
                    start_after_switch = 0;
                    restore_rate_at = 0;
                    if (playing) |*old| old.deinit();
                    playing = video;
                    // Fresh renderer, so no VO or hwdec state survives a stop.
                    c.mpv_render_context_free(mpv_gl);
                    mpv_gl = null;
                    if (c.mpv_render_context_create(&mpv_gl, mpv, &params) < 0) return error.MpvRender;
                    c.mpv_render_context_set_update_callback(mpv_gl, onMpvUpdate, null);
                    position = @as(f64, @floatFromInt(video.ticks)) / jellyfin.ticks_per_second;
                    duration = 0;
                    stats.reset();
                    var url: [1024]u8 = undefined;
                    var header: [512]u8 = undefined;
                    var begin: [32]u8 = undefined;
                    _ = c.mpv_set_property_string(mpv, "http-header-fields", try client.streamHeader(&header));
                    _ = c.mpv_set_property_string(mpv, "start", try std.fmt.bufPrintZ(&begin, "{d:.3}", .{position}));
                    // Every video starts without subtitles, and with mpv's
                    // audio track (or the one chosen in the menu) until the
                    // languages choose one.
                    _ = c.mpv_set_property_string(mpv, "sid", "no");
                    var aid: [24]u8 = undefined;
                    _ = c.mpv_set_property_string(mpv, "aid", if (video.audio) |id| try std.fmt.bufPrintZ(&aid, "{d}", .{id}) else "auto");
                    command(mpv, &.{ "loadfile", try client.streamUrl(&url, video.id) });
                    command(mpv, &.{ "set", "pause", "no" });
                    reporter.start(video.id, video.source, video.ticks);
                    if (video.started_by) |name| {
                        var buf: [128]u8 = undefined;
                        showNotice(if (name.len > 0) std.fmt.bufPrint(&buf, "Started by {s} on another device", .{name}) catch "Started on another device" else "Started on another device", 4000);
                    }
                    finished = false;
                    if (video.series) |series| hidden.remove(init.io, series);
                    idle = false;
                    overlay = false;
                    mouse.active = false;
                    mouse.stale = true;
                };
            }
            // Keys do nothing while the TV is black after a switch.
            if (action) |a| if (start_after_switch == 0) {
                if (try perform(mpv, window, &browser, a, &running)) dirty = true;
            };
        }
        if (browser.quit) running = false;
        if (browser.takeLaunch()) |i| {
            if (apps.launch(init.io, i, mouse.enabled, keymap.linuxCode, browser.appUser())) {
                exit_code = apps.exit_code;
                running = false;
                continue;
            } else |err| {
                std.log.err("app: {t}", .{err});
                browser.say("The app could not be started.");
                dirty = true;
            }
        }
        const typing = idle and browser.typing();
        if (typing != c.SDL_TextInputActive(window)) {
            _ = if (typing) c.SDL_StartTextInput(window) else c.SDL_StopTextInput(window);
        }
        if (held) |hold| if (c.SDL_GetTicks() >= hold.at) {
            held = null;
            if (canHold(&browser, hold.hold) and try perform(mpv, window, &browser, hold.hold, &running)) dirty = true;
        };
        if (stick.repeated(c.SDL_GetTicks())) |a| if (start_after_switch == 0) {
            _ = pause.activity(); // held for long, it keeps the picture bright
            if (try perform(mpv, window, &browser, a, &running)) dirty = true;
        };
        if (seek.due()) |t| {
            if (!idle) seekTo(mpv, t);
            dirty = true;
        }
        if (controlsHide() and c.SDL_GetTicks() >= hide_at) {
            overlay = false;
            mouse.active = false;
            tracks.close();
            dirty = true;
        }
        const cursor = mouse.enabled and (idle or mouse.active);
        if (cursor != c.SDL_CursorVisible()) {
            _ = if (cursor) c.SDL_ShowCursor() else c.SDL_HideCursor();
        }
        if (report_soon) {
            report_soon = false;
            if (!idle) reporter.nudge();
        }
        if (start_after_switch != 0 and c.SDL_GetTicks() >= start_after_switch) wake(); // starts it
        if (restore_rate_at != 0 and c.SDL_GetTicks() >= restore_rate_at) {
            restore_rate_at = 0;
            // The next video did not come (e.g. it failed to load).
            if (idle and start_after_switch == 0) _ = display.restore();
        }
        if (notice_until != 0 and c.SDL_GetTicks() >= notice_until) {
            notice_until = 0;
            dirty = true;
        }
        if (pause.update(idle or paused)) dirty = true;
        if ((idle or paused) and pause.minuteChanged()) dirty = true;
        if (volume.expired()) {
            volume.save(init.io);
            if (idle or paused) dirty = true;
        }
        if (!dirty or !running) continue;
        dirty = false;

        var w: c_int = 0;
        var h: c_int = 0;
        _ = c.SDL_GetWindowSizeInPixels(window, &w, &h);

        var fbo: c.mpv_opengl_fbo = .{ .fbo = 0, .w = w, .h = h };
        var flip: c_int = 1;
        var block: c_int = 0;
        var frame = [_]c.mpv_render_param{
            .{ .type = c.MPV_RENDER_PARAM_OPENGL_FBO, .data = &fbo },
            .{ .type = c.MPV_RENDER_PARAM_FLIP_Y, .data = &flip },
            .{ .type = c.MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, .data = &block },
            .{ .type = c.MPV_RENDER_PARAM_INVALID, .data = null },
        };
        if (idle) {
            // Nothing loaded: the browser needs an empty background.
            c.glBindFramebuffer(c.GL_FRAMEBUFFER, 0);
            c.glDisable(c.GL_SCISSOR_TEST);
            c.glClearColor(0, 0, 0, 1);
            c.glClear(c.GL_COLOR_BUFFER_BIT);
        } else {
            var info: c.mpv_render_frame_info = .{};
            _ = c.mpv_render_context_get_info(mpv_gl, .{ .type = c.MPV_RENDER_PARAM_NEXT_FRAME_INFO, .data = &info });
            stats.gpuBegin();
            _ = c.mpv_render_context_render(mpv_gl, &frame);
            stats.gpuEnd(new_frame);
            // The GPU is already working. mpv would wait for the right moment
            // as well, but then the measured GPU time would include the wait.
            if (info.target_time > 0) {
                const early = info.target_time - c.mpv_get_time_ns(mpv);
                if (early > 0) c.SDL_DelayPrecise(@intCast(@min(early, 100 * std.time.ns_per_ms)));
            }
        }
        renderer.draw(layout(&browser, &thumbs, @floatFromInt(w), @floatFromInt(h)), w, h);
        if (mouse.end() or scroll.moving) {
            if (idle or paused) dirty = true; // otherwise with the next video frame
        }
        try check(c.SDL_GL_SwapWindow(window));
        c.mpv_render_context_report_swap(mpv_gl);
        if (idle) images.endFrame() else {
            thumbs.endFrame();
            stats.swapped(mpv, window, new_frame);
        }
        new_frame = false;
    }
    // The defers still run: the position is reported, the volume saved.
    return exit_code;
}

// `zig build test`: the files with unit tests.
test {
    _ = @import("apps.zig");
    _ = @import("clock.zig");
    _ = @import("config.zig");
    _ = @import("hidden.zig");
    _ = @import("icons.zig");
    _ = @import("jellyfin.zig");
    _ = @import("keyproxy.zig");
    _ = @import("language.zig");
    _ = @import("profiles.zig");
    _ = @import("qr.zig");
    _ = @import("refresh.zig");
    _ = @import("remote.zig");
    _ = @import("scroll.zig");
    _ = @import("stats.zig");
    _ = @import("stick.zig");
    _ = @import("controllers.zig");
    _ = @import("tracks.zig");
    _ = @import("volume.zig");
    _ = @import("wol.zig");
}
