//! Public v1 wire types and bounded message validation.
const std = @import("std");
pub const Value = std.json.Value;
pub const max_id = 9007199254740991;
pub const limits = .{
    .headerBytes = 8192,
    .messageBytes = 1048576,
    .pendingPerDirection = 32,
    .jsonDepth = 24,
    .startupMs = 5000,
    .requestMs = 5000,
    .cancelGraceMs = 250,
    .shutdownMs = 2000,
    .restartLimit = 1,
    .documentBytes = 131072,
    .diagnosticsPerSet = 32,
    .taskCount = 16,
    .logBytes = 16384,
    .logEntries = 40,
    .logLineBytes = 240,
    .notificationCount = 8,
    .notificationWindowMs = 10000,
};

pub const Version = struct { major: u16, minor: u16 };
pub const supported: Version = .{ .major = 1, .minor = 0 };
pub const Identity = struct { id: []const u8, version: []const u8 };
pub const Root = struct { id: []const u8, name: []const u8 };
pub const Document = struct { root: []const u8, path: []const u8, version: u64 };
pub const Severity = enum { @"error", warning, information, hint };
pub const NoticeSeverity = enum { @"error", warning, information };
pub const Diagnostic = struct {
    severity: Severity,
    message: []const u8,
    range: struct { startByte: u32, endByte: u32 },
    code: ?[]const u8 = null,
};
pub const Task = struct { id: []const u8, label: []const u8, root: []const u8, kind: enum { @"zig.build" } = .@"zig.build" };
pub const Capability = enum {
    @"commands:execute",
    @"tasks:provide",
    @"documents:read",
    @"diagnostics:publish",
    @"notifications:show",
    @"output:write",

    pub fn name(self: Capability) []const u8 {
        return @tagName(self);
    }
};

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

pub const Empty = struct {};
pub const Request = struct { id: u64, method: []const u8, params: Value };
pub const Frame = union(enum) {
    request: Request,
    notification: struct { method: []const u8, params: Value },
    result: struct { id: u64, value: Value },
    failure: struct { id: ?u64, code: Code },
};

pub const Message = struct {
    parsed: std.json.Parsed(Value),
    frame: Frame,

    pub fn deinit(self: *Message) void {
        self.parsed.deinit();
        self.* = undefined;
    }
};

pub fn decode(a: std.mem.Allocator, bytes: []const u8) !Message {
    try checkJson(bytes);
    const parsed = std.json.parseFromSlice(Value, a, bytes, .{ .allocate = .alloc_always, .duplicate_field_behavior = .@"error" }) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return error.MalformedJson,
    };
    errdefer parsed.deinit();
    return .{ .parsed = parsed, .frame = try envelope(parsed.value) };
}

fn checkJson(bytes: []const u8) !void {
    if (bytes.len > limits.messageBytes) return error.FrameTooLarge;
    if (!std.unicode.utf8ValidateSlice(bytes) or std.mem.startsWith(u8, bytes, "\xef\xbb\xbf")) return error.MalformedJson;
    var depth: usize = 0;
    var in_string = false;
    var escaped = false;
    for (bytes) |byte| {
        if (in_string) {
            if (escaped) {
                escaped = false;
            } else if (byte == '\\') {
                escaped = true;
            } else if (byte == '"') in_string = false;
            continue;
        }
        switch (byte) {
            '"' => in_string = true,
            '{', '[' => {
                depth += 1;
                if (depth > limits.jsonDepth) return error.InvalidEnvelope;
            },
            '}', ']' => depth -|= 1,
            else => {},
        }
    }
}

fn envelope(value: Value) !Frame {
    if (value != .object) return error.InvalidEnvelope;
    const object = value.object;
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
    if (object.get("result")) |result| return .{ .result = .{ .id = id(raw) orelse return error.InvalidEnvelope, .value = result } };
    const failure = object.get("error") orelse return error.InvalidEnvelope;
    const request_id = if (raw == .null) null else id(raw) orelse return error.InvalidEnvelope;
    if (failure != .object or failure.object.count() != 2) return error.InvalidEnvelope;
    const number = failure.object.get("code") orelse return error.InvalidEnvelope;
    const message = failure.object.get("message") orelse return error.InvalidEnvelope;
    if (number != .integer or message != .string or !text(message.string, 160)) return error.InvalidEnvelope;
    const code = std.enums.fromInt(Code, number.integer) orelse return error.InvalidEnvelope;
    if (request_id == null and code != .parse_error and code != .invalid_request) return error.InvalidEnvelope;
    if (request_id != null and code == .parse_error) return error.InvalidEnvelope;
    return .{ .failure = .{ .id = request_id, .code = code } };
}

pub fn shape(comptime T: type, a: std.mem.Allocator, value: Value) !T {
    return std.json.parseFromValueLeaky(T, a, value, .{}) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return error.InvalidParams,
    };
}

pub fn id(raw: Value) ?u64 {
    return if (raw == .integer and raw.integer > 0 and raw.integer <= max_id) @intCast(raw.integer) else null;
}

pub fn validLimits(value: Value) bool {
    if (value != .object or value.object.count() != @typeInfo(@TypeOf(limits)).@"struct".fields.len) return false;
    inline for (@typeInfo(@TypeOf(limits)).@"struct".fields) |field| {
        const entry = value.object.get(field.name) orelse return false;
        if (entry != .integer or entry.integer != @field(limits, field.name)) return false;
    }
    return true;
}

