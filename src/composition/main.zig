//! Executable composition root: selects adapters and owns their lifetimes.
const std = @import("std");
const application = @import("application");
const adapters = @import("adapters");
const config_cli = @import("config_cli.zig");
const recovery_startup = @import("recovery_startup.zig");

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
    if (args.len > 1 and std.mem.eql(u8, args[1], "zigide.recovery.list")) {
        if (args.len != 2) return error.UnexpectedArgument;
        var catalogue = try recovery_startup.discover(init);
        defer if (catalogue) |*records| records.deinit();
        try recovery_startup.print(init.io, if (catalogue) |*records| records else null);
    } else {
        var catalogue = recovery_startup.discover(init) catch blk: {
            _ = context.logger.emit(.warning, .workspace, .operation_failed, @enumFromInt(0), null);
            break :blk null;
        };
        defer if (catalogue) |*records| records.deinit();
        if (args.len > 1) try config_cli.run(init, &context, args[1..]);
    }
    try context.shutdown(.{ .ns = clock.clock().monotonic().ns + std.time.ns_per_s });
}
