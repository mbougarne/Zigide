const std = @import("std");
const application = @import("application");
const adapters = @import("adapters");
const foundation = @import("foundation");
const ports = @import("ports");
const workspace = @import("workspace");
const recovery = application.recovery;
const a = std.testing.allocator;
const io = std.testing.io;
const expect = std.testing.expect;
const eq = std.testing.expectEqual;

const Fixture = struct {
    temp: std.testing.TmpDir,
    root: []u8,
    work_path: []u8,
    file_path: []u8,
    store_path: []u8,
    local: adapters.LocalRecovery,
    resources: adapters.LocalResources,
    files: adapters.LocalFiles,
    app: application.Workspace,
    snapshots: recovery.Recovery,
    clock: foundation.clock.ManualClock,

    fn init(self: *Fixture) !void {
        self.temp = std.testing.tmpDir(.{ .iterate = true });
        errdefer self.temp.cleanup();
        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        self.root = try a.dupe(u8, buffer[0..try self.temp.dir.realPath(io, &buffer)]);
        errdefer a.free(self.root);
        self.work_path = try std.fs.path.join(a, &.{ self.root, "work" });
        errdefer a.free(self.work_path);
        self.file_path = try std.fs.path.join(a, &.{ self.work_path, "main.zig" });
        errdefer a.free(self.file_path);
        self.store_path = try std.fs.path.join(a, &.{ self.root, "recovery" });
        errdefer a.free(self.store_path);
        try self.temp.dir.createDir(io, "work", .default_dir);
        try self.writeDisk("base");
        self.local = try adapters.LocalRecovery.open(io, self.store_path, recovery.format.max_record, true);
        errdefer self.local.close();
        self.resources = .{ .io = io };
        self.files = .{ .io = io };
        self.clock = .{};
        self.app = application.Workspace.init(a, self.resources.port());
        errdefer self.app.deinit();
        self.app.files = self.files.port();
        try self.app.open(self.root, self.work_path, null);
        self.snapshots = recovery.Recovery.init(a, &self.app.session, self.local.port(), @splat(0x41));
        self.app.recovery = &self.snapshots;
    }

    fn deinit(self: *Fixture) void {
        self.app.close(.{ .context = self, .decide = discard }) catch unreachable;
        self.snapshots.deinit();
        self.app.deinit();
        self.local.close();
        a.free(self.root);
        a.free(self.work_path);
        a.free(self.file_path);
        a.free(self.store_path);
        self.temp.cleanup();
    }

    fn writeDisk(self: *Fixture, bytes: []const u8) !void {
        try self.temp.dir.writeFile(io, .{ .sub_path = "work/main.zig", .data = bytes });
    }

    fn expectedDisk(self: *Fixture, bytes: []const u8) !void {
        const actual = try self.temp.dir.readFileAlloc(io, "work/main.zig", a, .limited(8192));
        defer a.free(actual);
        try std.testing.expectEqualStrings(bytes, actual);
    }

    fn discard(_: *anyopaque, _: workspace.lifecycle.Prompt) !workspace.lifecycle.Decision {
        return .discard;
    }

    fn advance(self: *Fixture, ns: u64) !void {
        try self.clock.advance(ns);
        try self.snapshots.tick(self.clock.monotonic_time);
    }

    fn drain(self: *Fixture) !void {
        for (0..3000) |_| {
            if (self.snapshots.job == null) return;
            try io.sleep(.fromMilliseconds(1), .awake);
            try self.snapshots.tick(self.clock.monotonic_time);
        }
        return error.RecoveryWorkerTimedOut;
    }

    fn get(self: *Fixture, session: [16]u8, id: workspace.DocumentId) !ports.FileData {
        const store = self.local.port();
        return store.read(store.context, a, .{ .session = session, .document = @intFromEnum(id) });
    }
};

test "ZIT-079 coalesces edits on cadence, flushes on focus loss and rejects work after close" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const id = try f.app.openFile("main.zig");
    try f.app.session.edit(id, &.{.{ .start = 0, .end = 4, .inserted = "one" }});
    try f.advance(0);
    try f.advance(recovery.cadence_ns - 1);
    try std.testing.expectError(error.FileNotFound, f.get(f.snapshots.instance, id));
    try f.app.session.edit(id, &.{.{ .start = 0, .end = 3, .inserted = "two" }});
    try f.advance(1);
    try f.drain();
    var disk = try f.get(f.snapshots.instance, id);
    defer disk.deinit();
    var record = try recovery.format.decode(a, disk.bytes);
    defer record.deinit();
    try std.testing.expectEqualStrings("two", record.bytes);
    try eq(@as(u64, 2), record.manifest.value.document_version);

    try f.app.session.edit(id, &.{.{ .start = 0, .end = 3, .inserted = "focus" }});
    try f.snapshots.focusLost(f.clock.monotonic_time);
    try f.drain();
    var focused = try f.get(f.snapshots.instance, id);
    defer focused.deinit();
    var focused_record = try recovery.format.decode(a, focused.bytes);
    defer focused_record.deinit();
    try std.testing.expectEqualStrings("focus", focused_record.bytes);

    try f.app.session.edit(id, &.{.{ .start = 0, .end = 5, .inserted = "closing" }});
    try f.snapshots.focusLost(f.clock.monotonic_time);
    try f.app.closeDocument(id, .{ .context = &f, .decide = Fixture.discard });
    try f.drain();
    try std.testing.expectError(error.FileNotFound, f.get(f.snapshots.instance, id));
    try f.expectedDisk("base");
}

