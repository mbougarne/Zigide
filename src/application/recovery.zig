const std = @import("std");
const foundation = @import("foundation");
const workspace = @import("workspace");
const ports = @import("ports");
pub const format = @import("recovery/format.zig");

pub const cadence_ns = 2 * std.time.ns_per_s;
pub const orphan_age_ns = std.time.ns_per_day;
pub const Failure = struct { step: enum { stage, publish, cleanup }, cause: anyerror };

const Saved = struct { key: ports.RecoveryId, stamp: ports.FileStamp };
const Tracked = struct {
    due: ?i96 = null,
    force: bool = false,
    version: ?u64 = null,
    published: ?Saved = null,
    restored: ?Saved = null,
};

const Job = struct {
    store: ports.RecoveryStore,
    key: ports.RecoveryId,
    manifest: format.Manifest,
    snapshot: workspace.Snapshot,
    saved_version: u64,
    generation: u64,
    cancellation: foundation.cancellation.Source = .{},
    done: std.atomic.Value(bool) = .init(false),
    result: anyerror!ports.RecoveryStage = undefined,
    thread: std.Thread = undefined,

    fn work(self: *Job) void {
        defer self.done.store(true, .release);
        self.result = self.prepare();
    }

    fn prepare(self: *Job) !ports.RecoveryStage {
        const token = self.cancellation.token();
        try token.check();
        const bytes = try format.encode(std.heap.page_allocator, self.manifest, self.snapshot.bytes);
        defer std.heap.page_allocator.free(bytes);
        try token.check();
        return self.store.stage(self.store.context, self.key, bytes);
    }
};

