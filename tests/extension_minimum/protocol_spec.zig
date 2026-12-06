//! Contract fixtures for the published format. The production host is
//! qualified separately against the exit suite.
const std = @import("std");
const adapters = @import("adapters");
const Value = std.json.Value;

const fixtures = @embedFile("extension_fixtures");
const compatibility = @embedFile("extension_compatibility");
const manifest_schema = @embedFile("extension_manifest_schema");
const arabic_source = @embedFile("extension_arabic_source");

const Version = struct { major: u16, minor: u16 };
const Case = struct {
    name: []const u8,
    host: Version,
    extension: Version,
    declared: []const []const u8,
    required: []const []const u8,
    approved: []const []const u8,
    selected: ?Version = null,
    grants: []const []const u8 = &.{},
    @"error": ?i32 = null,
};
const Reply = union(enum) { selected: Version, rejected: i32 };

fn includes(values: []const []const u8, candidate: []const u8) bool {
    for (values) |entry| {
        if (std.mem.eql(u8, entry, candidate)) return true;
    }
    return false;
}

// Evaluate the fixture against the documented v1.0 negotiation rule.
fn negotiate(case: Case, known: []const []const u8, expected_grants: *std.ArrayList([]const u8)) !Reply {
    if (case.host.major != case.extension.major) return .{ .rejected = -32001 };
    for (case.required) |capability| {
        if (!includes(case.declared, capability)) return .{ .rejected = -32602 };
    }
    for (case.declared) |capability| {
        if (includes(known, capability) and includes(case.approved, capability)) {
            try expected_grants.append(std.testing.allocator, capability);
        }
    }
    for (case.required) |capability| {
        if (!includes(expected_grants.items, capability)) return .{ .rejected = -32002 };
    }
    return .{ .selected = .{ .major = case.host.major, .minor = @min(case.host.minor, case.extension.minor) } };
}

fn value(object: Value, key: []const u8) !Value {
    if (object != .object) return error.InvalidFixture;
    return object.object.get(key) orelse error.InvalidFixture;
}

test "v1 version and grants match the published compatibility cases" {
    const a = std.testing.allocator;
    const schema = try std.json.parseFromSlice(Value, a, manifest_schema, .{});
    defer schema.deinit();
    const entries = try value(try value(try value(schema.value, "$defs"), "knownCapability"), "enum");
    const known = try a.alloc([]const u8, entries.array.items.len);
    defer a.free(known);
    for (entries.array.items, known) |entry, *name| name.* = entry.string;
    const parsed = try std.json.parseFromSlice([]const Case, a, compatibility, .{});
    defer parsed.deinit();
    for (parsed.value) |case| {
        errdefer std.debug.print("compatibility case: {s}\n", .{case.name});
        var grants: std.ArrayList([]const u8) = .empty;
        defer grants.deinit(a);
        const reply = try negotiate(case, known, &grants);
        if (case.@"error") |code| {
            try std.testing.expectEqual(Reply{ .rejected = code }, reply);
        } else {
            try std.testing.expectEqualDeep(Reply{ .selected = case.selected.? }, reply);
            try std.testing.expectEqual(case.grants.len, grants.items.len);
            for (case.grants, grants.items) |expected, actual| try std.testing.expectEqualStrings(expected, actual);
        }
    }
}

fn roundTrip(message: Value, kind: adapters.rpc.Kind) !void {
    const a = std.testing.allocator;
    const json = try std.json.Stringify.valueAlloc(a, message, .{ .emit_null_optional_fields = true });
    defer a.free(json);
    const limits: adapters.framing.Limits = .{};
    const frame = try adapters.framing.encode(a, json, limits);
    defer a.free(frame);

    var decoder = adapters.framing.Decoder.init(a, limits);
    defer decoder.deinit();
    var offset: usize = 0;
    var delivered: usize = 0;
    while (offset < frame.len) {
        const result = try decoder.feed(frame[offset..@min(offset + 17, frame.len)]);
        offset += result.consumed;
        if (result.payload) |body| {
            defer a.free(body);
            try std.testing.expectEqualStrings(json, body);
            var decoded = try adapters.rpc.decode(a, body, limits.payload);
            defer decoded.deinit();
            try std.testing.expectEqual(kind, decoded.kind);
            delivered += 1;
        }
    }
    try decoder.finish();
    try std.testing.expectEqual(@as(usize, 1), delivered);
}

