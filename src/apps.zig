// SPDX-License-Identifier: GPL-3.0-or-later
//! Other programs, such as a browser for YouTube, from a file with lines
//! `Name: command`, or `Name:` followed by indented `command:`, `image:`,
//! `keys:`, `mouse:`, `controller:` and `users:`. In the command, `{user}` and `{user_id}`
//! stand for the Jellyfin user in use. Clayfin does not start them itself: it hands the command to the
//! script around it (deploy/session.sh) and quits, so the program gets the
//! screen and the input. The script starts Clayfin again afterwards.
const std = @import("std");

pub const App = struct {
    name: []const u8,
    command: []const u8 = "",
    /// A PNG, relative to the apps file.
    image: ?[]const u8 = null,
    /// Keys that send another key while the app runs, as
    /// "KEY_SELECT=KEY_ENTER, KEY_BACK=none", with their Linux names.
    keys: []const u8 = "",
    /// Whether the app gets the mouse; null: as Clayfin (`--tv` is without).
    mouse: ?bool = null,
    /// Whether a game controller is a keyboard for the app.
    controller_keys: bool = false,
    /// The Jellyfin users that see it, as "alice, bob". Empty: everyone.
    users: []const u8 = "",
};

/// The Jellyfin user in use, for `users:` and the command.
pub const User = struct { name: []const u8, id: []const u8 };

/// Clayfin quits with this code when an app should run.
pub const exit_code = 10;

var list: []const App = &.{};
/// Where the command goes, from the script. Without it apps cannot run.
var handover: ?[]const u8 = null;

pub fn all() []const App {
    return if (handover != null) list else &.{};
}

/// The returned strings point into `text`.
fn parse(arena: std.mem.Allocator, text: []const u8) ![]const App {
    var apps: std.ArrayList(App) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var number: usize = 0;
    // Indented lines belong to the app above, unless it was broken.
    var open = false;
    while (lines.next()) |raw| {
        number += 1;
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const indented = raw[0] == ' ' or raw[0] == '\t';
        // The command may contain colons itself, as in a URL.
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse {
            std.log.warn("apps line {d}: missing ':'", .{number});
            if (!indented) open = false;
            continue;
        };
        const key = std.mem.trim(u8, line[0..colon], " \t");
        const value = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (indented) {
            if (!open) {
                std.log.warn("apps line {d}: indented, but no app above", .{number});
                continue;
            }
            const app = &apps.items[apps.items.len - 1];
            if (std.mem.eql(u8, key, "command")) {
                app.command = value;
            } else if (std.mem.eql(u8, key, "image")) {
                app.image = value;
            } else if (std.mem.eql(u8, key, "keys")) {
                app.keys = value;
            } else if (std.mem.eql(u8, key, "users")) {
                app.users = value;
            } else if (std.mem.eql(u8, key, "mouse")) {
                app.mouse = parseSwitch(value) orelse blk: {
                    std.log.warn("apps line {d}: mouse is on or off", .{number});
                    break :blk null;
                };
            } else if (std.mem.eql(u8, key, "controller")) {
                app.controller_keys = std.ascii.eqlIgnoreCase(value, "keys");
                if (!app.controller_keys and !std.ascii.eqlIgnoreCase(value, "app"))
                    std.log.warn("apps line {d}: controller is keys or app", .{number});
            } else std.log.warn("apps line {d}: unknown key", .{number});
            continue;
        }
        open = key.len > 0;
        if (!open) {
            std.log.warn("apps line {d}: name missing", .{number});
            continue;
        }
        try apps.append(arena, .{ .name = key, .command = value });
    }
    var n: usize = 0;
    for (apps.items) |app| {
        if (app.command.len == 0) {
            std.log.warn("app {s}: command missing", .{app.name});
            continue;
        }
        apps.items[n] = app;
        n += 1;
    }
    return apps.items[0..n];
}

/// on/off, also yes/no and true/false.
fn parseSwitch(value: []const u8) ?bool {
    const v = std.mem.trim(u8, value, " \t\"'");
    for ([_][]const u8{ "on", "yes", "true" }) |w| if (std.ascii.eqlIgnoreCase(v, w)) return true;
    for ([_][]const u8{ "off", "no", "false" }) |w| if (std.ascii.eqlIgnoreCase(v, w)) return false;
    return null;
}

/// A missing file means no apps.
pub fn load(io: std.Io, arena: std.mem.Allocator, path: []const u8, environ: *const std.process.Environ.Map) void {
    handover = environ.get("CLAYFIN_LAUNCH");
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(64 * 1024)) catch |err| {
        if (err != error.FileNotFound) std.log.warn("{s}: {t}", .{ path, err });
        return;
    };
    const parsed = parse(arena, text) catch |err| {
        std.log.warn("{s}: {t}", .{ path, err });
        return;
    };
    // Images are kept as "file:" paths, the key of a cover.
    const dir = std.fs.path.dirname(path) orelse ".";
    for (@constCast(parsed)) |*app| {
        const image = app.image orelse continue;
        const full = findImage(io, arena, dir, image) catch continue;
        app.image = std.fmt.allocPrint(arena, "{s}{s}", .{ file_prefix, full }) catch null;
    }
    list = parsed;
    if (list.len > 0 and handover == null) std.log.info("apps need deploy/session.sh, so they are hidden", .{});
}

