const std = @import("std");

pub fn build(b: *std.Build) void {
    const options = b.addOptions();
    options.addOption(bool, "fail_build", b.option(bool, "fail-build", "Emit the intentional fixture diagnostic") orelse false);
    const source = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
    });
    source.addOptions("fixture_options", options);

    const exe = b.addExecutable(.{ .name = "work-loop-sample", .root_module = source });
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    b.step("run", "Print the fixture greeting").dependOn(&run.step);
    const tests = b.addRunArtifact(b.addTest(.{ .root_module = source }));
    b.step("test", "Test the sample project").dependOn(&tests.step);
}
