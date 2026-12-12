//! Tells Jellyfin in the background what is playing and how far.
const std = @import("std");
const jellyfin = @import("jellyfin.zig");

const interval: std.Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(10), .clock = .awake } };
const patience: std.Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(3), .clock = .awake } };

pub const Reporter = struct {
    io: std.Io,
    client: *jellyfin.Client,
    id_buf: [64]u8 = undefined,
    id: []const u8 = "",
    ticks: std.atomic.Value(i64) = .init(0),
    paused: std.atomic.Value(bool) = .init(false),
    stopped: std.Io.Event = .unset,
    task: ?std.Io.Future(void) = null,

    pub fn start(self: *Reporter, id: []const u8, ticks: i64) void {
        self.finish();
        if (id.len > self.id_buf.len) return std.log.err("progress report: invalid id", .{});
        @memcpy(self.id_buf[0..id.len], id);
        self.id = self.id_buf[0..id.len];
        self.ticks.store(ticks, .monotonic);
        self.paused.store(false, .monotonic);
        self.stopped.reset();
        self.client.reported.reset();
        self.task = self.io.concurrent(run, .{self}) catch |err| {
            std.log.err("progress report: {t}", .{err});
            self.client.reported.set(self.io);
            return;
        };
    }

    pub fn update(self: *Reporter, seconds: f64, paused: bool) void {
        self.ticks.store(@intFromFloat(@max(seconds, 0) * jellyfin.ticks_per_second), .monotonic);
        self.paused.store(paused, .monotonic);
    }

    /// Reports the last position as the final one, without blocking.
    pub fn stop(self: *Reporter) void {
        self.stopped.set(self.io);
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
            self.stopped.waitTimeout(self.io, interval) catch |err| switch (err) {
                error.Timeout => {
                    self.send("/Sessions/Playing/Progress");
                    continue;
                },
                error.Canceled => return,
            };
            break;
        }
        self.send("/Sessions/Playing/Stopped");
    }

    fn send(self: *Reporter, path: []const u8) void {
        self.client.post(path, .{
            .ItemId = self.id,
            .PositionTicks = self.ticks.load(.monotonic),
            .IsPaused = self.paused.load(.monotonic),
            .CanSeek = true,
            .PlayMethod = "DirectPlay",
        }) catch |err| std.log.warn("progress report: {t}", .{err});
    }
};
