const std = @import("std");
const application = @import("application");
const adapters = @import("adapters");
const UserData = @import("user_data.zig");
const recovery = application.recovery;

pub fn discover(init: std.process.Init) !?recovery.Catalogue {
    // No Windows profile location or private-directory check yet (ADR-0006).
    if (@import("builtin").os.tag == .windows) return null;
    const allocator = init.arena.allocator();
    const profile = (try UserData.resolve(allocator, init.environ_map.get("HOME"))) orelse return null;
    const path = try profile.path(allocator, .recovery);
    var store = adapters.LocalRecovery.open(init.io, path, recovery.format.max_record, false) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer store.close();
    return try recovery.discover(store.port(), init.gpa);
}

pub fn print(io: std.Io, catalogue: ?*const recovery.Catalogue) !void {
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &buffer);
    const writer = &stdout.interface;
    if (catalogue) |records| {
        for (records.entries) |entry| switch (entry) {
            .available => |available| try writer.print("{s}/{d} version {d} {f}\n", .{
                std.fmt.bytesToHex(available.key.session, .lower),
                available.key.document,
                available.version,
                std.zig.fmtString(available.resource),
            }),
            .corrupt => |corrupt| try writer.print("{s}/{d} {s}\n", .{
                std.fmt.bytesToHex(corrupt.key.session, .lower),
                corrupt.key.document,
                @errorName(corrupt.cause),
            }),
            .staging => |staging| try writer.print("{s}/{d} unpublished staging file\n", .{
                std.fmt.bytesToHex(staging.key.session, .lower),
                staging.key.document,
            }),
        };
        if (records.truncated) try writer.writeAll("Recovery listing reached its entry limit.\n");
        if (records.entries.len != 0) return writer.flush();
    }
    try writer.writeAll("No recovery snapshots found.\n");
    try writer.flush();
}
