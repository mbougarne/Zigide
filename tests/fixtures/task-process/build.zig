const std = @import("std");

pub fn build(b: *std.Build) void {
    const exe = b.addExecutable(.{
        .name = "task-device-fixture",
        .root_module = b.createModule(.{
            .root_source_file = b.path("child.zig"),
            .target = b.standardTargetOptions(.{}),
            .optimize = .ReleaseSafe,
            .link_libc = true,
        }),
    });
    const task = b.addRunArtifact(exe);
    task.stdio = .inherit;
    task.setCwd(b.path("."));
    b.getInstallStep().dependOn(&task.step);
}