test "published RPC cases frame correctly and preserve the Arabic document and diagnostic bytes" {
    const a = std.testing.allocator;
    const parsed = try std.json.parseFromSlice(Value, a, fixtures, .{});
    defer parsed.deinit();
    const groups = [_]struct { name: []const u8, kind: adapters.rpc.Kind }{
        .{ .name = "validRequests", .kind = .request },
        .{ .name = "validNotifications", .kind = .notification },
        .{ .name = "validResults", .kind = .result },
        .{ .name = "validErrors", .kind = .remote_error },
    };
    var saw_limits = false;
    var saw_arabic_result = false;
    var saw_arabic_range = false;
    for (groups) |group| {
        const rows = (try value(parsed.value, group.name)).array.items;
        for (rows) |row| {
            const message = if (group.kind == .result) try value(row, "message") else row;
            try roundTrip(message, group.kind);
            if (group.kind == .result and std.mem.eql(u8, (try value(row, "method")).string, "document/read")) {
                try std.testing.expectEqualStrings(arabic_source, (try value(try value(message, "result"), "text")).string);
                saw_arabic_result = true;
            }
            if (group.kind != .request) continue;
            const method = (try value(message, "method")).string;
            const params = try value(message, "params");
            if (std.mem.eql(u8, method, "diagnostics/publish")) {
                const items = (try value(params, "diagnostics")).array.items;
                const range = try value(items[0], "range");
                const start: usize = @intCast((try value(range, "startByte")).integer);
                const end: usize = @intCast((try value(range, "endByte")).integer);
                try std.testing.expect(start <= end and end <= arabic_source.len);
                try std.testing.expectEqualStrings("نص", arabic_source[start..end]);
                saw_arabic_range = true;
            } else if (std.mem.eql(u8, method, "initialize")) {
                const limits = try value(params, "limits");
                const framing: adapters.framing.Limits = .{};
                try std.testing.expectEqual(framing.header, @as(usize, @intCast((try value(limits, "headerBytes")).integer)));
                try std.testing.expectEqual(framing.payload, @as(usize, @intCast((try value(limits, "messageBytes")).integer)));
                saw_limits = true;
            }
        }
    }
    try std.testing.expect(saw_limits and saw_arabic_result and saw_arabic_range);
}

test "ZIT-178 and ZIT-179 SDK handshake and shutdown match the published v1 fixture" {
    const sdk = @import("extension_sdk");
    const a = std.testing.allocator;
    const parsed = try std.json.parseFromSlice(Value, a, fixtures, .{});
    defer parsed.deinit();
    const requests = (try value(parsed.value, "validRequests")).array.items;
    const notices = (try value(parsed.value, "validNotifications")).array.items;
    const published = [_]Value{
        try fixtureMethod(requests, "initialize"),
        try fixtureMethod(notices, "initialized"),
        try fixtureMethod(requests, "shutdown"),
        try fixtureMethod(notices, "exit"),
    };
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    const scratch = arena.allocator();
    const after_write = [_]usize{ 0, 1, 1, 2 };
    var input: [after_write.len]sdk.testing.Fragment = undefined;
    for (published, after_write, &input) |frame, after, *fragment| {
        const json = try std.json.Stringify.valueAlloc(scratch, frame, .{});
        fragment.* = .{ .bytes = try sdk.framing.encode(scratch, json, .{}), .after_write = after };
    }
    const parameters = try value(published[0], "params");
    const possible = (try value(parameters, "declared")).array.items;
    const offered = try scratch.alloc([]const u8, possible.len);
    for (possible, offered) |item, *name| name.* = item.string;
    var io: sdk.testing.Memory = .{ .allocator = a, .input = &input };
    defer io.deinit();
    var session = try sdk.Session.init(a, io.transport(), .{
        .identity = .{ .id = "example.arabic", .version = "0.1.0" },
        .declared = offered,
        .required = &.{"documents:read"},
    });
    defer session.deinit();
    try session.run();
    try std.testing.expectEqual(@as(usize, 2), io.writes);
    var decoder = sdk.framing.Decoder.init(scratch, .{});
    defer decoder.deinit();
    const chunk = try decoder.feed(io.output.items);
    const emitted = try std.json.parseFromSliceLeaky(Value, scratch, chunk.payload.?, .{});
    const fixture_results = (try value(parsed.value, "validResults")).array.items;
    const expected = try value(try fixtureMethod(fixture_results, "initialize"), "message");
    const Handshake = struct {
        jsonrpc: []const u8,
        id: u64,
        result: struct { extension: sdk.Identity, protocol: sdk.Protocol, accepted: []const []const u8 },
    };
    try std.testing.expectEqualDeep(
        try std.json.parseFromValueLeaky(Handshake, scratch, expected, .{}),
        try std.json.parseFromValueLeaky(Handshake, scratch, emitted, .{}),
    );
    const stop = try decoder.feed(io.output.items[chunk.consumed..]);
    const shutdown = try std.json.parseFromSliceLeaky(Value, scratch, stop.payload.?, .{});
    try std.testing.expectEqual(@as(i64, 8), (try value(shutdown, "id")).integer);
    try std.testing.expectEqual(Value.null, try value(shutdown, "result"));
}

fn fixtureMethod(rows: []const Value, method: []const u8) !Value {
    for (rows) |row| {
        if (std.mem.eql(u8, (try value(row, "method")).string, method)) return row;
    }
    return error.InvalidFixture;
}