/// One outstanding snapshot across the workspace bounds memory and the worker
/// queue. The application owns this service and drives tick/focusLost.
pub const Recovery = struct {
    allocator: std.mem.Allocator,
    session: *workspace.Session,
    instance: [16]u8,
    store: ports.RecoveryStore,
    logger: ?foundation.logging.Logger = null,
    tracked: std.AutoArrayHashMapUnmanaged(workspace.DocumentId, Tracked) = .empty,
    job: ?*Job = null,
    next_index: usize = 0,
    last_failure: ?Failure = null,

    pub fn init(allocator: std.mem.Allocator, session: *workspace.Session, store: ports.RecoveryStore, instance: [16]u8) Recovery {
        return .{ .allocator = allocator, .session = session, .store = store, .instance = instance };
    }

    /// Join at shutdown before disposing the store. A fully prepared snapshot
    /// is published only while its original document is still dirty and live.
    pub fn deinit(self: *Recovery) void {
        if (self.job) |job| {
            job.thread.join();
            self.finish(job);
        }
        self.cleanupClosed();
        self.tracked.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn tick(self: *Recovery, now: foundation.clock.MonotonicTime) !void {
        return self.pump(now, false);
    }

    pub fn focusLost(self: *Recovery, now: foundation.clock.MonotonicTime) !void {
        return self.pump(now, true);
    }

    fn pump(self: *Recovery, now: foundation.clock.MonotonicTime, flush: bool) !void {
        if (self.job) |job| {
            if (job.done.load(.acquire)) {
                job.thread.join();
                self.finish(job);
            }
        }
        self.cleanupClosed();
        const root = self.session.root orelse return;
        for (0..self.session.documents.items.len) |index| {
            const id = self.session.documentIdAt(index).?;
            const view = try self.session.view(id);
            if (!view.dirty or view.model.version == view.saved_version) continue;
            const tracked = try self.tracked.getOrPut(self.allocator, id);
            if (!tracked.found_existing) tracked.value_ptr.* = .{};
            const state = tracked.value_ptr;
            if (state.due == null) state.due = now.ns +| cadence_ns;
            state.force = state.force or flush;
        }
        if (self.job != null or self.tracked.count() == 0) return;

        const count = self.tracked.count();
        for (0..count) |offset| {
            const index = (self.next_index + offset) % count;
            const id = self.tracked.keys()[index];
            const state = &self.tracked.values()[index];
            const view = try self.session.view(id);
            if (!view.dirty or state.version == view.model.version or view.model.version == view.saved_version) continue;
            if (!state.force and now.ns < (state.due orelse continue)) continue;
            state.force = false;
            state.due = now.ns +| cadence_ns;
            self.next_index = (index + 1) % count;
            try self.launch(root.path, view);
            return;
        }
    }

    fn launch(self: *Recovery, root: []const u8, view: workspace.lifecycle.View) !void {
        if (view.model.len() > format.max_document) return error.SnapshotTooLarge;
        const job = try self.allocator.create(Job);
        errdefer self.allocator.destroy(job);
        const owned_root = try self.allocator.dupe(u8, root);
        errdefer self.allocator.free(owned_root);
        const resource = try self.allocator.dupe(u8, view.resource);
        errdefer self.allocator.free(resource);
        var snapshot = try self.session.snapshot(view.id, self.allocator);
        errdefer snapshot.deinit();
        job.* = .{
            .store = self.store,
            .key = .{ .session = self.instance, .document = @intFromEnum(view.id) },
            .manifest = format.manifestFor(self.instance, view.id, owned_root, resource, try self.session.baseStamp(view.id), snapshot),
            .snapshot = snapshot,
            .saved_version = view.saved_version,
            .generation = self.session.generation,
        };
        job.thread = try std.Thread.spawn(.{}, Job.work, .{job});
        self.job = job;
    }

    fn finish(self: *Recovery, job: *Job) void {
        defer {
            self.allocator.free(job.manifest.workspace);
            self.allocator.free(job.manifest.resource);
            job.snapshot.deinit();
            self.allocator.destroy(job);
            self.job = null;
        }
        const pending = job.result catch |err| {
            if (err != error.Cancelled) self.fail(.{ .step = .stage, .cause = err });
            return;
        };
        defer self.store.abandon(self.store.context, pending) catch |err| self.fail(.{ .step = .cleanup, .cause = err });
        const id: workspace.DocumentId = @enumFromInt(job.key.document);
        const view = self.session.view(id) catch return;
        const tracked = self.tracked.getPtr(id) orelse return;
        if (job.cancellation.token().isCancelled() or !view.dirty or self.session.generation != job.generation or
            view.saved_version != job.saved_version or view.model.version < job.manifest.document_version or
            !std.mem.eql(u8, view.resource, job.manifest.resource)) return;
        const base = self.session.baseStamp(id) catch return;
        if (!sameStamp(base, job.manifest.base)) return;
        const stamp = self.store.publish(self.store.context, pending) catch |err| {
            self.fail(.{ .step = .publish, .cause = err });
            // Rename may have committed before the error. Leave any complete
            // record for startup inspection and reattempt on the next cadence.
            return;
        };
        tracked.version = job.manifest.document_version;
        tracked.published = .{ .key = job.key, .stamp = stamp };
    }

    fn fail(self: *Recovery, failure: Failure) void {
        self.last_failure = failure;
        if (self.logger) |logger| _ = logger.emit(.warning, .workspace, .operation_failed, @enumFromInt(0), null);
    }

    /// Called after a verified save or an authorized reload from disk.
    pub fn saved(self: *Recovery, id: workspace.DocumentId) void {
        const view = self.session.view(id) catch return;
        if (view.dirty) return;
        self.resolveTracked(id);
    }

    pub fn cleanupClosed(self: *Recovery) void {
        var index: usize = 0;
        while (index < self.tracked.count()) {
            const id = self.tracked.keys()[index];
            if (self.session.view(id)) |_| {
                index += 1;
            } else |_| {
                self.resolveTracked(id);
                if (self.tracked.contains(id)) index += 1;
            }
        }
    }

    fn resolveTracked(self: *Recovery, id: workspace.DocumentId) void {
        if (self.job) |job| {
            if (job.key.document == @intFromEnum(id)) _ = job.cancellation.cancel();
        }
        const tracked = self.tracked.getPtr(id) orelse return;
        self.removeSaved(&tracked.published);
        self.removeSaved(&tracked.restored);
        if (tracked.published == null and tracked.restored == null) _ = self.tracked.swapRemove(id);
    }

    fn removeSaved(self: *Recovery, entry: *?Saved) void {
        const saved_record = entry.* orelse return;
        self.store.remove(self.store.context, saved_record.key, saved_record.stamp) catch |err| {
            self.fail(.{ .step = .cleanup, .cause = err });
            return;
        };
        entry.* = null;
    }

    pub fn restore(self: *Recovery, inspection: *const Inspection, files: ports.SafeFiles, allow_divergence: bool) !workspace.DocumentId {
        const manifest = inspection.record.manifest.value;
        const root = self.session.root orelse return error.WorkspaceClosed;
        if (!std.mem.eql(u8, root.path, manifest.workspace)) return error.WrongWorkspace;
        if (inspection.status == .already_saved) return error.AlreadySaved;
        if (inspection.status != .unchanged and !allow_divergence) return error.DivergenceDecisionRequired;
        var target = try files.destination(files.context, self.allocator, root.path, manifest.resource);
        defer target.deinit();
        if (!std.mem.eql(u8, target.path, manifest.resource)) return error.RecoveryPathChanged;
        var current = try inspect(self.store, files, self.allocator, inspection.key, inspection.file.stamp);
        defer current.deinit();
        if (current.status != inspection.status or !sameStamp(
            if (current.disk) |disk| disk.stamp else null,
            if (inspection.disk) |disk| disk.stamp else null,
        )) return error.ExternalChange;
        try self.tracked.ensureUnusedCapacity(self.allocator, 1);
        const id = try self.session.openRecovered(target, if (current.disk) |data| data.bytes else &.{}, current.record.bytes, manifest.base, current.status != .unchanged);
        self.tracked.putAssumeCapacity(id, .{ .restored = .{ .key = inspection.key, .stamp = inspection.file.stamp } });
        return id;
    }
};

fn sameStamp(a: ?ports.FileStamp, b: ?ports.FileStamp) bool {
    if (a) |left| return if (b) |right| left.eql(right) else false;
    return b == null;
}

fn verifyIdentity(key: ports.RecoveryId, manifest: format.Manifest) !void {
    if (key.document != manifest.document or !std.mem.eql(u8, &std.fmt.bytesToHex(key.session, .lower), &manifest.session))
        return error.RecoveryIdentityMismatch;
}

pub const Catalogue = struct {
    arena: std.heap.ArenaAllocator,
    entries: []Entry,
    truncated: bool,

    pub const Entry = union(enum) {
        available: struct { key: ports.RecoveryId, stamp: ports.FileStamp, resource: []const u8, workspace: []const u8, version: u64 },
        corrupt: struct { key: ports.RecoveryId, cause: anyerror },
        staging: ports.RecoveryStage,
    };

    pub fn deinit(self: *Catalogue) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

/// Startup discovery reads only recovery records. Workspace files are read on
/// explicit inspection, never while building the startup catalogue.
pub fn discover(store: ports.RecoveryStore, allocator: std.mem.Allocator) !Catalogue {
    const listing = try store.list(store.context, allocator);
    defer allocator.free(listing.entries);
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const entries = try arena.allocator().alloc(Catalogue.Entry, listing.entries.len);
    for (listing.entries, entries) |candidate, *entry| {
        entry.* = switch (candidate) {
            .staging => |pending| .{ .staging = pending },
            .snapshot => |key| readEntry(store, allocator, arena.allocator(), key) catch |err| blk: {
                if (err == error.OutOfMemory) return err;
                break :blk .{ .corrupt = .{ .key = key, .cause = err } };
            },
        };
    }
    return .{ .arena = arena, .entries = entries, .truncated = listing.truncated };
}

fn readEntry(store: ports.RecoveryStore, scratch: std.mem.Allocator, output: std.mem.Allocator, key: ports.RecoveryId) !Catalogue.Entry {
    var file = try store.read(store.context, scratch, key);
    defer file.deinit();
    var record = try format.decode(scratch, file.bytes);
    defer record.deinit();
    const manifest = record.manifest.value;
    try verifyIdentity(key, manifest);
    return .{ .available = .{
        .key = key,
        .stamp = file.stamp,
        .workspace = try output.dupe(u8, manifest.workspace),
        .resource = try output.dupe(u8, manifest.resource),
        .version = manifest.document_version,
    } };
}

pub const Inspection = struct {
    key: ports.RecoveryId,
    file: ports.FileData,
    record: format.Record,
    disk: ?ports.FileData = null,
    status: enum { unchanged, diverged, missing, unreadable, unverified, already_saved },
    read_error: ?anyerror = null,

    pub fn deinit(self: *Inspection) void {
        if (self.disk) |*disk| disk.deinit();
        self.record.deinit();
        self.file.deinit();
        self.* = undefined;
    }
};

pub fn inspect(store: ports.RecoveryStore, files: ports.SafeFiles, allocator: std.mem.Allocator, key: ports.RecoveryId, expected: ports.FileStamp) !Inspection {
    var file = try store.read(store.context, allocator, key);
    errdefer file.deinit();
    if (!expected.eql(file.stamp)) return error.ExternalChange;
    var record = try format.decode(allocator, file.bytes);
    errdefer record.deinit();
    const manifest = record.manifest.value;
    try verifyIdentity(key, manifest);
    var result: Inspection = .{ .key = key, .file = file, .record = record, .status = .unverified };
    var current_path = files.destination(files.context, allocator, manifest.workspace, manifest.resource) catch |err| {
        if (err == error.OutOfMemory) return err;
        result.status = if (err == error.FileNotFound) .missing else .unreadable;
        result.read_error = err;
        return result;
    };
    defer current_path.deinit();
    if (!std.mem.eql(u8, current_path.path, manifest.resource)) {
        result.status = .unreadable;
        result.read_error = error.RecoveryPathChanged;
        return result;
    }
    const disk = files.read(files.context, allocator, manifest.resource) catch |err| {
        if (err == error.OutOfMemory) return err;
        result.status = if (err == error.FileNotFound) .missing else .unreadable;
        result.read_error = err;
        return result;
    };
    result.disk = disk;
    result.status = if (std.mem.eql(u8, disk.bytes, record.bytes))
        .already_saved
    else if (manifest.base) |base|
        if (base.eql(disk.stamp)) .unchanged else .diverged
    else
        .unverified;
    return result;
}

/// Explicit discard applies only to the exact catalogue revision supplied.
pub fn discard(store: ports.RecoveryStore, key: ports.RecoveryId, expected: ports.FileStamp) !void {
    return store.remove(store.context, key, expected);
}

pub fn pruneOrphan(store: ports.RecoveryStore, pending: ports.RecoveryStage, now: foundation.clock.WallTime) !bool {
    return store.prune(store.context, pending, now.ns -| orphan_age_ns);
}

test {
    _ = format;
}
