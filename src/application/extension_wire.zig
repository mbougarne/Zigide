//! Result and parameter shapes for the public v1 extension dialogue.
const std = @import("std");
const manifest = @import("extension_manifest.zig");
const commands = @import("commands");
pub const Version = manifest.Version;
pub const Value = std.json.Value;
pub const max_id = 9007199254740991;
pub const Empty = struct {};

pub const limits = .{
    .headerBytes = 8 * 1024,
    .messageBytes = 1024 * 1024,
    .pendingPerDirection = 32,
    .jsonDepth = 24,
    .startupMs = 5000,
    .requestMs = 5000,
    .cancelGraceMs = 250,
    .shutdownMs = 2000,
    .restartLimit = 1,
    .documentBytes = 128 * 1024,
    .diagnosticsPerSet = 32,
    .taskCount = 16,
    .logBytes = 16 * 1024,
    .logEntries = 40,
    .logLineBytes = 240,
    .notificationCount = 8,
    .notificationWindowMs = 10000,
};
pub const Identity = struct { id: []const u8, version: []const u8 };
pub const Root = struct { id: []const u8, name: []const u8 };
pub const Document = struct { root: []const u8, path: []const u8, version: u64 };
pub const Severity = enum { @"error", warning, information, hint };
pub const NoticeSeverity = enum { @"error", warning, information };
pub const Diagnostic = struct {
    severity: Severity,
    message: []const u8,
    code: ?[]const u8 = null,
    range: struct { startByte: u32, endByte: u32 },
};
pub const Task = struct { id: []const u8, label: []const u8, root: []const u8, kind: enum { @"zig.build" } };
pub const Handshake = struct { extension: Identity, protocol: Version, accepted: []const []const u8, metadata: ?Value = null };
pub const Code = enum(i32) {
    parse_error = -32700,
    invalid_request = -32600,
    unknown_method = -32601,
    invalid_params = -32602,
    internal = -32603,
    incompatible = -32001,
    required_grant = -32002,
    denied = -32003,
    unavailable = -32004,
    stale = -32005,
    limit = -32006,
    lifecycle = -32007,
    deadline = -32008,
    cancelled = -32800,

    pub fn message(self: Code) []const u8 {
        return switch (self) {
            .parse_error => "Invalid JSON",
            .invalid_request => "Invalid request",
            .unknown_method => "Unknown method",
            .invalid_params => "Invalid parameters",
            .internal => "Internal error",
            .incompatible => "Incompatible protocol",
            .required_grant => "Required grant unavailable",
            .denied => "Permission denied",
            .unavailable => "Resource unavailable",
            .stale => "Stale document",
            .limit => "Limit exceeded",
            .lifecycle => "Invalid lifecycle state",
            .deadline => "Deadline exceeded",
            .cancelled => "Request cancelled",
        };
    }
};

pub const Frame = union(enum) {
    request: struct { id: u64, method: []const u8, params: Value },
    notification: struct { method: []const u8, params: Value },
    result: struct { id: u64, value: Value },
    remote_error: struct { id: ?u64, valid: bool },
};

pub fn decode(a: std.mem.Allocator, bytes: []const u8) !Frame {
    try manifest.validateJson(bytes, limits.messageBytes);
    const json = std.json.parseFromSliceLeaky(Value, a, bytes, .{ .duplicate_field_behavior = .@"error" }) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return error.MalformedManifest,
    };
    if (json != .object) return error.InvalidEnvelope;
    const object = json.object;
    const version = object.get("jsonrpc") orelse return error.InvalidEnvelope;
    if (version != .string or !eq(version.string, "2.0")) return error.InvalidEnvelope;
    const raw_id = object.get("id");
    if (object.get("method")) |method| {
        if (method != .string or !text(method.string, 128)) return error.InvalidEnvelope;
        if (object.count() != @as(usize, if (raw_id == null) 3 else 4)) return error.InvalidEnvelope;
        const params = object.get("params") orelse return error.InvalidEnvelope;
        return if (raw_id) |raw|
            .{ .request = .{ .id = id(raw) orelse return error.InvalidEnvelope, .method = method.string, .params = params } }
        else
            .{ .notification = .{ .method = method.string, .params = params } };
    }
    if (object.count() != 3) return error.InvalidEnvelope;
    const raw = raw_id orelse return error.InvalidEnvelope;
    if (object.get("result")) |value| return .{ .result = .{ .id = id(raw) orelse return error.InvalidEnvelope, .value = value } };
    const failure = object.get("error") orelse return error.InvalidEnvelope;
    const request_id = if (raw == .null) null else id(raw) orelse return error.InvalidEnvelope;
    return .{ .remote_error = .{ .id = request_id, .valid = validError(failure, request_id == null) } };
}

fn validError(value: Value, null_id: bool) bool {
    if (value != .object or value.object.count() != 2) return false;
    const raw = value.object.get("code") orelse return false;
    const message = value.object.get("message") orelse return false;
    if (raw != .integer or message != .string or !text(message.string, 160)) return false;
    const code = std.enums.fromInt(Code, raw.integer) orelse return false;
    return if (null_id) code == .parse_error or code == .invalid_request else code != .parse_error;
}

fn id(raw: Value) ?u64 {
    return if (raw == .integer and raw.integer > 0 and raw.integer <= max_id) @intCast(raw.integer) else null;
}

pub fn shape(comptime T: type, arena: std.mem.Allocator, value: Value) !T {
    return std.json.parseFromValueLeaky(T, arena, value, .{ .ignore_unknown_fields = false }) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return error.InvalidParams,
    };
}

pub fn text(bytes: []const u8, bound: usize) bool {
    if (bytes.len == 0 or bytes.len > 4 * bound or !std.unicode.utf8ValidateSlice(bytes)) return false;
    for (bytes) |byte| if (std.ascii.isControl(byte)) return false;
    return (std.unicode.utf8CountCodepoints(bytes) catch unreachable) <= bound;
}

pub fn line(bytes: []const u8) bool {
    return bytes.len <= limits.logLineBytes and text(bytes, limits.logLineBytes);
}

pub fn rootId(bytes: []const u8) bool {
    if (bytes.len == 0 or bytes.len > 64) return false;
    for (bytes) |byte| if (!std.ascii.isAlphanumeric(byte) and byte != '-' and byte != '_') return false;
    return true;
}

pub fn validDocument(doc: Document) bool {
    return doc.version != 0 and doc.version <= max_id and rootId(doc.root) and manifest.validPath(doc.path);
}

pub fn validTask(task: Task, owner: []const u8, root: []const u8) bool {
    return task.id.len <= 120 and task.id.len > owner.len and task.id[owner.len] == '.' and
        std.mem.startsWith(u8, task.id, owner) and commands.validId(task.id) and text(task.label, 160) and eq(task.root, root);
}

pub fn validMetadata(value: ?Value) bool {
    if (value) |fields| manifest.checkMetadata(fields) catch return false;
    return true;
}

pub fn includes(haystack: []const []const u8, needle: []const u8) bool {
    for (haystack) |item| if (eq(item, needle)) return true;
    return false;
}

pub fn eq(left: []const u8, right: []const u8) bool {
    return std.mem.eql(u8, left, right);
}