/// Whether the user (by Jellyfin name, case ignored) sees the app.
pub fn visibleFor(index: usize, name: []const u8) bool {
    if (index >= list.len) return false;
    return forUser(list[index], name);
}

fn forUser(app: App, name: []const u8) bool {
    const users = std.mem.trim(u8, app.users, " \t[]");
    if (users.len == 0) return true;
    var names = std.mem.splitScalar(u8, users, ',');
    while (names.next()) |raw| {
        if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, raw, " \t\"'"), name)) return true;
    }
    return false;
}

/// Covers with this prefix are read from disk instead of the server.
pub const file_prefix = "file:";

/// The cover of an app, if it has one.
pub fn cover(index: usize) ?[]const u8 {
    return if (index < list.len) list[index].image else null;
}

/// Where images are looked for when they are not next to the apps file, as in
/// /etc/clayfin: the folder in the repository, for tests on the desktop.
const image_dir = "images";

/// The image next to the apps file, else in `image_dir`. If neither has it,
/// the first, so the warning names the expected place.
fn findImage(io: std.Io, arena: std.mem.Allocator, dir: []const u8, image: []const u8) ![]const u8 {
    if (std.fs.path.isAbsolute(image)) return image;
    const beside = try std.fs.path.join(arena, &.{ dir, image });
    const cwd = std.Io.Dir.cwd();
    if (cwd.access(io, beside, .{})) return beside else |_| {}
    const fallback = try std.fs.path.join(arena, &.{ image_dir, image });
    if (cwd.access(io, fallback, .{})) return fallback else |_| {}
    std.log.warn("app image {s}: not found next to the apps file or in {s}/", .{ image, image_dir });
    return beside;
}

pub const LinuxCode = *const fn (name: []const u8) ?u32;

/// Hands the command over. Afterwards Clayfin has to quit with `exit_code`.
/// `mouse`: whether Clayfin uses the mouse, for apps that do not say.
pub fn launch(io: std.Io, index: usize, mouse: bool, linux_code: LinuxCode, user: User) !void {
    const path = handover orelse return error.NoHandover;
    if (index >= list.len) return error.NoSuchApp;
    var buf: [8192]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try handoverText(&w, list[index], mouse, linux_code, user);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = w.buffered() });
}

/// Four lines: the command; the keys the app remaps as "code=code" pairs,
/// for the key proxy (keyproxy.zig), 0 is no key; "mouse on" or "mouse off";
/// "controller keys" or "controller app".
/// The script only knows codes: Linux's key names are in a header it may not
/// have.
fn handoverText(w: *std.Io.Writer, app: App, mouse: bool, linux_code: LinuxCode, user: User) !void {
    try writeCommand(w, app.command, user);
    try w.writeByte('\n');
    try writeKeys(w, app, linux_code);
    try w.print("\nmouse {s}\n", .{if (app.mouse orelse mouse) "on" else "off"});
    try w.print("controller {s}\n", .{if (app.controller_keys) "keys" else "app"});
}

/// With `{user}` as a name that is safe in the shell and in paths, and
/// `{user_id}` (hexadecimal) as it is.
fn writeCommand(w: *std.Io.Writer, command: []const u8, user: User) !void {
    var rest = command;
    while (std.mem.indexOfScalar(u8, rest, '{')) |at| {
        try w.writeAll(rest[0..at]);
        rest = rest[at..];
        if (std.mem.startsWith(u8, rest, "{user}")) {
            try writeSafeName(w, if (user.name.len > 0) user.name else user.id);
            rest = rest["{user}".len..];
        } else if (std.mem.startsWith(u8, rest, "{user_id}")) {
            try writeSafeName(w, user.id);
            rest = rest["{user_id}".len..];
        } else {
            try w.writeByte('{');
            rest = rest[1..];
        }
    }
    try w.writeAll(rest);
}

/// Lower-case letters, digits, `-` and `_`; any other character becomes `_`.
fn writeSafeName(w: *std.Io.Writer, name: []const u8) !void {
    if (name.len == 0) return w.writeAll("_");
    for (name) |byte| {
        // One `_` for a character of several bytes.
        if (byte & 0xc0 == 0x80) continue;
        const safe = std.ascii.isAlphanumeric(byte) or byte == '-' or byte == '_';
        try w.writeByte(if (safe) std.ascii.toLower(byte) else '_');
    }
}

