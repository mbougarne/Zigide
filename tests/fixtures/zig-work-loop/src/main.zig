const std = @import("std");
const fixture = @import("fixture_options");
const greeting = @import("greeting.zig");

pub fn main(init: std.process.Init) !void {
    if (fixture.fail_build) @compileError("ZIT-107 intentional work-loop fixture failure");
    var buffer: [256]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buffer);
    try stdout.interface.print("{s}\n", .{greeting.welcome(.arabic)});
    try stdout.interface.flush();
}

test "the sample preserves the Arabic greeting byte for byte" {
    try std.testing.expectEqualStrings("أهلًا من Zig ١٢٣", greeting.welcome(.arabic));
    try std.testing.expectEqualStrings("Hello from Zig 123", greeting.welcome(.english));
}
