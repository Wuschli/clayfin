// SPDX-License-Identifier: GPL-3.0-or-later
//! The page "Who is watching?": a card for each profile of this box, and one
//! to add a profile with Quick Connect. Names and pictures come from the
//! server in the background, with each profile's own token; a profile whose
//! token the server rejects is removed.
const std = @import("std");
const c = @import("c");
const ui = @import("ui.zig");
const fit = @import("text.zig").fit;
const jellyfin = @import("jellyfin.zig");
const profiles = @import("profiles.zig");
const Images = @import("images.zig").Images;
const mouse = @import("mouse.zig");
const Action = @import("keymap.zig").Action;

pub const Outcome = union(enum) {
    none,
    chosen: profiles.Profile,
    /// The card that adds a profile.
    add,
    /// Leaves the page, if it was opened from the start page.
    back,
};

/// What the server said about a profile.
const Found = struct {
    id_buf: [64]u8 = undefined,
    id_len: usize = 0,
    name_buf: [128]u8 = undefined,
    name_len: usize = 0,
    tag_buf: [64]u8 = undefined,
    tag_len: usize = 0,
    answer: enum { unknown, known, rejected } = .unknown,

    fn id(self: *const Found) []const u8 {
        return self.id_buf[0..self.id_len];
    }
};

/// Size of the pictures, in units of a 720-line screen.
const picture = 140;
const ring = 6;
const card_gap = 40;

