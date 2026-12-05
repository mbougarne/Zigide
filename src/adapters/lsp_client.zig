//! Application-thread owner of one local ZLS connection.
const std = @import("std");
const foundation = @import("foundation");
const ports = @import("ports");
const wire = @import("lsp_wire.zig");
const rpc = @import("protocol/rpc.zig");
const Pipe = @import("protocol/live_pipe.zig").Pipe;
const Build = @import("local_build.zig").Build;
const Executable = @import("zls_executable.zig");
const SystemClock = @import("clock.zig").SystemClock;

pub const Client = struct {
    a: std.mem.Allocator,
    io: std.Io,
    clock_adapter: SystemClock,
    phase: Phase = .stopped,
    failure: ?anyerror = null,
    version: ?[]const u8 = null,
    executable: ?[:0]u8 = null,
    root_uri: ?[]u8 = null,
    zig: ?[]u8 = null,
    home: ?[]u8 = null,
    temporary: ?[]u8 = null,
    probe_build: Build,
    pipe: ?Pipe = null,
    capability: wire.Capabilities = .{},
    documents: [max_documents]?Tracked = @splat(null),
    requests: rpc.Correlator = .{},
    control: ?rpc.Id = null,
    control_source: foundation.cancellation.Source = .{},
    pending_probe: ?Probe = null,
    probe_source: foundation.cancellation.Source = .{},
    outcome: ProbeOutcome = .idle,
    outcome_document: ?u64 = null,
    restart_allowed: bool = false,
    stop_wanted: bool = false,
    shutdown_acknowledged: bool = false,
    wake_at: i96 = 0,
    counters: Counters = .{},

    pub const Phase = enum { stopped, starting, initializing, ready, stopping, failed, restart_wait };
    pub const max_documents = 32;
    pub const max_document_bytes = 128 * 1024;
    pub const Counters = struct { opened: usize = 0, changed: usize = 0, saved: usize = 0, closed: usize = 0, cancelled: usize = 0, ignored: usize = 0 };
    pub const ProbeOutcome = union(enum) { idle, pending, symbols: usize, cancelled, timed_out, invalid_response, server_error };
    pub const Options = struct {
        root: []const u8,
        configured: ?[]const u8 = null,
        path: []const u8 = "",
        zig: ?[]const u8 = null,
        home: ?[]const u8 = null,
        temporary: ?[]const u8 = null,
    };
    pub const Document = struct { id: u64, path: []const u8, version: u64, saved: u64, bytes: []const u8, saved_bytes: []const u8 = "" };
    const Tracked = struct { id: u64, path: []u8, uri: []u8, version: u64, saved: u64, revision: u31, end: wire.Position };
    const Probe = struct { id: rpc.Id, document: u64, revision: u31 };

    pub fn init(a: std.mem.Allocator, io: std.Io) Client {
        return .{ .a = a, .io = io, .clock_adapter = .{ .io = io }, .probe_build = .{ .io = io } };
    }

    pub fn deinit(self: *Client) void {
        self.release();
        self.* = undefined;
    }

    pub fn busy(self: *const Client) bool {
        return switch (self.phase) {
            .stopped, .failed => false,
            else => true,
        };
    }

    pub fn start(self: *Client, options: Options) !void {
        if (self.busy()) return error.IllegalLanguageServerTransition;
        self.release();
        self.counters = .{};
        self.failure = null;
        self.version = null;
        self.outcome = .idle;
        self.restart_allowed = true;
        self.stop_wanted = false;
        self.phase = .starting;
        self.prepare(options) catch |err| self.fail(err);
    }

    fn prepare(self: *Client, options: Options) !void {
        self.root_uri = try wire.fileUri(self.a, options.root);
        self.executable = try Executable.resolve(self.a, self.io, options.configured, options.path, options.root);
        if (options.zig) |zig| self.zig = try self.a.dupe(u8, zig);
        if (options.home) |home| self.home = try self.a.dupe(u8, home);
        if (options.temporary) |temporary| self.temporary = try self.a.dupe(u8, temporary);
        try self.probe_build.startVersionProbe(self.executable.?);
    }

    pub fn stop(self: *Client) void {
        self.stop_wanted = true;
        switch (self.phase) {
            .starting, .restart_wait, .failed => self.finish(),
            .ready => self.beginShutdown() catch |err| self.fail(err),
            .stopped, .initializing, .stopping => {},
        }
    }

    fn beginShutdown(self: *Client) !void {
        self.cancelProbe();
        try self.drainCancellations();
        for (&self.documents) |*entry| {
            if (entry.*) |doc| {
                try self.note("textDocument/didClose", .{ .textDocument = .{ .uri = doc.uri } });
                self.counters.closed +|= 1;
            }
        }
        self.clearDocuments();
        self.phase = .stopping;
        self.shutdown_acknowledged = false;
        self.control = try self.request("shutdown", null, &self.control_source, 2);
        self.wake_at = self.now() + 3 * std.time.ns_per_s;
    }

    fn launch(self: *Client) !void {
        var env = std.process.Environ.Map.init(self.a);
        defer env.deinit();
        if (self.home) |home| try env.put("HOME", home);
        if (self.temporary) |temporary| try env.put("TMPDIR", temporary);
        try env.put("PATH", "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin");
        self.pipe = try Pipe.start(self.a, self.io, &.{ self.executable.?, "--log-file", "/dev/null", "--enable-stderr-logs" }, &env);
        self.phase = .initializing;
        const root = self.root_uri.?;
        self.control = try self.request("initialize", .{
            .processId = std.c.getpid(),
            .clientInfo = .{ .name = "Zigide" },
            .rootUri = root,
            .workspaceFolders = .{.{ .uri = root, .name = "Workspace" }},
            .capabilities = .{
                .general = .{ .positionEncodings = .{ "utf-8", "utf-16" } },
                .textDocument = .{ .documentSymbol = .{ .hierarchicalDocumentSymbolSupport = true } },
            },
            .initializationOptions = .{ .zig_exe_path = self.zig, .enable_build_on_save = false },
        }, &self.control_source, 8);
    }

    pub fn tick(self: *Client) void {
        self.step() catch |err| self.fail(err);
    }

    fn step(self: *Client) !void {
        switch (self.phase) {
            .stopped, .failed => return,
            .starting => {
                self.probe_build.tick();
                if (self.probe_build.child != null) return;
                self.version = try Executable.verifiedVersion(&self.probe_build);
                return self.launch();
            },
            .restart_wait => {
                if (self.now() >= self.wake_at) try self.launch();
                return;
            },
            .initializing, .ready, .stopping => {},
        }
        try self.drainCancellations();
        self.pipe.?.advance() catch |err| switch (err) {
            error.BrokenPipe => return error.ZlsExited,
            else => return err,
        };
        var budget: usize = 65536;
        for (0..32) |_| {
            const raw = (try self.pipe.?.receive(&budget)) orelse break;
            defer self.a.free(raw);
            try self.dispatch(raw);
            if (self.pipe == null) return;
        }
        const pipe = &self.pipe.?;
        if (try pipe.leaderExited()) {
            if (self.phase != .stopping or !self.shutdown_acknowledged) return error.ZlsExited;
            if (try pipe.reap()) |exit_code| {
                if (exit_code != 0) return error.ZlsUncleanShutdown;
                self.finish();
                return;
            }
        }
        if (self.phase == .stopping and self.now() >= self.wake_at) return error.ZlsShutdownTimeout;
    }

    fn request(self: *Client, method: []const u8, params: anytype, source: *foundation.cancellation.Source, comptime seconds: i96) !rpc.Id {
        const id = try self.requests.begin(.{ .cancellation = source.token(), .deadline = .{ .ns = self.now() + seconds * std.time.ns_per_s } }, self.clock());
        errdefer self.requests.abandon(id);
        if (@TypeOf(params) == @TypeOf(null)) {
            try self.send(.{ .jsonrpc = "2.0", .id = @intFromEnum(id), .method = method });
        } else {
            try self.send(.{ .jsonrpc = "2.0", .id = @intFromEnum(id), .method = method, .params = params });
        }
        return id;
    }

    fn note(self: *Client, method: []const u8, params: anytype) !void {
        try self.send(.{ .jsonrpc = "2.0", .method = method, .params = params });
    }

    fn send(self: *Client, value: anytype) !void {
        const raw = try std.json.Stringify.valueAlloc(self.a, value, .{});
        defer self.a.free(raw);
        try self.pipe.?.send(raw);
    }

    fn dispatch(self: *Client, raw: []const u8) !void {
        if (!wire.withinDepth(raw)) {
            self.counters.ignored +|= 1;
            return;
        }
        var message = rpc.decode(self.a, raw, 1024 * 1024) catch |err| switch (err) {
            error.InvalidMessage => {
                self.counters.ignored +|= 1;
                return;
            },
            else => return err,
        };
        defer message.deinit();
        const value = message.parsed.value;
        switch (message.kind) {
            .notification => return, // No inbound feature can mutate the workspace in this phase.
            .request => {
                const id = wire.field(value, "id").?;
                try self.send(.{ .jsonrpc = "2.0", .id = id, .@"error" = .{ .code = @as(i32, -32601), .message = "Method not supported" } });
                return;
            },
            else => {},
        }
        const disposition = self.requests.complete(message, self.clock());
        if (disposition == .ignored) {
            self.counters.ignored +|= 1;
            return;
        }
        const id = message.id().?;
        if (disposition == .cancelled or disposition == .timed_out) return self.cancelTerminal(id, disposition);
        if (self.control == id) {
            self.control = null;
            if (disposition != .result) return error.ZlsHandshakeRejected;
            const result = wire.field(value, "result").?;
            switch (self.phase) {
                .initializing => {
                    self.capability = try wire.capabilities(result);
                    try self.note("initialized", struct {}{});
                    self.phase = .ready;
                    if (self.stop_wanted) try self.beginShutdown();
                },
                .stopping => {
                    if (result != .null) return error.InvalidShutdownResult;
                    try self.send(.{ .jsonrpc = "2.0", .method = "exit" });
                    self.pipe.?.close_input = true;
                    self.shutdown_acknowledged = true;
                },
                else => return error.IllegalLanguageServerTransition,
            }
            return;
        }
        const probe = self.pending_probe orelse return;
        if (probe.id != id) return;
        self.pending_probe = null;
        self.probe_source = .{};
        if (disposition != .result) {
            self.outcome = .server_error;
            return;
        }
        const tracked = self.find(probe.document) orelse return;
        if (tracked.revision != probe.revision) return;
        const count = wire.countSymbols(wire.field(value, "result").?, tracked.uri, tracked.end) catch {
            self.outcome = .invalid_response;
            return;
        };
        self.outcome = .{ .symbols = count };
    }

    fn drainCancellations(self: *Client) !void {
        while (self.requests.poll(self.clock())) |done| try self.cancelTerminal(done.id, done.outcome);
    }

    fn cancelTerminal(self: *Client, id: rpc.Id, outcome: rpc.Outcome) !void {
        if (self.control == id) {
            self.control = null;
            return if (self.phase == .stopping) error.ZlsShutdownTimeout else error.ZlsStartupTimeout;
        }
        if (self.pending_probe) |probe| if (probe.id == id) {
            self.pending_probe = null;
            self.probe_source = .{};
            self.outcome = if (outcome == .cancelled) .cancelled else .timed_out;
            const bytes = try rpc.cancelPayload(self.a, id);
            defer self.a.free(bytes);
            try self.pipe.?.send(bytes);
            self.counters.cancelled +|= 1;
        };
    }

    pub fn cancelProbe(self: *Client) void {
        if (self.pending_probe != null) _ = self.probe_source.cancel();
    }

    fn cancelFor(self: *Client, document: u64) void {
        if (self.pending_probe) |probe| if (probe.document == document) self.cancelProbe();
        if (self.pending_probe == null and self.outcome_document == document) self.outcome = .idle;
    }

    pub fn observeDocument(self: *Client, id: u64, path: []const u8, version: u64) void {
        const tracked = self.find(id) orelse return;
        if (tracked.version != version or !std.mem.eql(u8, tracked.path, path)) self.cancelFor(id);
    }

    pub fn hasCurrentDocument(self: *Client, id: u64, path: []const u8, version: u64) bool {
        const tracked = self.find(id) orelse return false;
        return tracked.version == version and std.mem.eql(u8, tracked.path, path);
    }

    pub fn canProbe(self: *Client, id: u64) bool {
        return self.phase == .ready and self.capability.symbols and self.find(id) != null;
    }

    pub fn checkSymbols(self: *Client, document: u64) !void {
        if (!self.canProbe(document)) return error.SymbolsUnavailable;
        self.cancelProbe();
        try self.drainCancellations();
        const tracked = self.find(document).?;
        const id = try self.request("textDocument/documentSymbol", .{ .textDocument = .{ .uri = tracked.uri } }, &self.probe_source, 5);
        self.pending_probe = .{ .id = id, .document = document, .revision = tracked.revision };
        self.outcome_document = document;
        self.outcome = .pending;
    }

    pub fn endSync(self: *Client, present: []const u64) !void {
        if (self.phase != .ready) return;
        for (&self.documents) |*entry| {
            const tracked = entry.* orelse continue;
            if (std.mem.indexOfScalar(u64, present, tracked.id) == null) try self.closeDocument(entry);
        }
    }

    fn closeDocument(self: *Client, entry: *?Tracked) !void {
        const tracked = entry.*.?;
        self.cancelFor(tracked.id);
        try self.drainCancellations();
        try self.note("textDocument/didClose", .{ .textDocument = .{ .uri = tracked.uri } });
        self.a.free(tracked.uri);
        self.a.free(tracked.path);
        entry.* = null;
        self.counters.closed +|= 1;
    }

    pub fn wantsDocument(self: *Client, id: u64, path: []const u8, version: u64, saved: u64) bool {
        if (self.phase != .ready or !self.capability.open_close or self.pipe.?.queued() > 512 * 1024) return false;
        const known = self.find(id) orelse return true;
        return known.version != version or known.saved != saved or !std.mem.eql(u8, known.path, path);
    }

    pub fn wantsSavedText(self: *Client, id: u64, saved: u64) bool {
        if (self.capability.save != .text) return false;
        const tracked = self.find(id) orelse return false;
        return tracked.saved != saved;
    }

    pub fn sync(self: *Client, doc: Document) !void {
        if (!self.wantsDocument(doc.id, doc.path, doc.version, doc.saved)) return;
        if (doc.bytes.len > max_document_bytes or doc.saved_bytes.len > max_document_bytes) return error.DocumentTooLargeForZls;
        for (&self.documents) |*entry| {
            const known = entry.* orelse continue;
            if (known.id == doc.id and !std.mem.eql(u8, known.path, doc.path)) try self.closeDocument(entry);
        }
        if (self.find(doc.id)) |tracked| {
            if (tracked.version != doc.version) {
                self.cancelFor(doc.id);
                try self.drainCancellations();
                if (self.capability.change == .none) {
                    // A server without change notifications cannot safely
                    // answer for an edited open buffer.
                    const revision = try std.math.add(u31, tracked.revision, 1);
                    const end = try wire.endPosition(doc.bytes, self.capability.encoding);
                    try self.note("textDocument/didClose", .{ .textDocument = .{ .uri = tracked.uri } });
                    try self.note("textDocument/didOpen", .{ .textDocument = .{ .uri = tracked.uri, .languageId = language(doc.path), .version = revision, .text = doc.bytes } });
                    tracked.end = end;
                    tracked.revision = revision;
                } else {
                    const revision = try std.math.add(u31, tracked.revision, 1);
                    const end = try wire.endPosition(doc.bytes, self.capability.encoding);
                    const range: ?wire.Range = if (self.capability.change == .incremental) .{ .start = .{}, .end = tracked.end } else null;
                    const change = struct {
                        range: ?wire.Range,
                        text: []const u8,
                        pub fn jsonStringify(value: @This(), stream: anytype) !void {
                            try stream.beginObject();
                            if (value.range) |r| {
                                try stream.objectField("range");
                                try stream.write(r);
                            }
                            try stream.objectField("text");
                            try stream.write(value.text);
                            try stream.endObject();
                        }
                    }{ .range = range, .text = doc.bytes };
                    try self.note("textDocument/didChange", .{ .textDocument = .{ .uri = tracked.uri, .version = revision }, .contentChanges = .{change} });
                    tracked.revision = revision;
                    tracked.end = end;
                    self.counters.changed +|= 1;
                }
                tracked.version = doc.version;
            }
            if (tracked.saved != doc.saved) {
                switch (self.capability.save) {
                    .none => {},
                    .notification => try self.note("textDocument/didSave", .{ .textDocument = .{ .uri = tracked.uri } }),
                    .text => try self.note("textDocument/didSave", .{ .textDocument = .{ .uri = tracked.uri }, .text = doc.saved_bytes }),
                }
                if (self.capability.save != .none) self.counters.saved +|= 1;
                tracked.saved = doc.saved;
            }
            return;
        }
        for (&self.documents) |*entry| {
            if (entry.* != null) continue;
            const end = try wire.endPosition(doc.bytes, self.capability.encoding);
            const uri = try wire.fileUri(self.a, doc.path);
            errdefer self.a.free(uri);
            const root = self.root_uri.?;
            if (!std.mem.startsWith(u8, uri, root) or uri.len == root.len or (root[root.len - 1] != '/' and uri[root.len] != '/')) return error.InvalidDocumentPath;
            const path = try self.a.dupe(u8, doc.path);
            errdefer self.a.free(path);
            try self.note("textDocument/didOpen", .{ .textDocument = .{ .uri = uri, .languageId = language(doc.path), .version = @as(u31, 1), .text = doc.bytes } });
            entry.* = .{ .id = doc.id, .path = path, .uri = uri, .version = doc.version, .saved = doc.saved, .revision = 1, .end = end };
            self.counters.opened +|= 1;
            return;
        }
    }

    fn language(path: []const u8) []const u8 {
        return if (std.mem.endsWith(u8, path, ".zon")) "zon" else "zig";
    }

    fn find(self: *Client, id: u64) ?*Tracked {
        for (&self.documents) |*entry| if (entry.*) |*doc| {
            if (doc.id == id) return doc;
        };
        return null;
    }

    fn clock(self: *Client) foundation.clock.Clock {
        return self.clock_adapter.clock();
    }

    fn now(self: *Client) i96 {
        return self.clock().monotonic().ns;
    }

    fn clearDocuments(self: *Client) void {
        for (&self.documents) |*entry| {
            if (entry.*) |doc| {
                self.a.free(doc.uri);
                self.a.free(doc.path);
            }
            entry.* = null;
        }
    }

    fn closeConnection(self: *Client) void {
        self.probe_build.deinit();
        if (self.pipe) |*pipe| pipe.deinit();
        self.pipe = null;
        self.clearDocuments();
        self.requests.disconnect();
        self.control = null;
        self.pending_probe = null;
        self.probe_source = .{};
        self.control_source = .{};
        self.capability = .{};
        self.outcome = .idle;
        self.outcome_document = null;
    }

    fn release(self: *Client) void {
        self.closeConnection();
        if (self.executable) |path| self.a.free(path);
        if (self.root_uri) |uri| self.a.free(uri);
        if (self.zig) |path| self.a.free(path);
        if (self.home) |path| self.a.free(path);
        if (self.temporary) |path| self.a.free(path);
        self.executable = null;
        self.root_uri = null;
        self.zig = null;
        self.home = null;
        self.temporary = null;
    }

    fn finish(self: *Client) void {
        self.release();
        self.failure = null;
        self.phase = .stopped;
    }

    fn fail(self: *Client, err: anyerror) void {
        self.failure = err;
        if (err == error.ZlsExited and self.phase == .ready and self.restart_allowed and !self.stop_wanted) {
            self.closeConnection();
            self.restart_allowed = false;
            self.phase = .restart_wait;
            self.wake_at = self.now() + 500 * std.time.ns_per_ms;
        } else {
            self.release();
            self.phase = .failed;
        }
    }

    pub fn reportSyncFailure(self: *Client, err: anyerror) void {
        if (err != error.ServerBackpressure) self.fail(err);
    }

    pub fn status(self: *const Client) []const u8 {
        return switch (self.phase) {
            .stopped => "ZLS stopped",
            .starting => "Checking the ZLS executable…",
            .initializing => if (self.stop_wanted) "Waiting to stop ZLS…" else "Initializing ZLS…",
            .ready => "ZLS ready",
            .stopping => "Stopping ZLS…",
            .restart_wait => "ZLS exited. Retrying once…",
            .failed => switch (self.failure orelse unreachable) {
                error.ZlsExited => "ZLS exited. Use Start ZLS to retry.",
                error.ZlsStartupTimeout => "ZLS did not initialize before the deadline.",
                error.ZlsShutdownTimeout => "ZLS shutdown exceeded the deadline. The process was stopped.",
                error.ZlsUncleanShutdown => "ZLS reported an unsuccessful shutdown.",
                error.InvalidInitializeResult, error.UnsupportedPositionEncoding, error.ZlsHandshakeRejected => "ZLS could not negotiate a supported session.",
                error.ZlsNotFound, error.ExpectedAbsoluteZlsPath, error.ZlsInsideWorkspace, error.ZlsPermissionDenied, error.InvalidZlsExecutable, error.InvalidZlsVersion, error.UnsupportedZlsVersion, error.ZlsVersionTimeout => Executable.failureMessage(self.failure.?),
                else => "ZLS failed. Use Start ZLS to retry.",
            },
        };
    }
};

