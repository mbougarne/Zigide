const std = @import("std");
const sdk = @import("zigide_extension_sdk");

const id = "example.hello";

pub fn main(init: std.process.Init) !void {
    try sdk.serve(init, .{
        .identity = .{ .id = id, .version = "0.1.0" },
        .declared = &.{ "commands:execute", "notifications:show" },
        .required = &.{ "commands:execute", "notifications:show" },
        .commands = &.{.{ .id = id ++ ".sayHello", .run = sayHello }},
    });
}

fn sayHello(context: *sdk.Context, _: ?sdk.Document) !void {
    try context.notify(.information, "Hello from the Zig extension SDK.");
}
