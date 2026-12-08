//! Recovery names are generated from typed identities, relative to one open dir.
const std = @import("std");
const builtin = @import("builtin");
const ports = @import("ports");
const LocalFiles = @import("safe_files.zig").LocalFiles;

pub const Checkpoint = enum { write, sync, before_publish, after_publish };
const max_entries = 256;

pub const LocalRecovery = struct {
    io: std.Io,
    dir: std.Io.Dir,
    max_bytes: usize,
    checkpoint: ?*const fn (Checkpoint) anyerror!void = null,

    /// The parent of path is chosen by composition and already exists.
    pub fn open(io: std.Io, path: []const u8, max_bytes: usize, create: bool) !LocalRecovery {
        // Private-directory checks rely on POSIX modes (ADR-0006).
        if (builtin.os.tag == .windows) return error.UnsupportedPlatform;
        if (create) std.Io.Dir.createDirAbsolute(io, path, .fromMode(0o700)) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
        const dir = try std.Io.Dir.openDirAbsolute(io, path, .{ .iterate = true, .follow_symlinks = false });
        errdefer dir.close(io);
        const stat = try dir.stat(io);
        if (stat.permissions.toMode() & 0o077 != 0) return error.InsecureRecoveryDirectory;
        return .{ .io = io, .dir = dir, .max_bytes = max_bytes };
    }

    pub fn close(self: *LocalRecovery) void {
        self.dir.close(self.io);
        self.* = undefined;
    }

    pub fn port(self: *LocalRecovery) ports.RecoveryStore {
        return .{ .context = self, .list = list, .read = read, .stage = stage, .publish = publish, .abandon = abandon, .remove = remove, .prune = prune };
    }

    fn list(raw: *anyopaque, allocator: std.mem.Allocator) !ports.RecoveryListing {
        const self: *LocalRecovery = @ptrCast(@alignCast(raw));
        var entries: std.ArrayList(ports.RecoveryEntry) = .empty;
        defer entries.deinit(allocator);
        var iterator = self.dir.iterate();
        var truncated = false;
        var scanned: usize = 0;
        while (try iterator.next(self.io)) |entry| {
            scanned += 1;
            if (scanned > 8 * max_entries) {
                truncated = true;
                break;
            }
            const parsed = parseName(entry.name) orelse continue;
            if (entries.items.len == max_entries) {
                truncated = true;
                break;
            }
            try entries.append(allocator, parsed);
        }
        return .{ .entries = try entries.toOwnedSlice(allocator), .truncated = truncated };
    }

    fn read(raw: *anyopaque, allocator: std.mem.Allocator, key: ports.RecoveryId) !ports.FileData {
        const self: *LocalRecovery = @ptrCast(@alignCast(raw));
        var files: LocalFiles = .{ .io = self.io, .max_bytes = self.max_bytes };
        return files.readAt(allocator, self.dir, &snapshotName(key));
    }

    fn stage(raw: *anyopaque, key: ports.RecoveryId, bytes: []const u8) !ports.RecoveryStage {
        const self: *LocalRecovery = @ptrCast(@alignCast(raw));
        if (bytes.len > self.max_bytes) return error.FileTooLarge;
        var pending: ports.RecoveryStage = .{ .key = key, .nonce = undefined };
        self.io.random(&pending.nonce);
        const name = stagingName(pending);
        const file = try self.dir.createFile(self.io, &name, .{ .exclusive = true, .permissions = .fromMode(0o600) });
        defer file.close(self.io);
        errdefer self.dir.deleteFile(self.io, &name) catch {};
        var offset: usize = 0;
        while (offset < bytes.len) {
            if (self.checkpoint) |point| try point(.write);
            const end = @min(offset + 4096, bytes.len);
            try file.writePositionalAll(self.io, bytes[offset..end], offset);
            offset = end;
        }
        if (self.checkpoint) |point| try point(.sync);
        try file.sync(self.io);
        return pending;
    }

    fn publish(raw: *anyopaque, pending: ports.RecoveryStage) !ports.FileStamp {
        const self: *LocalRecovery = @ptrCast(@alignCast(raw));
        if (self.checkpoint) |point| try point(.before_publish);
        const source = stagingName(pending);
        const destination = snapshotName(pending.key);
        const stat = try self.dir.statFile(self.io, &source, .{ .follow_symlinks = false });
        if (stat.kind != .file or stat.nlink != 1) return error.InvalidRecoveryFile;
        try self.dir.rename(&source, self.dir, &destination, self.io);
        if (self.checkpoint) |point| try point(.after_publish);
        return LocalFiles.stamp(try self.dir.statFile(self.io, &destination, .{ .follow_symlinks = false }));
    }

    fn abandon(raw: *anyopaque, pending: ports.RecoveryStage) !void {
        const self: *LocalRecovery = @ptrCast(@alignCast(raw));
        self.dir.deleteFile(self.io, &stagingName(pending)) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
    }

    fn remove(raw: *anyopaque, key: ports.RecoveryId, expected: ports.FileStamp) !void {
        const self: *LocalRecovery = @ptrCast(@alignCast(raw));
        const name = snapshotName(key);
        const stat = self.dir.statFile(self.io, &name, .{ .follow_symlinks = false }) catch |err| switch (err) {
            error.FileNotFound => return,
            else => return err,
        };
        if (stat.kind != .file or !expected.eql(LocalFiles.stamp(stat))) return error.ExternalChange;
        try self.dir.deleteFile(self.io, &name);
    }

    fn prune(raw: *anyopaque, pending: ports.RecoveryStage, before: i96) !bool {
        const self: *LocalRecovery = @ptrCast(@alignCast(raw));
        const name = stagingName(pending);
        const stat = self.dir.statFile(self.io, &name, .{ .follow_symlinks = false }) catch |err| switch (err) {
            error.FileNotFound => return false,
            else => return err,
        };
        if (stat.kind != .file or stat.nlink != 1 or stat.mtime.nanoseconds >= before) return false;
        try self.dir.deleteFile(self.io, &name);
        return true;
    }
};