test "ZIT-082 successful document save removes the matching recovery record and cancels pending work" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const id = try f.app.openFile("main.zig");
    try f.app.session.edit(id, &.{.{ .start = 0, .end = 4, .inserted = "saved" }});
    try f.snapshots.focusLost(f.clock.monotonic_time);
    try f.drain();
    var previous = try f.get(f.snapshots.instance, id);
    defer previous.deinit();

    try f.app.session.edit(id, &.{.{ .start = 5, .end = 5, .inserted = " again" }});
    try f.snapshots.focusLost(f.clock.monotonic_time);
    try f.app.saveFile(id, null);
    try f.drain();
    try f.expectedDisk("saved again");
    try expect(!(try f.app.session.view(id)).dirty);
    try std.testing.expectError(error.FileNotFound, f.get(f.snapshots.instance, id));
}

test "ZIT-080 discovery isolates corrupt siblings and uncommitted staging data" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const id = try f.app.openFile("main.zig");
    try f.app.session.edit(id, &.{.{ .start = 0, .end = 4, .inserted = "valid" }});
    try f.snapshots.focusLost(f.clock.monotonic_time);
    try f.drain();
    const store = f.local.port();
    const wrong: ports.RecoveryId = .{ .session = @splat(0x42), .document = 1 };
    const pending = try store.stage(store.context, wrong, "{\"version\":61}\n");
    _ = try store.publish(store.context, pending);
    const orphan = try store.stage(store.context, wrong, "incomplete");
    try f.temp.dir.deleteFile(io, "work/main.zig");
    var catalogue = try recovery.discover(store, a);
    defer catalogue.deinit();
    try eq(@as(usize, 3), catalogue.entries.len);
    var good: usize = 0;
    var bad: usize = 0;
    var staging: usize = 0;
    for (catalogue.entries) |entry| switch (entry) {
        .available => |item| {
            try eq(@intFromEnum(id), item.key.document);
            good += 1;
        },
        .corrupt => |item| {
            try eq(error.UnsupportedVersion, item.cause);
            bad += 1;
        },
        .staging => |item| {
            try eq(orphan, item);
            staging += 1;
        },
    };
    try eq(@as(usize, 1), good);
    try eq(@as(usize, 1), bad);
    try eq(@as(usize, 1), staging);
    try expect(!(try recovery.pruneOrphan(store, orphan, .{ .ns = 0 })));
    const now = std.Io.Clock.real.now(io).nanoseconds;
    try expect(try recovery.pruneOrphan(store, orphan, .{ .ns = now + 2 * recovery.orphan_age_ns }));
    try expect(!(try recovery.pruneOrphan(store, orphan, .{ .ns = now + 2 * recovery.orphan_age_ns })));
}

fn captureForeign(f: *Fixture, session: [16]u8, id: workspace.DocumentId) !ports.FileStamp {
    const store = f.local.port();
    var snapshot = try f.app.session.snapshot(id, a);
    defer snapshot.deinit();
    const manifest = recovery.format.manifestFor(session, id, f.work_path, f.file_path, try f.app.session.baseStamp(id), snapshot);
    const encoded = try recovery.format.encode(a, manifest, snapshot.bytes);
    defer a.free(encoded);
    const pending = try store.stage(store.context, .{ .session = session, .document = @intFromEnum(id) }, encoded);
    defer store.abandon(store.context, pending) catch unreachable;
    return store.publish(store.context, pending);
}

