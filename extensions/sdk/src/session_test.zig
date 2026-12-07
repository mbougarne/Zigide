const std = @import("std");
const sdk = @import("sdk.zig");
const wire = @import("wire.zig");
const a = std.testing.allocator;
const Empty = struct {};
const identity: sdk.Identity = .{ .id = "example.sdk-test", .version = "0.1.0" };
const doc: sdk.Document = .{ .root = "workspace", .path = "src/نص.zig", .version = 1 };
const text = "// نص عربي\n";
const all_perms: []const []const u8 = &.{ "commands:execute", "tasks:provide", "documents:read", "diagnostics:publish", "notifications:show", "output:write" };

const Script = struct {
    a: std.mem.Allocator,
    fragments: std.ArrayList(sdk.testing.Fragment) = .empty,

    fn deinit(self: *Script) void {
        for (self.fragments.items) |fragment| self.a.free(fragment.bytes);
        self.fragments.deinit(self.a);
    }

    fn frame(self: *Script, after: usize, payload: anytype) !void {
        const body = try std.json.Stringify.valueAlloc(self.a, payload, .{ .emit_null_optional_fields = false });
        defer self.a.free(body);
        try self.raw(after, body);
    }

    fn raw(self: *Script, after: usize, body: []const u8) !void {
        const bytes = try sdk.framing.encode(self.a, body, .{});
        errdefer self.a.free(bytes);
        try self.fragments.append(self.a, .{ .bytes = bytes, .after_write = after });
    }

    fn initialize(self: *Script, options: sdk.Options, offered: []const []const u8, version: sdk.Protocol) !void {
        const Metadata = struct { @"x-origin": []const u8 };
        try self.request(0, 1, "initialize", .{
            .ide = .{ .name = "Zigide", .version = "0.0.0" },
            .protocol = version,
            .extension = options.identity,
            .declared = options.declared,
            .required = options.required,
            .offered = offered,
            .roots = .{.{ .id = doc.root, .name = "مشروع" }},
            .limits = sdk.limits,
            .metadata = if (version.minor > wire.supported.minor) @as(?Metadata, .{ .@"x-origin" = "توافق" }) else null,
        });
    }

    fn request(self: *Script, after: usize, id: u64, method: []const u8, params: anytype) !void {
        try self.frame(after, .{ .jsonrpc = "2.0", .id = id, .method = method, .params = params });
    }

    fn note(self: *Script, after: usize, method: []const u8, params: anytype) !void {
        try self.frame(after, .{ .jsonrpc = "2.0", .method = method, .params = params });
    }

    fn result(self: *Script, after: usize, id: u64, value: anytype) !void {
        try self.frame(after, .{ .jsonrpc = "2.0", .id = id, .result = value });
    }
};

const Output = struct {
    decoder: sdk.framing.Decoder,
    remaining: []const u8,

    fn init(bytes: []const u8) Output {
        return .{ .decoder = sdk.framing.Decoder.init(a, .{}), .remaining = bytes };
    }

    fn next(self: *Output) !wire.Message {
        const chunk = try self.decoder.feed(self.remaining);
        self.remaining = self.remaining[chunk.consumed..];
        const payload = chunk.payload orelse return error.MissingFrame;
        defer a.free(payload);
        return wire.decode(a, payload);
    }

    fn success(self: *Output, id: u64) !void {
        var msg = try self.next();
        defer msg.deinit();
        try std.testing.expectEqual(id, msg.frame.result.id);
    }

    fn reject(self: *Output, id: ?u64, code: sdk.Code) !void {
        var msg = try self.next();
        defer msg.deinit();
        try std.testing.expectEqual(id, msg.frame.failure.id);
        try std.testing.expectEqual(code, msg.frame.failure.code);
    }

    fn request(self: *Output, method: []const u8) !wire.Message {
        var msg = try self.next();
        errdefer msg.deinit();
        try std.testing.expectEqualStrings(method, msg.frame.request.method);
        return msg;
    }
};