fn documentHex(number: u64) [16]u8 {
    var bytes: [8]u8 = undefined;
    std.mem.writeInt(u64, &bytes, number, .big);
    return std.fmt.bytesToHex(bytes, .lower);
}

fn snapshotName(key: ports.RecoveryId) [58]u8 {
    var name: [58]u8 = undefined;
    _ = std.fmt.bufPrint(&name, "{s}-{s}.snapshot", .{ std.fmt.bytesToHex(key.session, .lower), documentHex(key.document) }) catch unreachable;
    return name;
}

fn stagingName(pending: ports.RecoveryStage) [90]u8 {
    var name: [90]u8 = undefined;
    _ = std.fmt.bufPrint(&name, "{s}-{s}-{s}.pending", .{ std.fmt.bytesToHex(pending.key.session, .lower), documentHex(pending.key.document), std.fmt.bytesToHex(pending.nonce, .lower) }) catch unreachable;
    return name;
}

fn parseName(name: []const u8) ?ports.RecoveryEntry {
    if (name.len != 58 and name.len != 90) return null;
    if (name[32] != '-') return null;
    var session: [16]u8 = undefined;
    _ = std.fmt.hexToBytes(&session, name[0..32]) catch return null;
    var document: [8]u8 = undefined;
    _ = std.fmt.hexToBytes(&document, name[33..49]) catch return null;
    const key: ports.RecoveryId = .{ .session = session, .document = std.mem.readInt(u64, &document, .big) };
    if (key.document == 0) return null;
    if (std.mem.eql(u8, name, &snapshotName(key))) return .{ .snapshot = key };
    if (name.len != 90 or name[49] != '-') return null;
    var nonce: [16]u8 = undefined;
    _ = std.fmt.hexToBytes(&nonce, name[50..82]) catch return null;
    const pending: ports.RecoveryStage = .{ .key = key, .nonce = nonce };
    return if (std.mem.eql(u8, name, &stagingName(pending))) .{ .staging = pending } else null;
}

test "recovery filenames admit only exact generated basenames" {
    const key: ports.RecoveryId = .{ .session = @splat(0x1f), .document = 7 };
    const pending: ports.RecoveryStage = .{ .key = key, .nonce = @splat(0x2a) };
    try std.testing.expectEqual(key, parseName(&snapshotName(key)).?.snapshot);
    try std.testing.expectEqual(pending, parseName(&stagingName(pending)).?.staging);
    try std.testing.expectEqual(null, parseName("../outside.snapshot"));
    var wrong = snapshotName(key);
    wrong[1] = 'F';
    try std.testing.expectEqual(null, parseName(&wrong));
}
