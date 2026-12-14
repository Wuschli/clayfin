//! Other programs, such as a browser for YouTube, from a file with lines
//! `Name: command`, or `Name:` followed by indented `command:` and `image:`. Clayfin does not start them itself: it hands the command to the
//! script around it (deploy/session.sh) and quits, so the program gets the
//! screen and the input. The script starts Clayfin again afterwards.
const std = @import("std");

pub const App = struct {
    name: []const u8,
    command: []const u8 = "",
    /// A PNG, relative to the apps file.
    image: ?[]const u8 = null,
};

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

/// Hands the command over. Afterwards Clayfin has to quit with `exit_code`.
pub fn launch(io: std.Io, index: usize) !void {
    const path = handover orelse return error.NoHandover;
    if (index >= list.len) return error.NoSuchApp;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = list[index].command });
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
}