fn inspect(ctx: *sdk.Context, document: ?sdk.Document) !void {
    const current = document orelse return error.InvalidParams;
    try std.testing.expectEqualStrings("مشروع", ctx.roots()[0].name);
    try std.testing.expectEqual(@as(u16, 0), ctx.version().minor);
    const read = try ctx.readDocument(current, a);
    defer a.free(read);
    try std.testing.expectEqualStrings(text, read);
    const start: u32 = @intCast(std.mem.indexOf(u8, read, "نص").?);
    try ctx.publishDiagnostics(current, &.{.{
        .severity = .warning,
        .message = "نتيجة عربية",
        .range = .{ .startByte = start, .endByte = start + @as(u32, "نص".len) },
    }});
    try ctx.notify(.information, "تم");
    try ctx.output("أهلًا من Zig");
}

fn tasks(context: *sdk.Context, root: sdk.Root) ![]const sdk.Task {
    const rows = try context.allocator.alloc(sdk.Task, 1);
    rows[0] = .{ .id = "example.sdk-test.build", .label = "بناء", .root = root.id };
    return rows;
}

test "typed Arabic read, publication, notification, output and task results use the v1 dialogue" {
    const options: sdk.Options = .{
        .identity = identity,
        .declared = all_perms,
        .required = &.{"documents:read"},
        .commands = &.{.{ .id = "example.sdk-test.inspect", .run = inspect }},
        .task_providers = &.{.{ .id = "example.sdk-test.offer", .run = tasks }},
    };
    var script: Script = .{ .a = a };
    defer script.deinit();
    try script.initialize(options, all_perms, .{ .major = 1, .minor = 4 });
    try script.note(1, "initialized", Empty{});
    try script.request(1, 2, "command/execute", .{ .command = "example.sdk-test.inspect", .document = doc });
    try script.result(2, 1, .{ .document = doc, .text = text });
    try script.result(3, 2, Empty{});
    try script.result(4, 3, Empty{});
    try script.result(5, 4, Empty{});
    try script.request(6, 3, "task/provide", .{ .provider = "example.sdk-test.offer", .root = doc.root });
    try script.request(7, 4, "shutdown", Empty{});
    try script.note(8, "exit", Empty{});
    var io: sdk.testing.Memory = .{ .allocator = a, .input = script.fragments.items };
    defer io.deinit();
    var worker = try sdk.Session.init(a, io.transport(), options);
    defer worker.deinit();
    try worker.run();

    var output = Output.init(io.output.items);
    defer output.decoder.deinit();
    try output.success(1);
    var read = try output.request("document/read");
    defer read.deinit();
    try std.testing.expectEqualStrings(doc.path, read.frame.request.params.object.get("document").?.object.get("path").?.string);
    var diagnostic = try output.request("diagnostics/publish");
    defer diagnostic.deinit();
    const mark = diagnostic.frame.request.params.object.get("diagnostics").?.array.items[0].object;
    const range = mark.get("range").?.object;
    const start: usize = @intCast(range.get("startByte").?.integer);
    const end: usize = @intCast(range.get("endByte").?.integer);
    try std.testing.expectEqualStrings("نص", text[start..end]);
    try std.testing.expect(mark.get("code") == null);
    var notice = try output.request("notification/show");
    defer notice.deinit();
    var line = try output.request("output/write");
    defer line.deinit();
    try output.success(2);
    var task = try output.next();
    defer task.deinit();
    try std.testing.expectEqualStrings("بناء", task.frame.result.value.object.get("tasks").?.array.items[0].object.get("label").?.string);
    try output.success(4);
    try std.testing.expectEqual(@as(usize, 0), output.remaining.len);
}

fn waitOnRead(ctx: *sdk.Context, document: ?sdk.Document) !void {
    const bytes = try ctx.readDocument(document orelse return error.InvalidParams, ctx.allocator);
    _ = bytes;
    return error.UnexpectedRead;
}

