const std = @import("std");
const builtin = @import("builtin");
const zon = @import("build.zig.zon");

// Zig changes from version to version; Clayfin is written for 0.16.
comptime {
    const v = builtin.zig_version;
    if (v.major != 0 or v.minor != 16)
        @compileError(std.fmt.comptimePrint("Clayfin needs Zig 0.16.x, this is {d}.{d}.{d}", .{ v.major, v.minor, v.patch }));
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const mpv_lib = useOwnMpv(b);

    const tc = b.addTranslateC(.{
        .root_source_file = b.path("src/c.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    tc.addIncludePath(b.path("vendor"));
    tc.linkSystemLibrary("sdl3", .{});
    tc.linkSystemLibrary("mpv", .{});
    tc.linkSystemLibrary("freetype2", .{});
    tc.linkSystemLibrary("fontconfig", .{});
    tc.linkSystemLibrary("libjpeg", .{});

    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "c", .module = tc.createModule() }},
    });
    mod.addIncludePath(b.path("vendor"));
    // The version of build.zig.zon, for --version and the Jellyfin client header.
    const options = b.addOptions();
    options.addOption([]const u8, "version", zon.version);
    mod.addImport("build_options", options.createModule());
    // The default icon font, built in (text.zig).
    mod.addAnonymousImport("lucide.ttf", .{ .root_source_file = b.path("vendor/lucide/lucide.ttf") });
    mod.addAnonymousImport("lucide-codepoints.txt", .{ .root_source_file = b.path("vendor/lucide/codepoints.txt") });
    mod.addCSourceFile(.{ .file = b.path("src/clay.c"), .flags = &.{"-O2"} });
    mod.addCSourceFile(.{ .file = b.path("src/jpeg.c"), .flags = &.{"-O2"} });
    mod.linkSystemLibrary("SDL3", .{});
    mod.linkSystemLibrary("mpv", .{});
    mod.linkSystemLibrary("GLESv2", .{});
    mod.linkSystemLibrary("freetype2", .{});
    mod.linkSystemLibrary("fontconfig", .{});
    mod.linkSystemLibrary("libjpeg", .{});

    const exe = b.addExecutable(.{ .name = "clayfin", .root_module = mod });
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    if (mpv_lib) |lib| run.setEnvironmentVariable("LD_LIBRARY_PATH", lib);
    if (b.args) |args| run.addArgs(args);
    b.step("run", "Run the app").dependOn(&run.step);

    // The unit tests of the files main.zig names in its test block.
    const tests = b.addTest(.{ .root_module = mod });
    const run_tests = b.addRunArtifact(tests);
    if (mpv_lib) |lib| run_tests.setEnvironmentVariable("LD_LIBRARY_PATH", lib);
    b.step("test", "Run the unit tests").dependOn(&run_tests.step);
}

/// Builds against the libmpv of build-mpv.sh in mpv-next/, if it is there: the
/// one of the system lacks the gpu-next render API. An existing
/// PKG_CONFIG_PATH is kept behind it. Returns its library directory.
fn useOwnMpv(b: *std.Build) ?[]const u8 {
    b.build_root.handle.access(b.graph.io, "mpv-next/lib/pkgconfig/mpv.pc", .{}) catch return null;
    const lib = b.pathFromRoot("mpv-next/lib");
    const own = b.pathJoin(&.{ lib, "pkgconfig" });
    const env = &b.graph.environ_map;
    const path = if (env.get("PKG_CONFIG_PATH")) |old|
        if (std.mem.indexOf(u8, old, own) != null) old else b.fmt("{s}:{s}", .{ own, old })
    else
        own;
    env.put("PKG_CONFIG_PATH", path) catch @panic("OOM");
    return lib;
}
