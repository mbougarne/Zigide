//! A wire-only native peer used to verify the supervisor against real pipes.
const std = @import("std");
const framing = @import("adapters").framing;
const Value = std.json.Value;
const Empty = struct {};
const Mode = enum { healthy, denied_read, crash_always, bad_identity, bad_grants, bad_protocol, startup_timeout, shutdown_timeout, cancel, ignore_cancel, wrong_result };

const Peer = struct {
    init: std.process.Init,
    decoder: framing.Decoder,
    buffer: [4096]u8 = undefined,
    start: usize = 0,
    end: usize = 0,

    fn send(self: *Peer, object: anytype) !void {
        const a = self.init.gpa;
        const raw = try std.json.Stringify.valueAlloc(a, object, .{});
        defer a.free(raw);
        const frame = try framing.encode(a, raw, .{});
        defer a.free(frame);
        try std.Io.File.stdout().writeStreamingAll(self.init.io, frame);
    }

    fn next(self: *Peer) !std.json.Parsed(Value) {
        const a = self.init.gpa;
        while (true) {
            if (self.start < self.end) {
                const result = try self.decoder.feed(self.buffer[self.start..self.end]);
                self.start += result.consumed;
                if (result.payload) |bytes| {
                    defer a.free(bytes);
                    return std.json.parseFromSlice(Value, a, bytes, .{ .allocate = .alloc_always });
                }
            }
            self.end = try std.Io.File.stdin().readStreaming(self.init.io, &.{&self.buffer});
            self.start = 0;
            if (self.end == 0) return error.EndOfStream;
        }
    }

    fn reply(self: *Peer, id: i64, value: anytype) !void {
        try self.send(.{ .jsonrpc = "2.0", .id = id, .result = value });
    }

    fn call(self: *Peer, id: u64, method: []const u8, params: anytype) !std.json.Parsed(Value) {
        try self.send(.{ .jsonrpc = "2.0", .id = id, .method = method, .params = params });
        const result = try self.next();
        errdefer result.deinit();
        if (result.value.object.get("id").?.integer != id) return error.WrongResponse;
        return result;
    }
};

const arabic = @embedFile("arabic_sample");
const Document = struct { root: []const u8, path: []const u8, version: u64 };

fn arabicCalls(peer: *Peer, doc: Document, first: u64) !void {
    const stderr_block = "fixture-private-stderr\n" ** 1024;
    try std.Io.File.stderr().writeStreamingAll(peer.init.io, stderr_block);
    {
        var result = try peer.call(first, "document/read", .{ .document = doc });
        defer result.deinit();
        if (!std.mem.eql(u8, result.value.object.get("result").?.object.get("text").?.string, arabic)) return error.ArabicTextChanged;
    }
    {
        var result = try peer.call(first + 1, "document/read", .{ .document = .{ .root = doc.root, .path = doc.path, .version = doc.version + 1 } });
        defer result.deinit();
        try expectCode(result.value, -32005);
    }
    const start = std.mem.indexOf(u8, arabic, "نص").?;
    const diagnostic = .{ .severity = "warning", .message = "نتيجة عربية", .range = .{ .startByte = start, .endByte = start + "نص".len } };
    {
        var result = try peer.call(first + 2, "diagnostics/publish", .{ .document = doc, .diagnostics = .{diagnostic} });
        defer result.deinit();
        if (result.value.object.get("result") == null) return error.DiagnosticRejected;
    }
    {
        var result = try peer.call(first + 3, "diagnostics/publish", .{ .document = doc, .diagnostics = .{.{
            .severity = "warning",
            .message = "نص",
            .range = .{ .startByte = start + 1, .endByte = start + "نص".len },
        }} });
        defer result.deinit();
        try expectCode(result.value, -32602);
    }
    for (4..48) |offset| {
        var result = try peer.call(first + offset, "output/write", .{ .line = "مخرجات عربية" });
        defer result.deinit();
        if (result.value.object.get("result") == null) return error.OutputRejected;
    }
    try peer.send(.{ .jsonrpc = "2.0", .id = first + 47, .method = "output/write", .params = .{ .line = "duplicate-effect" } });
    {
        var result = try peer.call(first + 48, "unknown/method", Empty{});
        defer result.deinit();
        try expectCode(result.value, -32601);
    }
    {
        var result = try peer.call(first + 49, "notification/show", .{ .severity = "information", .message = "تم" });
        defer result.deinit();
        if (result.value.object.get("result") == null) return error.NoticeRejected;
    }
}