test "cooperative cancellation retires an in-flight request and a queued command exactly once" {
    const options: sdk.Options = .{ .identity = identity, .declared = all_perms, .commands = &.{.{ .id = "example.sdk-test.wait", .run = waitOnRead }} };
    var script: Script = .{ .a = a };
    defer script.deinit();
    try script.initialize(options, all_perms, .{ .major = 1, .minor = 0 });
    try script.note(1, "initialized", Empty{});
    try script.request(1, 2, "command/execute", .{ .command = "example.sdk-test.wait", .document = doc });
    try script.request(2, 3, "command/execute", .{ .command = "example.sdk-test.wait", .document = doc });
    try script.note(2, "$/cancelRequest", .{ .id = 3 });
    try script.note(3, "$/cancelRequest", .{ .id = 2 });
    try script.result(5, 1, .{ .document = doc, .text = text });
    try script.request(5, 4, "shutdown", Empty{});
    try script.note(6, "exit", Empty{});
    var io: sdk.testing.Memory = .{ .allocator = a, .input = script.fragments.items };
    defer io.deinit();
    var worker = try sdk.Session.init(a, io.transport(), options);
    defer worker.deinit();
    try worker.run();

    var output = Output.init(io.output.items);
    defer output.decoder.deinit();
    try output.success(1);
    var request = try output.request("document/read");
    defer request.deinit();
    try output.reject(3, .cancelled);
    var cancellation = try output.next();
    defer cancellation.deinit();
    try std.testing.expectEqualStrings("$/cancelRequest", cancellation.frame.notification.method);
    try std.testing.expectEqual(@as(i64, 1), cancellation.frame.notification.params.object.get("id").?.integer);
    try output.reject(2, .cancelled);
    try output.success(4);
    try std.testing.expectEqual(@as(usize, 0), output.remaining.len);
}

test "unsupported protocol and missing grants terminate initialization before handlers run" {
    const options: sdk.Options = .{ .identity = identity, .declared = all_perms, .required = &.{"documents:read"} };
    const cases = [_]struct { major: u16, code: sdk.Code, failure: anyerror }{
        .{ .major = 2, .code = .incompatible, .failure = error.IncompatibleProtocol },
        .{ .major = 1, .code = .required_grant, .failure = error.RequiredGrantUnavailable },
    };
    for (cases) |case| {
        var script: Script = .{ .a = a };
        defer script.deinit();
        try script.initialize(options, &.{}, .{ .major = case.major, .minor = 0 });
        var io: sdk.testing.Memory = .{ .allocator = a, .input = script.fragments.items };
        defer io.deinit();
        var worker = try sdk.Session.init(a, io.transport(), options);
        defer worker.deinit();
        try std.testing.expectError(case.failure, worker.run());
        var output = Output.init(io.output.items);
        defer output.decoder.deinit();
        try output.reject(1, case.code);
        try std.testing.expectEqual(@as(usize, 0), output.remaining.len);
    }
}

test "malformed JSON is bounded and closed stdout and truncated framing release resources" {
    const options: sdk.Options = .{ .identity = identity, .declared = &.{} };
    var script: Script = .{ .a = a };
    defer script.deinit();
    try script.raw(0, "{");
    try script.initialize(options, &.{}, .{ .major = 1, .minor = 0 });
    {
        var io: sdk.testing.Memory = .{ .allocator = a, .input = script.fragments.items, .fail_write_after = 1 };
        defer io.deinit();
        var worker = try sdk.Session.init(a, io.transport(), options);
        defer worker.deinit();
        try std.testing.expectError(error.PeerClosed, worker.run());
        var output = Output.init(io.output.items);
        defer output.decoder.deinit();
        try output.reject(null, .parse_error);
    }
    var io: sdk.testing.Memory = .{ .allocator = a, .input = &.{.{ .bytes = "Content-Length: 4\r\n\r\n{" }} };
    defer io.deinit();
    var worker = try sdk.Session.init(a, io.transport(), options);
    defer worker.deinit();
    try std.testing.expectError(error.TruncatedBody, worker.run());
    try std.testing.expectEqual(@as(usize, 0), io.writes);
}

