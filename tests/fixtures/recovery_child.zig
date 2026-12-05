const std = @import("std");
const application = @import("application");
const adapters = @import("adapters");

var crash_at: adapters.RecoveryCheckpoint = undefined;
var writes: usize = 0;

fn checkpoint(stage: adapters.RecoveryCheckpoint) !void {
    if (stage != crash_at) return;
    if (stage == .write) {
        writes += 1;
        if (writes != 2) return;
    }
    try std.posix.kill(std.c.getpid(), .KILL);
    unreachable;
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 4) return error.ExpectedWorkspaceStoreAndCrashStage;
    var resources: adapters.LocalResources = .{ .io = init.io };
    var files: adapters.LocalFiles = .{ .io = init.io };
    var app = application.Workspace.init(init.gpa, resources.port());
    app.files = files.port();
    try app.open(args[1], args[1], null);
    const id = try app.openFile("main.zig");
    var store = try adapters.LocalRecovery.open(init.io, args[2], application.recovery.format.max_record, false);
    var recovery = application.recovery.Recovery.init(init.gpa, &app.session, store.port(), @splat(0x42));
    try app.session.edit(id, &.{.{ .start = 0, .end = 4, .inserted = "first" }});
    try recovery.tick(.{ .ns = 0 });
    try recovery.tick(.{ .ns = application.recovery.cadence_ns });
    while (recovery.job != null) try recovery.tick(.{ .ns = application.recovery.cadence_ns });

    crash_at = std.meta.stringToEnum(adapters.RecoveryCheckpoint, args[3]) orelse return error.InvalidCrashStage;
    store.checkpoint = checkpoint;
    try app.session.edit(id, &.{.{ .start = 0, .end = 5, .inserted = "second" ++ "x" ** 4096 }});
    try recovery.tick(.{ .ns = 2 * application.recovery.cadence_ns });
    while (recovery.job != null) try recovery.tick(.{ .ns = 2 * application.recovery.cadence_ns });
    return error.ExpectedTermination;
}
