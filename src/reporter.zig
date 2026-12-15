// SPDX-License-Identifier: GPL-3.0-or-later
//! Tells Jellyfin in the background what is playing and how far. Another
//! device that controls Clayfin shows what these reports say.
const std = @import("std");
const jellyfin = @import("jellyfin.zig");

const interval: std.Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(10), .clock = .awake } };
const patience: std.Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(3), .clock = .awake } };

/// What else the reports carry. Stream indices are Jellyfin's; -1 is none.
pub const Details = struct {
    audio: i64 = -1,
    subtitle: i64 = -1,
    volume: u8 = 100,
    muted: bool = false,
};

pub const Reporter = struct {
    io: std.Io,
    client: *jellyfin.Client,
    id_buf: [64]u8 = undefined,
    id: []const u8 = "",
    source_buf: [64]u8 = undefined,
    source: []const u8 = "",
    ticks: std.atomic.Value(i64) = .init(0),
    paused: std.atomic.Value(bool) = .init(false),
    audio: std.atomic.Value(i64) = .init(-1),
    subtitle: std.atomic.Value(i64) = .init(-1),
    volume: std.atomic.Value(u8) = .init(100),
    muted: std.atomic.Value(bool) = .init(false),
    /// Something changed that should be reported at once, or it stops.
    nudged: std.Io.Event = .unset,
    stopping: std.atomic.Value(bool) = .init(false),
    task: ?std.Io.Future(void) = null,

    pub fn start(self: *Reporter, id: []const u8, source: []const u8, ticks: i64) void {
        self.finish();
        if (id.len > self.id_buf.len or source.len > self.source_buf.len) return std.log.err("progress report: invalid id", .{});
        @memcpy(self.id_buf[0..id.len], id);
        self.id = self.id_buf[0..id.len];
        @memcpy(self.source_buf[0..source.len], source);
        self.source = self.source_buf[0..source.len];
        self.ticks.store(ticks, .monotonic);
        self.paused.store(false, .monotonic);
        self.stopping.store(false, .monotonic);
        self.nudged.reset();
        self.client.reported.reset();
        self.task = self.io.concurrent(run, .{self}) catch |err| {
            std.log.err("progress report: {t}", .{err});
            self.client.reported.set(self.io);
            return;
        };
    }

    /// A change of pause, tracks or volume is reported at once.
    pub fn update(self: *Reporter, seconds: f64, paused: bool, details: Details) void {
        self.ticks.store(@intFromFloat(@max(seconds, 0) * jellyfin.ticks_per_second), .monotonic);
        var changed = self.paused.swap(paused, .monotonic) != paused;
        changed = self.audio.swap(details.audio, .monotonic) != details.audio or changed;
        changed = self.subtitle.swap(details.subtitle, .monotonic) != details.subtitle or changed;
        changed = self.volume.swap(details.volume, .monotonic) != details.volume or changed;
        changed = self.muted.swap(details.muted, .monotonic) != details.muted or changed;
        if (changed and self.task != null) self.nudge();
    }

    /// Reports soon, e.g. after a seek.
    pub fn nudge(self: *Reporter) void {
        self.nudged.set(self.io);
    }

    /// Reports the last position as the final one, without blocking.
    pub fn stop(self: *Reporter) void {
        self.stopping.store(true, .release);
        self.nudged.set(self.io);
    }

    /// Waits for the final report, but not forever.
    pub fn finish(self: *Reporter) void {
        if (self.task) |*task| {
            self.stop();
            self.client.reported.waitTimeout(self.io, patience) catch std.log.warn("progress report: server does not answer", .{});
            task.cancel(self.io);
            self.task = null;
        }
    }

    fn run(self: *Reporter) void {
        defer self.client.reported.set(self.io);
        self.send("/Sessions/Playing");
        // Without regular reports the server would end the session by itself.
        while (true) {
            self.nudged.waitTimeout(self.io, interval) catch |err| switch (err) {
                error.Timeout => {},
                error.Canceled => return,
            };
            self.nudged.reset();
            if (self.stopping.load(.acquire)) break;
            self.send("/Sessions/Playing/Progress");
        }
        self.send("/Sessions/Playing/Stopped");
    }

    fn send(self: *Reporter, path: []const u8) void {
        const audio = self.audio.load(.monotonic);
        self.client.post(path, .{
            .ItemId = self.id,
            .MediaSourceId = self.source,
            .PositionTicks = self.ticks.load(.monotonic),
            .IsPaused = self.paused.load(.monotonic),
            .AudioStreamIndex = if (audio >= 0) audio else null,
            .SubtitleStreamIndex = self.subtitle.load(.monotonic),
            .VolumeLevel = self.volume.load(.monotonic),
            .IsMuted = self.muted.load(.monotonic),
            .CanSeek = true,
            .PlayMethod = "DirectPlay",
        }) catch |err| std.log.warn("progress report: {t}", .{err});
    }
};