fn runLifecycle(allocator: std.mem.Allocator) !void {
    const options: sdk.Options = .{ .identity = identity, .declared = &.{} };
    var script: Script = .{ .a = a };
    defer script.deinit();
    try script.initialize(options, &.{}, .{ .major = 1, .minor = 0 });
    try script.note(1, "initialized", Empty{});
    try script.request(1, 2, "shutdown", Empty{});
    try script.note(2, "exit", Empty{});
    var io: sdk.testing.Memory = .{ .allocator = allocator, .input = script.fragments.items };
    defer io.deinit();
    var worker = try sdk.Session.init(allocator, io.transport(), options);
    defer worker.deinit();
    try worker.run();
}

test "allocator failures across frame and session ownership leak nothing" {
    try std.testing.checkAllAllocationFailures(a, runLifecycle, .{});
}

fn checkpoint(ctx: *sdk.Context, _: ?sdk.Document) !void {
    try ctx.checkCancelled();
}

test "an in-flight handler queues only the remaining calls and answers the excess with a limit error" {
    const options: sdk.Options = .{
        .identity = identity,
        .declared = &.{"commands:execute"},
        .commands = &.{.{ .id = "example.sdk-test.checkpoint", .run = checkpoint }},
    };
    const params = .{ .command = "example.sdk-test.checkpoint" };
    var script: Script = .{ .a = a };
    defer script.deinit();
    try script.initialize(options, options.declared, .{ .major = 1, .minor = 0 });
    try script.note(1, "initialized", Empty{});
    for (2..35) |request_id| try script.request(1, request_id, "command/execute", params);
    try script.request(34, 35, "shutdown", Empty{});
    try script.note(35, "exit", Empty{});
    var io: sdk.testing.Memory = .{ .allocator = a, .input = script.fragments.items };
    defer io.deinit();
    var worker = try sdk.Session.init(a, io.transport(), options);
    defer worker.deinit();
    try worker.run();
    var output = Output.init(io.output.items);
    defer output.decoder.deinit();
    try output.success(1);
    try output.reject(34, .limit);
    for (2..34) |id| try output.success(id);
    try output.success(35);
    try std.testing.expectEqual(@as(usize, 0), output.remaining.len);
}

test "a host read past the handler deadline receives cancellation and its late result is ignored" {
    const options: sdk.Options = .{ .identity = identity, .declared = all_perms, .commands = &.{.{ .id = "example.sdk-test.wait", .run = waitOnRead }} };
    var script: Script = .{ .a = a };
    defer script.deinit();
    try script.initialize(options, all_perms, .{ .major = 1, .minor = 0 });
    try script.note(1, "initialized", Empty{});
    try script.request(1, 2, "command/execute", .{ .command = "example.sdk-test.wait", .document = doc });
    try script.result(4, 1, .{ .document = doc, .text = text });
    try script.request(4, 3, "shutdown", Empty{});
    try script.note(5, "exit", Empty{});
    var io: sdk.testing.Memory = .{ .allocator = a, .input = script.fragments.items };
    defer io.deinit();
    var worker = try sdk.Session.init(a, io.transport(), options);
    defer worker.deinit();
    try worker.run();

    var output = Output.init(io.output.items);
    defer output.decoder.deinit();
    try output.success(1);
    var request = try output.request("document/read");
    defer request.deinit();
    var cancellation = try output.next();
    defer cancellation.deinit();
    try std.testing.expectEqualStrings("$/cancelRequest", cancellation.frame.notification.method);
    try output.reject(2, .deadline);
    try output.success(3);
    try std.testing.expectEqual(@as(usize, 0), output.remaining.len);
}