pub fn validMetadata(value: Value) bool {
    if (value != .object or value.object.count() > 8) return false;
    for (value.object.keys(), value.object.values()) |key, item| {
        if (key.len > 32 or !std.mem.startsWith(u8, key, "x-") or !token(key[2..])) return false;
        switch (item) {
            .string => |s| if (s.len != 0 and !text(s, 128)) return false,
            .integer => |n| if (n < 0 or n > 2147483647) return false,
            .bool, .null => {},
            else => return false,
        }
    }
    return true;
}

pub fn text(bytes: []const u8, bound: usize) bool {
    if (bytes.len == 0 or bytes.len > 4 * bound or !std.unicode.utf8ValidateSlice(bytes)) return false;
    for (bytes) |byte| if (std.ascii.isControl(byte)) return false;
    return (std.unicode.utf8CountCodepoints(bytes) catch unreachable) <= bound;
}

pub fn rootId(bytes: []const u8) bool {
    if (bytes.len == 0 or bytes.len > 64) return false;
    for (bytes) |byte| if (!std.ascii.isAlphanumeric(byte) and byte != '-' and byte != '_') return false;
    return true;
}

fn token(bytes: []const u8) bool {
    if (bytes.len == 0 or !std.ascii.isLower(bytes[0])) return false;
    for (bytes[1..]) |byte| if (!std.ascii.isLower(byte) and !std.ascii.isDigit(byte) and byte != '-') return false;
    return true;
}

pub fn capabilityToken(bytes: []const u8) bool {
    if (bytes.len > 64) return false;
    const split = std.mem.indexOfScalar(u8, bytes, ':') orelse return false;
    return token(bytes[0..split]) and token(bytes[split + 1 ..]);
}

pub fn validDocument(doc: Document) bool {
    if (doc.version == 0 or doc.version > max_id or !rootId(doc.root) or doc.path.len > 1024 or !text(doc.path, 1024)) return false;
    if (std.mem.indexOfAny(u8, doc.path, "\\:") != null) return false;
    var segments = std.mem.splitScalar(u8, doc.path, '/');
    while (segments.next()) |part| if (part.len == 0 or eq(part, ".") or eq(part, "..")) return false;
    return true;
}

pub fn sameDocument(lhs: Document, rhs: Document) bool {
    return lhs.version == rhs.version and eq(lhs.root, rhs.root) and eq(lhs.path, rhs.path);
}

pub fn validIdentity(identity: Identity) bool {
    if (identity.id.len > 96 or !validVersion(identity.version)) return false;
    var segments = std.mem.splitScalar(u8, identity.id, '.');
    var count: usize = 0;
    while (segments.next()) |part| : (count += 1) {
        if (!token(part) or part[part.len - 1] == '-' or std.mem.indexOf(u8, part, "--") != null) return false;
    }
    return count >= 2;
}

pub fn validVersion(version: []const u8) bool {
    if (version.len < 5 or version.len > 64) return false;
    const build = std.mem.indexOfScalar(u8, version, '+');
    const release = version[0 .. build orelse version.len];
    if (build) |index| if (!suffix(version[index + 1 ..], false)) return false;
    const prerelease = std.mem.indexOfScalar(u8, release, '-');
    if (prerelease) |index| if (!suffix(release[index + 1 ..], true)) return false;
    var parts = std.mem.splitScalar(u8, release[0 .. prerelease orelse release.len], '.');
    for (0..3) |_| {
        const part = parts.next() orelse return false;
        if (part.len == 0 or (part.len > 1 and part[0] == '0')) return false;
        for (part) |byte| if (!std.ascii.isDigit(byte)) return false;
    }
    return parts.next() == null;
}

fn suffix(value: []const u8, prerelease: bool) bool {
    var parts = std.mem.splitScalar(u8, value, '.');
    while (parts.next()) |part| {
        if (part.len == 0) return false;
        var numeric = true;
        for (part) |byte| {
            if (!std.ascii.isAlphanumeric(byte) and byte != '-') return false;
            numeric = numeric and std.ascii.isDigit(byte);
        }
        if (prerelease and numeric and part.len > 1 and part[0] == '0') return false;
    }
    return true;
}

pub fn ownedId(identity: Identity, value: []const u8) bool {
    if (value.len <= identity.id.len or value.len > 120 or value[identity.id.len] != '.' or !std.mem.startsWith(u8, value, identity.id)) return false;
    var segments = std.mem.splitScalar(u8, value[identity.id.len + 1 ..], '.');
    while (segments.next()) |part| {
        if (part.len == 0 or !std.ascii.isAlphabetic(part[0])) return false;
        for (part[1..]) |byte| if (!std.ascii.isAlphanumeric(byte) and byte != '_' and byte != '-') return false;
    }
    return true;
}

pub fn includes(haystack: []const []const u8, needle: []const u8) bool {
    for (haystack) |value| if (eq(value, needle)) return true;
    return false;
}

pub fn eq(lhs: []const u8, rhs: []const u8) bool {
    return std.mem.eql(u8, lhs, rhs);
}
