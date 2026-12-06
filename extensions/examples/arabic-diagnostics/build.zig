const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const sdk = b.dependency("zigide_extension_sdk", .{ .target = target, .optimize = optimize });
    const module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    module.addImport("zigide_extension_sdk", sdk.module("zigide_extension_sdk"));
    const exe = b.addExecutable(.{ .name = "zigide-arabic-diagnostics", .root_module = module });
    b.installArtifact(exe);
    b.installFile("zigide-extension.json", "zigide-extension.json");
}
