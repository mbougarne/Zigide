const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const sdk = b.addModule("zigide_extension_sdk", .{
        .root_source_file = b.path("src/sdk.zig"),
        .target = target,
        .optimize = optimize,
    });
    const framing = b.addModule("framing", .{
        .root_source_file = b.path("src/framing.zig"),
        .target = target,
        .optimize = optimize,
    });
    sdk.addImport("framing", framing);
    const test_step = b.step("test", "Run the SDK and framed transport tests");
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = sdk })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = framing })).step);
}
