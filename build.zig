const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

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

    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "c", .module = tc.createModule() }},
    });
    mod.addIncludePath(b.path("vendor"));
    mod.addCSourceFile(.{ .file = b.path("src/clay.c"), .flags = &.{"-O2"} });
    mod.linkSystemLibrary("SDL3", .{});
    mod.linkSystemLibrary("mpv", .{});
    mod.linkSystemLibrary("GLESv2", .{});
    mod.linkSystemLibrary("freetype2", .{});
    mod.linkSystemLibrary("fontconfig", .{});

    const exe = b.addExecutable(.{ .name = "tv", .root_module = mod });
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    if (b.args) |args| run.addArgs(args);
    b.step("run", "Run the app").dependOn(&run.step);
}
