//! Opt-in round trip through the production client and the pinned real ZLS.
const std = @import("std");
const Client = @import("adapters").LspClient;
const options = @import("spike_options");

pub fn main(init: std.process.Init) !void {
    const a = init.gpa;
    const io = init.io;
    const cwd = std.Io.Dir.cwd();
    var random: [16]u8 = undefined;
    io.random(&random);
    const name = ".zig-cache/zls-lifecycle-" ++ std.fmt.bytesToHex(random, .lower);
    var workspace = try cwd.createDirPathOpen(io, name, .{});
    defer cwd.deleteTree(io, name) catch {};
    defer workspace.close(io);
    try workspace.createDir(io, "src", .default_dir);
    var source: []const u8 = undefined;
    const fixture = try cwd.openDir(io, "tests/fixtures/zig-work-loop", .{});
    defer fixture.close(io);
    var file_arena = std.heap.ArenaAllocator.init(a);
    defer file_arena.deinit();
    for ([_][]const u8{ "build.zig", "src/main.zig", "src/greeting.zig", "src/نص.zig" }) |path| {
        const bytes = try fixture.readFileAlloc(io, path, file_arena.allocator(), .limited(16384));
        try workspace.writeFile(io, .{ .sub_path = path, .data = bytes });
        if (std.mem.eql(u8, path, "src/نص.zig")) source = bytes;
    }
    const root = try cwd.realPathFileAlloc(io, name, a);
    defer a.free(root);
    const filename = try std.fs.path.join(a, &.{ root, "src", "نص.zig" });
    defer a.free(filename);
    const changed = try std.mem.concat(a, u8, &.{ source, "\npub const lifecycle_probe = \"تزامن\";\n" });
    defer a.free(changed);

    const config: Client.Options = .{
        .root = root,
        .configured = if (std.mem.eql(u8, options.zls, "zls")) null else options.zls,
        .path = init.environ_map.get("PATH") orelse "",
        .zig = options.zig,
        .home = root,
    };
    var client = Client.init(a, io);
    defer client.deinit();
    try client.start(config);
    try waitPhase(&client, .ready);
    if (client.pipe == null or client.version == null or client.canProbe(1) or client.counters.opened != 0)
        return error.InvalidStartupState;

    try client.sync(.{ .id = 1, .path = filename, .version = 1, .saved = 1, .bytes = source });
    try client.checkSymbols(1);
    const original = try waitSymbols(&client);
    if (original == 0) return error.MissingArabicFixtureSymbols;
    try client.sync(.{ .id = 1, .path = filename, .version = 2, .saved = 1, .bytes = changed });
    try client.checkSymbols(1);
    const updated = try waitSymbols(&client);
    if (updated != original + 1) return error.UnsavedArabicChangeNotObserved;

    try workspace.writeFile(io, .{ .sub_path = "src/نص.zig", .data = changed });
    try client.sync(.{ .id = 1, .path = filename, .version = 2, .saved = 2, .bytes = changed, .saved_bytes = changed });
    try client.checkSymbols(1);
    client.cancelProbe();
    client.tick();
    if (client.outcome != .cancelled or client.pending_probe != null or client.requests.count() != 0)
        return error.LanguageRequestNotCancelled;
    try client.checkSymbols(1);
    if (try waitSymbols(&client) != updated) return error.CancelledRequestDisplacedCurrentResult;
    try waitForProbeDeadline(&client);
    try client.endSync(&.{});
    if (client.canProbe(1) or client.counters.closed != 1) return error.ClosedDocumentStillTracked;
    client.stop();
    try waitPhase(&client, .stopped);
    if (client.pipe != null or client.requests.count() != 0 or client.counters.opened != 1 or client.counters.changed != 1 or client.counters.saved != 1 or client.counters.cancelled != 2)
        return error.UncleanLifecycleShutdown;

    try client.start(config);
    try waitPhase(&client, .ready);
    const old_pid = client.pipe.?.child.id.?;
    try std.posix.kill(old_pid, .KILL);
    try waitPhase(&client, .restart_wait);
    try waitPhase(&client, .ready);
    const new_pid = client.pipe.?.child.id.?;
    if (new_pid == old_pid) return error.ServerWasNotRestarted;
    try std.posix.kill(new_pid, .KILL);
    try waitPhase(&client, .failed);
    if (client.pipe != null or client.requests.count() != 0 or client.restart_allowed)
        return error.UnboundedCrashRestart;
    std.debug.print("ZLS lifecycle PASS: Arabic didOpen/didChange/didSave/didClose; symbols {d} to {d}; cancellation; timeout; clean shutdown; one restart\n", .{ original, updated });
}

fn waitForProbeDeadline(client: *Client) !void {
    const pid = client.pipe.?.child.id.?;
    try std.posix.kill(pid, .STOP);
    defer if (client.pipe) |pipe| {
        if (pipe.child.id == pid) std.posix.kill(pid, .CONT) catch {};
    };
    try client.checkSymbols(1);
    const until = std.Io.Clock.awake.now(client.io).nanoseconds + 7 * std.time.ns_per_s;
    while (std.Io.Clock.awake.now(client.io).nanoseconds < until) {
        client.tick();
        if (client.outcome == .timed_out and client.requests.count() == 0) return;
        if (client.phase != .ready) return client.failure orelse error.UnexpectedServerStateDuringTimeout;
        try std.Io.sleep(client.io, .fromMilliseconds(5), .awake);
    }
    return error.LanguageRequestDidNotTimeOut;
}

fn waitPhase(client: *Client, target: Client.Phase) !void {
    const until = std.Io.Clock.awake.now(client.io).nanoseconds + 10 * std.time.ns_per_s;
    while (std.Io.Clock.awake.now(client.io).nanoseconds < until) {
        client.tick();
        if (client.phase == target) return;
        if (client.failure) |err| if (client.phase == .failed) return err;
        try std.Io.sleep(client.io, .fromMilliseconds(5), .awake);
    }
    return error.FixtureDeadlineExceeded;
}

fn waitSymbols(client: *Client) !usize {
    const until = std.Io.Clock.awake.now(client.io).nanoseconds + 8 * std.time.ns_per_s;
    while (std.Io.Clock.awake.now(client.io).nanoseconds < until) {
        client.tick();
        if (client.phase == .failed or client.phase == .restart_wait) return client.failure orelse error.SymbolRequestLost;
        switch (client.outcome) {
            .pending => {},
            .symbols => |count| return count,
            .invalid_response => return error.InvalidSymbolResult,
            .server_error => return error.SymbolRequestFailed,
            else => return error.SymbolRequestLost,
        }
        try std.Io.sleep(client.io, .fromMilliseconds(5), .awake);
    }
    return error.FixtureDeadlineExceeded;
}
