// SPDX-License-Identifier: GPL-3.0-or-later
//! Logging in with Quick Connect: shows a code that is entered in another
//! Jellyfin app, in the background until it was entered.
const std = @import("std");
const jellyfin = @import("jellyfin.zig");

/// How often to ask the server whether the code was entered.
const interval_s = 3;

pub const QuickConnect = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    client: *jellyfin.Client,
    /// Wakes the main loop. Called from the task.
    wake: *const fn () void,
    task: ?std.Io.Future(anyerror!void) = null,
    done: std.atomic.Value(bool) = .init(false),
    /// The code changed since `poll` last saw it.
    changed: std.atomic.Value(bool) = .init(false),
    mutex: std.Io.Mutex = .init, // for the code
    code_buf: [16]u8 = undefined,
    code_len: usize = 0,
    /// Taken by `code`, for the main thread.
    shown_buf: [16]u8 = undefined,
    shown_len: usize = 0,

    /// Must not move afterwards.
    pub fn start(self: *QuickConnect) !void {
        self.task = try self.io.concurrent(run, .{self});
    }

    pub fn deinit(self: *QuickConnect) void {
        if (self.task) |*task| task.cancel(self.io) catch {};
        self.task = null;
    }

    /// Returns null while the code is still waiting, otherwise how it ended.
    /// `changed` tells whether there is a new code to show.
    pub fn poll(self: *QuickConnect, changed: *bool) ?anyerror!void {
        if (self.changed.swap(false, .acquire)) {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            @memcpy(self.shown_buf[0..self.code_len], self.code_buf[0..self.code_len]);
            self.shown_len = self.code_len;
            changed.* = true;
        }
        if (self.task == null or !self.done.load(.acquire)) return null;
        const result = self.task.?.await(self.io);
        self.task = null;
        return result;
    }

    /// Empty until the server gave one.
    pub fn code(self: *const QuickConnect) []const u8 {
        return self.shown_buf[0..self.shown_len];
    }

    fn run(self: *QuickConnect) anyerror!void {
        defer {
            self.done.store(true, .release);
            self.wake();
        }
        if (!try self.client.quickConnectEnabled()) return error.QuickConnectDisabled;
        var scratch = std.heap.ArenaAllocator.init(self.gpa);
        defer scratch.deinit();
        const secret = while (true) {
            _ = scratch.reset(.retain_capacity);
            const new = try self.client.quickConnectInitiate(scratch.allocator());
            self.show(new.Code);
            std.log.info("quick connect: code {s}", .{new.Code});
            if (try self.wait(new.Secret)) break new.Secret;
            std.log.info("quick connect: the code expired, here is a new one", .{});
        };
        try self.client.quickConnectLogin(secret);
    }

    /// Returns false if the code expired before it was entered.
    fn wait(self: *QuickConnect, secret: []const u8) !bool {
        while (true) {
            try self.io.sleep(.fromSeconds(interval_s), .awake);
            const entered = self.client.quickConnectEntered(secret) catch |err| {
                if (err == error.NotFound) return false;
                return err;
            };
            if (entered) return true;
        }
    }

    fn show(self: *QuickConnect, new: []const u8) void {
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            self.code_len = @min(new.len, self.code_buf.len);
            @memcpy(self.code_buf[0..self.code_len], new[0..self.code_len]);
        }
        self.changed.store(true, .release);
        self.wake();
    }
};
