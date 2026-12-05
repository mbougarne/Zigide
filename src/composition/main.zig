//! Executable composition root: selects adapters and owns their lifetimes.
const std = @import("std");
const application = @import("application");
const adapters = @import("adapters");
const config_cli = @import("config_cli.zig");

pub fn main(init: std.process.Init) !void {
    const clock: adapters.SystemClock = .{ .io = init.io };
    var log: adapters.DiscardLog = .{};
    var context = application.Context.init(init.gpa, .{
        .clock = clock.clock(),
        .log_sink = log.sink(),
    });
    defer context.deinit();
    try context.start(&.{});
    errdefer context.shutdown(.{ .ns = clock.clock().monotonic().ns + std.time.ns_per_s }) catch {};
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len > 1) try config_cli.run(init, &context, args[1..]);
    try context.shutdown(.{ .ns = clock.clock().monotonic().ns + std.time.ns_per_s });
}
