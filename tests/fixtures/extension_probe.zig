//! A native executable fixture whose only effect would expose a launch.
const std = @import("std");

pub fn main(init: std.process.Init) !void {
    try std.Io.Dir.cwd().writeFile(init.io, .{
        .sub_path = "zigide-extension-probe-launched",
        .data = "The discovery fixture executed unexpectedly.\n",
    });
}
