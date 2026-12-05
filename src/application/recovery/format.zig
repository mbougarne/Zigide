//! Bounded JSON manifest followed by the exact UTF-8 snapshot bytes.
const std = @import("std");
const ports = @import("ports");
const workspace = @import("workspace");

pub const version = 1;
pub const max_path = 4096;
pub const max_manifest = 64 * 1024;
pub const max_document = 16 * 1024 * 1024;
pub const max_record = max_manifest + 1 + max_document;
const Sha256 = std.crypto.hash.sha2.Sha256;

pub const Manifest = struct {
    version: u32,
    session: [32]u8,
    document: u64,
    workspace: []const u8,
    resource: []const u8,
    document_version: u64,
    base: ?ports.FileStamp,
    encoding: enum { utf8 },
    endings: enum { none, lf, crlf, cr, mixed },
    bytes: usize,
    sha256: [64]u8,
};

pub const Record = struct {
    manifest: std.json.Parsed(Manifest),
    /// Borrows from the input file buffer.
    bytes: []const u8,

    pub fn deinit(self: *Record) void {
        self.manifest.deinit();
        self.* = undefined;
    }
};

pub fn manifestFor(session: [16]u8, id: workspace.DocumentId, root: []const u8, resource: []const u8, base: ?ports.FileStamp, snapshot: workspace.Snapshot) Manifest {
    return .{
        .version = version,
        .session = std.fmt.bytesToHex(session, .lower),
        .document = @intFromEnum(id),
        .workspace = root,
        .resource = resource,
        .document_version = snapshot.version,
        .base = base,
        .encoding = .utf8,
        .endings = switch (snapshot.metadata.endings) {
            .none => .none,
            .lf => .lf,
            .crlf => .crlf,
            .cr => .cr,
            .mixed => .mixed,
        },
        .bytes = snapshot.bytes.len,
        .sha256 = digest(snapshot.bytes),
    };
}

pub fn encode(allocator: std.mem.Allocator, manifest: Manifest, bytes: []const u8) ![]u8 {
    try validate(allocator, manifest, bytes);
    const prefix = try std.json.Stringify.valueAlloc(allocator, manifest, .{});
    defer allocator.free(prefix);
    if (prefix.len > max_manifest) return error.ManifestTooLarge;
    return std.mem.concat(allocator, u8, &.{ prefix, "\n", bytes });
}

pub fn decode(allocator: std.mem.Allocator, input: []const u8) !Record {
    if (input.len > max_record) return error.SnapshotTooLarge;
    const divider = std.mem.indexOfScalar(u8, input[0..@min(input.len, max_manifest + 1)], '\n') orelse return error.InvalidManifest;
    const envelope = input[0..divider];
    // Read the version without relying on the field layout of other versions.
    const header = std.json.parseFromSlice(struct { version: u32 }, allocator, envelope, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidManifest,
    };
    defer header.deinit();
    if (header.value.version != version) return error.UnsupportedVersion;

    var manifest = std.json.parseFromSlice(Manifest, allocator, envelope, .{ .allocate = .alloc_always }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidManifest,
    };
    errdefer manifest.deinit();
    const bytes = input[divider + 1 ..];
    try validate(allocator, manifest.value, bytes);
    return .{ .manifest = manifest, .bytes = bytes };
}

fn validate(allocator: std.mem.Allocator, manifest: Manifest, bytes: []const u8) !void {
    if (manifest.version != version) return error.UnsupportedVersion;
    if (manifest.document == 0 or !isLowerHex(&manifest.session))
        return error.InvalidManifest;
    if (manifest.workspace.len > max_path or manifest.resource.len > max_path) return error.InvalidResource;
    var root = ports.Resource.initCanonical(allocator, manifest.workspace) catch |err| switch (err) {
        error.InvalidPath => return error.InvalidResource,
        else => return err,
    };
    defer root.deinit();
    var resource = ports.Resource.initCanonical(allocator, manifest.resource) catch |err| switch (err) {
        error.InvalidPath => return error.InvalidResource,
        else => return err,
    };
    defer resource.deinit();
    if (root.eql(resource) or !root.contains(resource)) return error.InvalidResource;
    if (bytes.len > max_document) return error.SnapshotTooLarge;
    if (manifest.bytes != bytes.len) return error.SizeMismatch;
    if (!std.unicode.utf8ValidateSlice(bytes)) return error.InvalidUtf8;
    if (!std.mem.eql(u8, &manifest.sha256, &digest(bytes))) return error.ChecksumMismatch;
    if (manifest.endings != endings(bytes)) return error.InvalidLineEndings;
}

fn endings(bytes: []const u8) @FieldType(Manifest, "endings") {
    var seen: std.EnumSet(enum { lf, crlf, cr }) = .initEmpty();
    var cursor: usize = 0;
    while (std.mem.indexOfAnyPos(u8, bytes, cursor, "\r\n")) |pos| {
        cursor = pos + 1;
        if (bytes[pos] == '\n') {
            seen.insert(.lf);
        } else if (cursor < bytes.len and bytes[cursor] == '\n') {
            seen.insert(.crlf);
            cursor += 1;
        } else seen.insert(.cr);
    }
    return switch (seen.count()) {
        0 => .none,
        1 => if (seen.contains(.lf)) .lf else if (seen.contains(.crlf)) .crlf else .cr,
        else => .mixed,
    };
}

fn digest(bytes: []const u8) [64]u8 {
    var hash: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(bytes, &hash, .{});
    return std.fmt.bytesToHex(hash, .lower);
}

fn isLowerHex(bytes: []const u8) bool {
    for (bytes) |byte| switch (byte) {
        '0'...'9', 'a'...'f' => {},
        else => return false,
    };
    return true;
}

const fixture = @embedFile("v1.snapshot");

test "ZIT-077 stable v1 fixture round trips exact document bytes and metadata" {
    const allocator = std.testing.allocator;
    var record = try decode(allocator, fixture);
    defer record.deinit();
    try std.testing.expectEqualStrings("/workspace/src/main.zig", record.manifest.value.resource);
    try std.testing.expectEqualStrings("a\r\nb\n", record.bytes);
    try std.testing.expectEqual(.mixed, record.manifest.value.endings);
    try std.testing.expectEqual(@as(u64, 42), record.manifest.value.document_version);
    const encoded = try encode(allocator, record.manifest.value, record.bytes);
    defer allocator.free(encoded);
    try std.testing.expectEqualStrings(fixture, encoded);
}

test "ZIT-077 detects foreign version, truncation, corruption, and invalid resource paths" {
    const allocator = std.testing.allocator;
    try std.testing.expectError(error.UnsupportedVersion, decode(allocator, "{\"version\":2,\"newField\":true}\n"));
    try std.testing.expectError(error.InvalidManifest, decode(allocator, "{\"version\":1,\"version\":2}\n"));
    try std.testing.expectError(error.SizeMismatch, decode(allocator, fixture[0 .. fixture.len - 1]));
    var corrupted = try allocator.dupe(u8, fixture);
    defer allocator.free(corrupted);
    corrupted[corrupted.len - 2] = 'z';
    try std.testing.expectError(error.ChecksumMismatch, decode(allocator, corrupted));

    var record = try decode(allocator, fixture);
    defer record.deinit();
    var manifest = record.manifest.value;
    for ([_][]const u8{ "/workspace", "/workspace/../other", "/workspace-other/file" }) |bad| {
        manifest.resource = bad;
        try std.testing.expectError(error.InvalidResource, encode(allocator, manifest, record.bytes));
    }
}