test {
    _ = wire;
}

test "illegal starts and unknown or malformed messages preserve ready state" {
    const a = std.testing.allocator;
    var client = Client.init(a, std.testing.io);
    defer client.deinit();
    client.phase = .ready;
    client.counters.opened = 3;
    try std.testing.expectError(error.IllegalLanguageServerTransition, client.start(.{ .root = "/work" }));
    try client.dispatch(&([_]u8{'['} ** 65));
    try client.dispatch("{\"jsonrpc\":\"2.0\",\"id\":19,\"result\":null}");
    try client.dispatch("{\"jsonrpc\":\"2.0\",\"id\":1,\"id\":2,\"result\":null}");
    try std.testing.expectEqual(Client.Phase.ready, client.phase);
    try std.testing.expectEqual(@as(usize, 3), client.counters.opened);
    try std.testing.expectEqual(@as(usize, 3), client.counters.ignored);
    try std.testing.expectEqual(@as(usize, 0), client.requests.count());
}

test "a newer document version invalidates the old probe even before it is queued" {
    const a = std.testing.allocator;
    var client = Client.init(a, std.testing.io);
    defer client.deinit();
    const path = try a.dupe(u8, "/work/نص.zig");
    const uri = wire.fileUri(a, path) catch |err| {
        a.free(path);
        return err;
    };
    client.documents[0] = .{ .id = 1, .path = path, .uri = uri, .version = 5, .saved = 4, .revision = 2, .end = .{} };
    client.pending_probe = .{ .id = @enumFromInt(1), .document = 1, .revision = 2 };
    client.observeDocument(1, path, 5);
    try std.testing.expect(!client.probe_source.token().isCancelled());
    client.observeDocument(1, path, 6);
    try std.testing.expect(client.probe_source.token().isCancelled());
    try std.testing.expect(!client.hasCurrentDocument(1, path, 6));
}