fn writeKeys(w: *std.Io.Writer, app: App, linux_code: LinuxCode) !void {
    const list_text = std.mem.trim(u8, app.keys, " \t[]");
    if (list_text.len == 0) return;
    var first = true;
    var entries = std.mem.splitScalar(u8, list_text, ',');
    while (entries.next()) |raw| {
        const entry = std.mem.trim(u8, raw, " \t");
        if (entry.len == 0) continue;
        const eq = std.mem.indexOfScalar(u8, entry, '=') orelse {
            std.log.warn("app {s}: keys: '{s}' needs the form KEY_A=KEY_B", .{ app.name, entry });
            continue;
        };
        const from_name = std.mem.trim(u8, entry[0..eq], " \t");
        const to_name = std.mem.trim(u8, entry[eq + 1 ..], " \t");
        const from = linux_code(from_name) orelse {
            std.log.warn("app {s}: keys: unknown key '{s}'", .{ app.name, from_name });
            continue;
        };
        const to = if (std.mem.eql(u8, to_name, "none")) 0 else linux_code(to_name) orelse {
            std.log.warn("app {s}: keys: unknown key '{s}'", .{ app.name, to_name });
            continue;
        };
        if (!first) try w.writeByte(' ');
        first = false;
        try w.print("{d}={d}", .{ from, to });
    }
}

test parse {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const apps = try parse(arena.allocator(),
        \\# comment
        \\YouTube: cage -- chrome --kiosk https://www.youtube.com/tv
        \\
        \\broken line
        \\Radio :  mpv http://radio.example:8000/
        \\Tube:
        \\  image: tube.png
        \\  keys: KEY_SELECT=KEY_ENTER
        \\  mouse: On
        \\  controller: keys
        \\  users: Alice, bob
        \\  command: chrome https://tube.example/
        \\No command:
        \\  image: x.png
    );
    try std.testing.expectEqual(3, apps.len);
    try std.testing.expectEqualStrings("YouTube", apps[0].name);
    try std.testing.expectEqualStrings("cage -- chrome --kiosk https://www.youtube.com/tv", apps[0].command);
    try std.testing.expectEqualStrings("Radio", apps[1].name);
    try std.testing.expectEqualStrings("mpv http://radio.example:8000/", apps[1].command);
    try std.testing.expectEqual(null, apps[1].image);
    try std.testing.expectEqualStrings("Tube", apps[2].name);
    try std.testing.expectEqualStrings("chrome https://tube.example/", apps[2].command);
    try std.testing.expectEqualStrings("tube.png", apps[2].image.?);
    try std.testing.expectEqualStrings("KEY_SELECT=KEY_ENTER", apps[2].keys);
    try std.testing.expectEqualStrings("", apps[0].keys);
    try std.testing.expectEqual(true, apps[2].mouse);
    try std.testing.expectEqual(null, apps[0].mouse);
    try std.testing.expect(apps[2].controller_keys and !apps[0].controller_keys);
    try std.testing.expect(forUser(apps[0], "anyone"));
    try std.testing.expect(forUser(apps[2], "alice") and forUser(apps[2], "Bob") and !forUser(apps[2], "kid"));
}

test writeCommand {
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try writeCommand(&w, "chrome --user-data-dir=$HOME/c/{user} ${HOME} {user_id} {x", .{ .name = "Jürgen Ö'Neil", .id = "ab12" });
    try std.testing.expectEqualStrings("chrome --user-data-dir=$HOME/c/j_rgen___neil ${HOME} ab12 {x", w.buffered());
    w = .fixed(&buf);
    try writeCommand(&w, "{user}", .{ .name = "", .id = "ab12" });
    try std.testing.expectEqualStrings("ab12", w.buffered());
}

const test_user: User = .{ .name = "t", .id = "1" };

fn testCode(name: []const u8) ?u32 {
    if (std.mem.eql(u8, name, "KEY_SELECT")) return 353;
    if (std.mem.eql(u8, name, "KEY_BACK")) return 158;
    if (std.mem.eql(u8, name, "KEY_ENTER")) return 28;
    return null;
}

test handoverText {
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try handoverText(&w, .{ .name = "A", .command = "cage -- x" }, false, testCode, test_user);
    try std.testing.expectEqualStrings("cage -- x\n\nmouse off\ncontroller app\n", w.buffered());

    w = .fixed(&buf);
    try handoverText(&w, .{ .name = "A", .command = "cage -- x", .mouse = false }, true, testCode, test_user);
    try std.testing.expectEqualStrings("cage -- x\n\nmouse off\ncontroller app\n", w.buffered());

    w = .fixed(&buf);
    try handoverText(&w, .{
        .name = "A",
        .command = "cage -- x",
        .keys = "[KEY_SELECT = KEY_ENTER, KEY_NOPE=KEY_ENTER, KEY_BACK, KEY_BACK=none, KEY_SELECT=Return,]",
        .mouse = true,
        .controller_keys = true,
    }, false, testCode, test_user);
    try std.testing.expectEqualStrings("cage -- x\n353=28 158=0\nmouse on\ncontroller keys\n", w.buffered());
}