fn expectCode(value: Value, code: i64) !void {
    if ((value.object.get("error") orelse return error.ExpectedError).object.get("code").?.integer != code) return error.WrongError;
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len == 2 and std.mem.eql(u8, args[1], "--descendant"))
        return std.Io.sleep(init.io, .fromSeconds(60), .awake);
    if (init.environ_map.count() != 1 or !std.mem.eql(u8, init.environ_map.get("PATH") orelse "", "/usr/bin:/bin"))
        return error.EnvironmentLeak;
    const dir = std.Io.Dir.cwd();
    const bytes = try dir.readFileAlloc(init.io, "mode", init.arena.allocator(), .limited(80));
    const mode = std.meta.stringToEnum(Mode, bytes) orelse return error.InvalidFixtureMode;
    const first = if (dir.access(init.io, "first-pid", .{})) |_| false else |err| switch (err) {
        error.FileNotFound => true,
        else => return err,
    };
    var buffer: [32]u8 = undefined;
    const pid = try std.fmt.bufPrint(&buffer, "{d}", .{std.c.getpid()});
    if (first) try dir.writeFile(init.io, .{ .sub_path = "first-pid", .data = pid });
    try dir.writeFile(init.io, .{ .sub_path = "last-pid", .data = pid });
    if (mode == .startup_timeout) return std.Io.sleep(init.io, .fromSeconds(60), .awake);

    var peer: Peer = .{ .init = init, .decoder = framing.Decoder.init(init.gpa, .{}) };
    defer peer.decoder.deinit();
    {
        var request = try peer.next();
        defer request.deinit();
        if (!std.mem.eql(u8, request.value.object.get("method").?.string, "initialize")) return error.Sequence;
        const params = request.value.object.get("params").?.object;
        if (params.get("limits").?.object.get("cancelGraceMs").?.integer != 250) return error.BadLimits;
        const extension = params.get("extension").?;
        const package_id: []const u8 = if (mode == .bad_identity) "example.other" else extension.object.get("id").?.string;
        try peer.reply(request.value.object.get("id").?.integer, .{
            .extension = .{ .id = package_id, .version = extension.object.get("version").?.string },
            .protocol = .{ .major = @as(u16, if (mode == .bad_protocol) 2 else 1), .minor = 0 },
            .accepted = if (mode == .bad_grants) Value{ .array = std.json.Array.init(init.gpa) } else params.get("offered").?,
        });
    }
    {
        var notice = try peer.next();
        defer notice.deinit();
        if (!std.mem.eql(u8, notice.value.object.get("method").?.string, "initialized")) return error.Sequence;
    }
    var cancelled_id: ?i64 = null;
    var stopped = false;
    var next_peer_id: u64 = 1;
    while (true) {
        var request = try peer.next();
        defer request.deinit();
        const method = request.value.object.get("method").?.string;
        const id = request.value.object.get("id");
        if (std.mem.eql(u8, method, "command/execute")) {
            if (mode == .crash_always) {
                try std.posix.kill(std.c.getpid(), .KILL);
                unreachable;
            }
            if (mode == .cancel or mode == .ignore_cancel) {
                cancelled_id = id.?.integer;
                try dir.writeFile(init.io, .{ .sub_path = "command-seen", .data = "pending" });
                continue;
            }
            if (mode == .healthy) {
                const params = request.value.object.get("params").?.object;
                const document = params.get("document") orelse return error.MissingDocument;
                const reference = try std.json.parseFromValue(Document, init.gpa, document, .{});
                defer reference.deinit();
                try arabicCalls(&peer, reference.value, next_peer_id);
                next_peer_id += 50;
            } else if (mode == .denied_read) {
                var result = try peer.call(next_peer_id, "document/read", .{ .document = .{ .root = "workspace", .path = "src/نص.zig", .version = 1 } });
                defer result.deinit();
                try expectCode(result.value, -32003);
                next_peer_id += 1;
            }
            if (mode == .wrong_result) {
                try peer.reply(id.?.integer, .{ .unexpected = true });
            } else try peer.reply(id.?.integer, Empty{});
            try peer.reply(id.?.integer, Empty{});
            try dir.writeFile(init.io, .{ .sub_path = "command-ok", .data = "complete" });
        } else if (std.mem.eql(u8, method, "task/provide")) {
            const params = request.value.object.get("params").?.object;
            try peer.reply(id.?.integer, .{ .tasks = .{.{ .id = params.get("provider").?.string, .label = "بناء", .root = params.get("root").?.string, .kind = "zig.build" }} });
        } else if (std.mem.eql(u8, method, "$/cancelRequest")) {
            if (mode != .cancel) continue;
            try peer.reply(cancelled_id orelse return error.MissingCommand, Empty{});
            cancelled_id = null;
            try dir.writeFile(init.io, .{ .sub_path = "cancel-seen", .data = "cancelled" });
        } else if (std.mem.eql(u8, method, "shutdown")) {
            if (mode == .shutdown_timeout) {
                const descendant = try std.process.spawn(init.io, .{ .argv = &.{ args[0], "--descendant" }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore });
                const descendant_pid = try std.fmt.bufPrint(&buffer, "{d}", .{descendant.id.?});
                try dir.writeFile(init.io, .{ .sub_path = "descendant-pid", .data = descendant_pid });
                return std.Io.sleep(init.io, .fromSeconds(60), .awake);
            }
            try peer.reply(id.?.integer, null);
            stopped = true;
        } else if (std.mem.eql(u8, method, "exit") and stopped) {
            return dir.writeFile(init.io, .{ .sub_path = "graceful", .data = "exit" });
        } else return error.Sequence;
    }
}