test "ZIT-081 and ZIT-082 require a divergence decision and never write the newer workspace file during restore" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const id = try f.app.openFile("main.zig");
    try f.app.session.edit(id, &.{.{ .start = 0, .end = 4, .inserted = "recovered" }});
    const instance: [16]u8 = @splat(0x42);
    const sibling: [16]u8 = @splat(0x43);
    const key: ports.RecoveryId = .{ .session = instance, .document = @intFromEnum(id) };
    const store = f.local.port();
    const stamp = try captureForeign(&f, instance, id);
    _ = try captureForeign(&f, sibling, id);
    try f.app.closeDocument(id, .{ .context = &f, .decide = Fixture.discard });

    var original = try recovery.inspect(store, f.files.port(), a, key, stamp);
    defer original.deinit();
    try eq(.unchanged, original.status);
    try f.writeDisk("new disk revision");
    try std.testing.expectError(error.ExternalChange, f.snapshots.restore(&original, f.files.port(), false));
    var inspection = try recovery.inspect(store, f.files.port(), a, key, stamp);
    defer inspection.deinit();
    try eq(.diverged, inspection.status);
    try std.testing.expectError(error.DivergenceDecisionRequired, f.snapshots.restore(&inspection, f.files.port(), false));
    try f.expectedDisk("new disk revision");
    const restored = try f.snapshots.restore(&inspection, f.files.port(), true);
    var contents = try f.app.session.snapshot(restored, a);
    defer contents.deinit();
    try std.testing.expectEqualStrings("recovered", contents.bytes);
    try std.testing.expectError(error.ExternalChange, f.app.saveFile(restored, null));
    try f.expectedDisk("new disk revision");

    const stamp_changed = try captureForeign(&f, instance, restored);
    const other_key: ports.RecoveryId = .{ .session = instance, .document = @intFromEnum(restored) };
    try std.testing.expectError(error.ExternalChange, recovery.discard(store, other_key, stamp));
    try f.app.saveFile(restored, "restored.zig");
    try std.testing.expectError(error.FileNotFound, f.get(instance, id));
    var kept = try f.get(sibling, id);
    defer kept.deinit();
    try recovery.discard(store, other_key, stamp_changed);
    try f.expectedDisk("new disk revision");
}

test "ZIT-083 SIGKILL during staging or publication leaves a complete recoverable snapshot" {
    for ([_][]const u8{ "write", "sync", "before_publish", "after_publish" }) |stage| {
        var f: Fixture = undefined;
        try f.init();
        defer f.deinit();
        const raw_path = @import("build_options").recovery_child;
        const cwd = try std.process.currentPathAlloc(io, a);
        defer a.free(cwd);
        const executable = try std.fs.path.resolve(a, &.{ cwd, raw_path });
        defer a.free(executable);
        const child = try std.process.run(a, io, .{ .argv = &.{ executable, f.work_path, f.store_path, stage } });
        defer a.free(child.stdout);
        defer a.free(child.stderr);
        try eq(std.process.Child.Term{ .signal = .KILL }, child.term);
        var data = try f.get(@splat(0x42), @enumFromInt(1));
        defer data.deinit();
        var record = try recovery.format.decode(a, data.bytes);
        defer record.deinit();
        const expected = if (std.mem.eql(u8, stage, "after_publish")) "second" ++ "x" ** 4096 else "first";
        try std.testing.expectEqualStrings(expected, record.bytes);
        try f.expectedDisk("base");
    }
}

test "cleanup errors preserve the verified save and a stale acknowledgement cannot remove a newer record" {
    const Fault = struct {
        fn remove(_: *anyopaque, _: ports.RecoveryId, _: ports.FileStamp) !void {
            return error.AccessDenied;
        }
    };
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const id = try f.app.openFile("main.zig");
    try f.app.session.edit(id, &.{.{ .start = 0, .end = 4, .inserted = "first" }});
    const first = try captureForeign(&f, @splat(0x42), id);
    try f.app.session.edit(id, &.{.{ .start = 0, .end = 5, .inserted = "second" }});
    const second = try captureForeign(&f, @splat(0x42), id);
    const store = f.local.port();
    const key: ports.RecoveryId = .{ .session = @splat(0x42), .document = @intFromEnum(id) };
    try std.testing.expectError(error.ExternalChange, recovery.discard(store, key, first));
    var current = try f.get(key.session, id);
    defer current.deinit();
    try expect(current.stamp.eql(second));

    try f.snapshots.focusLost(f.clock.monotonic_time);
    try f.drain();
    f.snapshots.store.remove = Fault.remove;
    try f.app.saveFile(id, null);
    try f.expectedDisk("second");
    try eq(.cleanup, f.snapshots.last_failure.?.step);
    try eq(error.AccessDenied, f.snapshots.last_failure.?.cause);
    var retained = try f.get(f.snapshots.instance, id);
    defer retained.deinit();
    f.snapshots.store.remove = store.remove;
    f.snapshots.saved(id);
    try std.testing.expectError(error.FileNotFound, f.get(f.snapshots.instance, id));
}

test "a symlink cannot redirect the local recovery store" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try f.temp.dir.symLink(io, f.store_path, "alias", .{ .is_directory = true });
    const alias = try std.fs.path.join(a, &.{ f.root, "alias" });
    defer a.free(alias);
    if (adapters.LocalRecovery.open(io, alias, recovery.format.max_record, false)) |opened| {
        var store = opened;
        store.close();
        return error.UnexpectedStoreRedirect;
    } else |err| switch (err) {
        error.NotDir, error.SymLinkLoop => {},
        else => return err,
    }
}