pub const Picker = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    client: *jellyfin.Client,
    /// Wakes the main loop. Called from the task.
    wake: *const fn () void,
    /// Of the profiles, then the card that adds one.
    selected: usize = 0,
    /// Asks whether to remove this profile.
    removing: ?usize = null,
    /// 0: remove, 1: cancel.
    confirm: usize = 1,
    task: ?std.Io.Future(void) = null,
    done: std.atomic.Value(bool) = .init(false),
    /// Written by the task until `done`.
    found: [profiles.max]Found = undefined,
    found_len: usize = 0,
    /// Profiles the server did not accept any more.
    dropped: usize = 0,

    /// Must not move afterwards. `current`: the profile in use, selected first.
    pub fn start(self: *Picker, current: ?[]const u8) void {
        const count = profiles.len();
        self.selected = if (current) |id| profiles.find(id) orelse 0 else profiles.last() orelse 0;
        self.selected = @min(self.selected, count);
        self.found_len = count;
        for (self.found[0..count], 0..) |*f, i| {
            f.* = .{};
            const p = profiles.get(i) orelse continue;
            @memcpy(f.id_buf[0..p.id_len], p.id());
            f.id_len = p.id_len;
        }
        self.done.store(false, .release);
        self.task = self.io.concurrent(run, .{self}) catch |err| {
            std.log.warn("profiles: {t}", .{err});
            return;
        };
    }

    pub fn deinit(self: *Picker) void {
        if (self.task) |*task| task.cancel(self.io);
        self.task = null;
    }

    fn run(self: *Picker) void {
        defer {
            self.done.store(true, .release);
            self.wake();
        }
        var scratch = std.heap.ArenaAllocator.init(self.gpa);
        defer scratch.deinit();
        for (self.found[0..self.found_len]) |*f| {
            _ = scratch.reset(.retain_capacity);
            const p = profiles.get(profiles.find(f.id()) orelse continue).?;
            const user = self.client.profileUser(scratch.allocator(), &p) catch |err| switch (err) {
                error.Canceled => return,
                error.Unauthorized => {
                    f.answer = .rejected;
                    continue;
                },
                else => {
                    // Not reachable: the stored names have to do.
                    std.log.warn("profiles: {t}", .{err});
                    return;
                },
            };
            f.name_len = @min(user.Name.len, f.name_buf.len);
            @memcpy(f.name_buf[0..f.name_len], user.Name[0..f.name_len]);
            const tag = user.PrimaryImageTag orelse "";
            f.tag_len = if (tag.len <= f.tag_buf.len) tag.len else 0;
            @memcpy(f.tag_buf[0..f.tag_len], tag[0..f.tag_len]);
            f.answer = .known;
        }
    }

    /// Takes over the answers of the server. Returns true if something changed.
    pub fn poll(self: *Picker) bool {
        if (self.task == null or !self.done.load(.acquire)) return false;
        self.task.?.await(self.io);
        self.task = null;
        for (self.found[0..self.found_len]) |*f| switch (f.answer) {
            .unknown => {},
            .known => profiles.rename(f.id(), f.name_buf[0..f.name_len]),
            .rejected => if (profiles.remove(f.id(), null)) {
                std.log.warn("profiles: the server rejected the login of a profile, it is removed", .{});
                self.dropped += 1;
            },
        };
        self.selected = @min(self.selected, profiles.len());
        return true;
    }

    fn picturePath(self: *const Picker, a: std.mem.Allocator, id: []const u8, size: u32) ?[]const u8 {
        for (self.found[0..self.found_len]) |*f| {
            if (!std.mem.eql(u8, f.id(), id) or f.tag_len == 0) continue;
            const user: jellyfin.User = .{ .PrimaryImageTag = f.tag_buf[0..f.tag_len] };
            return user.picture(a, id, size);
        }
        return null;
    }

    /// Keys and buttons.
    pub fn handle(self: *Picker, action: Action) Outcome {
        const count = profiles.len();
        if (self.removing) |i| {
            switch (action) {
                .up, .down, .left, .right => self.confirm = 1 - self.confirm,
                .select => {
                    if (self.confirm == 0) if (profiles.get(i)) |p| {
                        _ = profiles.remove(p.id(), null);
                        self.selected = @min(self.selected, profiles.len());
                    };
                    self.removing = null;
                },
                .back, .menu => self.removing = null,
                else => {},
            }
            return .none;
        }
        // At either end, jump to the other one.
        switch (action) {
            .left => self.selected = if (self.selected == 0) count else self.selected - 1,
            .right => self.selected = if (self.selected >= count) 0 else self.selected + 1,
            .select => return self.choose(self.selected),
            .menu => if (self.selected < count) {
                self.removing = self.selected;
                self.confirm = 1;
            },
            .back => return .back,
            else => {},
        }
        return .none;
    }

    fn choose(self: *const Picker, index: usize) Outcome {
        _ = self;
        if (profiles.get(index)) |p| return .{ .chosen = p };
        return .add;
    }

    /// The left mouse button.
    pub fn click(self: *Picker, target: mouse.Target) Outcome {
        if (self.removing != null) switch (target) {
            .entry => |i| {
                self.confirm = i;
                return self.handle(.select);
            },
            .panel => return .none,
            else => {
                self.removing = null;
                return .none;
            },
        };
        switch (target) {
            .profile => |i| {
                self.selected = i;
                return self.choose(i);
            },
            .back => return .back,
            else => return .none,
        }
    }

    /// The right mouse button asks whether to remove a profile.
    pub fn rightClick(self: *Picker, target: ?mouse.Target) void {
        if (self.removing != null) {
            if (target == null or target.? != .panel) self.removing = null;
            return;
        }
        const t = target orelse return;
        if (t != .profile or t.profile >= profiles.len()) return;
        self.selected = t.profile;
        _ = self.handle(.menu);
    }

    /// Below the line with the back button; `w` and `h` are what is left of
    /// the screen, which is `screen_w` × `screen_h`.
    pub fn layout(self: *Picker, images: *Images, a: std.mem.Allocator, w: f32, h: f32, screen_w: f32, screen_h: f32, s: f32) void {
        const count = profiles.len();
        var page = ui.box(w, h, ui.none, 0);
        page.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        page.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        page.layout.childGap = @intFromFloat(36 * s);
        page.layout.padding.bottom = @intFromFloat(64 * s);
        ui.open(page);
        defer ui.close();
        ui.text("Who is watching?", 34 * s, ui.white);

        // Smaller cards when many do not fit.
        const cards: f32 = @floatFromInt(count + 1);
        const wanted = (picture + 2 * ring + card_gap) * s;
        const scale = @min(1, w / (cards * wanted));
        const size = picture * s * scale;
        const r = ring * s * scale;
        var row = ui.box(0, 0, ui.none, 0);
        row.layout.sizing = .{ .width = std.mem.zeroes(c.Clay_SizingAxis), .height = std.mem.zeroes(c.Clay_SizingAxis) };
        row.layout.childGap = @intFromFloat(card_gap * s * scale);
        ui.open(row);
        for (0..count + 1) |i| {
            const p = profiles.get(i);
            // Clay keeps the text until the frame is drawn, the copy is gone by then.
            const name = if (p) |*q| (if (q.name().len > 0) a.dupe(u8, q.name()) catch "?" else "?") else "Add profile";
            // Few fixed sizes, so resizing the window does not reload them.
            const fixed = picture * @ceil(s * scale * 2) / 2;
            const path = if (p) |*q| self.picturePath(a, q.id(), @intFromFloat(fixed)) else null;
            self.card(images, a, i, name, path, p == null, size, r, s * scale);
        }
        ui.close();
        if (self.dropped > 0) {
            ui.text("A profile was removed: the server no longer accepts its sign-in.", 20 * s, ui.grey);
        }
        if (self.removing) |i| if (profiles.get(i)) |p| self.layoutConfirm(a, p.name(), screen_w, screen_h, s);
    }

    fn card(self: *const Picker, images: *Images, a: std.mem.Allocator, i: usize, name: []const u8, path: ?[]const u8, add: bool, size: f32, r: f32, s: f32) void {
        const target: mouse.Target = .{ .profile = i };
        const active = i == self.selected and self.removing == null;
        const outer_w = size + 2 * r;
        var outer = ui.box(outer_w, outer_w + 56 * s, ui.none, 0);
        outer.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        outer.layout.childAlignment.x = c.CLAY_ALIGN_X_CENTER;
        outer.layout.childGap = @intFromFloat(12 * s);
        mouse.spot(&outer, target);
        ui.open(outer);
        defer ui.close();
        var border = ui.box(outer_w, outer_w, if (active) ui.accent else if (mouse.over(target)) ui.hover else ui.none, outer_w / 2);
        border.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        ui.open(border);
        var face = ui.box(size, size, ui.dim, size / 2);
        face.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        const image = if (path) |p| images.get(p) else null;
        if (image) |img| {
            face.backgroundColor = ui.none;
            face.image.imageData = img;
        }
        ui.open(face);
        if (add) {
            ui.icon(.add_profile, size * 0.4, ui.white);
        } else if (image == null) {
            // The first letter, while there is no picture.
            const n = std.unicode.utf8ByteSequenceLength(name[0]) catch 1;
            ui.text(name[0..@min(n, name.len)], size * 0.45, ui.white);
        }
        ui.close();
        ui.close();
        ui.text(fit(a, name, 20 * s, outer_w + 32 * s), 20 * s, if (active) ui.white else ui.grey);
    }

    fn layoutConfirm(self: *const Picker, a: std.mem.Allocator, name: []const u8, w: f32, h: f32, s: f32) void {
        const row_h = 44 * s;
        const pad = 12 * s;
        const p: u16 = @intFromFloat(pad);
        const inner = 400 * s;
        var shade = ui.box(w, h, .{ .r = 0, .g = 0, .b = 0, .a = 150 }, 0);
        shade.floating.attachTo = c.CLAY_ATTACH_TO_ROOT;
        shade.floating.zIndex = 5;
        shade.layout.childAlignment = .{ .x = c.CLAY_ALIGN_X_CENTER, .y = c.CLAY_ALIGN_Y_CENTER };
        mouse.spot(&shade, .outside);
        ui.open(shade);
        defer ui.close();
        var panel = ui.box(inner + 2 * pad, 40 * s + 2 * row_h + 2 * pad, ui.panel, 12 * s);
        mouse.spot(&panel, .panel);
        panel.layout.layoutDirection = c.CLAY_TOP_TO_BOTTOM;
        panel.layout.padding = .{ .left = p, .right = p, .top = p, .bottom = p };
        ui.open(panel);
        defer ui.close();
        var title = ui.box(inner, 40 * s, ui.none, 0);
        title.layout.childAlignment.y = c.CLAY_ALIGN_Y_CENTER;
        title.layout.padding.left = @intFromFloat(16 * s);
        ui.open(title);
        const heading = std.fmt.allocPrint(a, "Remove {s} from this device?", .{if (name.len > 0) name else "this profile"}) catch "Remove this profile?";
        ui.text(fit(a, heading, 18 * s, inner - 32 * s), 18 * s, ui.grey);
        ui.close();
        for ([_][]const u8{ "Remove profile", "Cancel" }, 0..) |label, i| {
            var row = ui.box(inner, row_h, if (i == self.confirm) ui.accent else if (mouse.over(.{ .entry = i })) ui.dim else ui.none, 8 * s);
            mouse.spot(&row, .{ .entry = i });
            row.layout.childAlignment.y = c.CLAY_ALIGN_Y_CENTER;
            row.layout.padding.left = @intFromFloat(16 * s);
            ui.open(row);
            ui.text(label, 20 * s, ui.white);
            ui.close();
        }
    }
};
