//! Application-thread owner of one extension process and its RPC session.
const std = @import("std");
const foundation = @import("foundation");
const ports = @import("ports");
const process = ports.extension_process;
const discovery = @import("extension_discovery.zig");
const manifest = @import("extension_manifest.zig");
const wire = @import("extension_wire.zig");
const output = @import("output.zig");

pub const Root = wire.Root;
pub const Document = wire.Document;
pub const Diagnostic = wire.Diagnostic;
pub const NoticeSeverity = wire.NoticeSeverity;
pub const Task = wire.Task;
pub const State = enum { discovered, validated, inactive, starting, active, stopping, stopped, failed };
pub const Approval = struct { trusted: bool, permissions: []const []const u8 = &.{}, roots: []const Root = &.{} };
pub const Outcome = union(enum) {
    command,
    tasks: []const Task,
    remote_error,
    invalid_response,
    cancelled,
    timed_out,
    disconnected,
};

/// Hosted operations run on the owner thread in tick. The host matches the
/// scoped root, path and exact current version against its open documents.
pub const Host = struct {
    context: *anyopaque,
    document: *const fn (*anyopaque, Document) error{ Unavailable, StaleDocument }![]const u8,
    publish: *const fn (*anyopaque, Document, []const Diagnostic) error{ Unavailable, StaleDocument }!void,
    notify: *const fn (*anyopaque, NoticeSeverity, []const u8) void,
    clear: *const fn (*anyopaque) void,
};
pub const Observer = struct {
    context: *anyopaque,
    changed: *const fn (*anyopaque, State) void,
};
/// The owner receives one terminal result. Response slices last for the call.
pub const Completion = struct {
    context: *anyopaque,
    done: *const fn (*anyopaque, u64, Outcome) void,
};
const Profile = struct {
    target: process.Launch,
    manifest: manifest.Manifest,
    roots: []const Root,
};
const Cleanup = enum { stopped, failed, restart };
const Operation = union(enum) { command, tasks: []const u8 };
const Pending = struct {
    id: u64,
    request: union(enum) {
        active: struct { input: ports.Request, completion: Completion, operation: Operation },
        cancelled: i96,
    },
};

pub const Supervisor = struct {
    a: std.mem.Allocator,
    clock: foundation.clock.Clock,
    factory: process.Factory,
    ide_version: []const u8,
    host: ?Host = null,
    observer: ?Observer = null,
    in_operation: bool = false,
    state: State = .discovered,
    failure: ?anyerror = null,
    restarts: usize = 0,
    stdout_ignored: usize = 0,
    stderr_redacted_bytes: usize = 0,
    logs: output.Channels = .{},
    profile: ?Profile = null,
    session: ?process.Session = null,
    offered: [16][]const u8 = undefined,
    offered_len: usize = 0,
    effective: [16][]const u8 = undefined,
    effective_len: usize = 0,
    peer_id: u64 = 0,
    next_id: u64 = 1,
    control: ?u64 = null,
    pending: [wire.limits.pendingPerDirection]?Pending = @splat(null),
    deadline: i96 = 0,
    acknowledged: bool = false,
    cleanup: ?Cleanup = null,
    notice_count: usize = 0,
    notice_window: i96 = 0,

    /// The catalog, its root path, and approved root descriptors are borrowed
    /// until deinit. Apply scope changes by stopping or replacing the session.
    pub fn prepare(self: *Supervisor, entry: *const discovery.Entry, root: []const u8, approval: Approval) !void {
        try self.enter();
        defer self.in_operation = false;
        if (self.state != .discovered) return error.IllegalExtensionTransition;
        if (entry.status != .inactive) return error.PackageUnavailable;
        const info = entry.manifest orelse return error.PackageUnavailable;
        const manifest_stamp = entry.manifest_stamp orelse return error.PackageUnavailable;
        const executable = entry.entrypoint orelse return error.PackageHasNoExecutable;
        if (!approval.trusted) return error.TrustRequired;
        if (approval.roots.len > 16) return error.InvalidRoots;
        for (approval.roots, 0..) |item, index| {
            if (!wire.rootId(item.id) or !wire.text(item.name, 160)) return error.InvalidRoots;
            for (approval.roots[0..index]) |previous| if (wire.eq(previous.id, item.id)) return error.InvalidRoots;
        }

        var count: usize = 0;
        for (info.permissions) |permission| {
            if (manifest.supports(permission) and wire.includes(approval.permissions, permission)) {
                self.offered[count] = permission;
                count += 1;
            }
        }
        for (info.required) |permission| {
            if (!wire.includes(self.offered[0..count], permission)) return error.RequiredGrantUnavailable;
        }
        self.offered_len = count;
        self.profile = .{
            .target = .{ .root = root, .name = entry.name, .manifest = manifest_stamp, .executable = executable },
            .manifest = info,
            .roots = approval.roots,
        };
        self.transition(.validated);
        self.transition(.inactive);
    }

    pub fn granted(self: *const Supervisor, capability: []const u8) bool {
        return self.state == .active and wire.includes(self.effective[0..self.effective_len], capability);
    }

    pub fn start(self: *Supervisor) !void {
        try self.enter();
        defer self.in_operation = false;
        switch (self.state) {
            .inactive, .stopped, .failed => {},
            else => return error.IllegalExtensionTransition,
        }
        if (self.session != null) return error.CleanupIncomplete;
        self.restarts = 0;
        self.failure = null;
        self.launch() catch |err| self.force(err, .failed);
    }

    fn launch(self: *Supervisor) !void {
        const profile = self.profile.?;
        self.deadline = self.now() + ms(wire.limits.startupMs);
        self.peer_id = 0;
        self.notice_count = 0;
        self.effective_len = 0;
        self.acknowledged = false;
        self.transition(.starting);
        self.session = try self.factory.start(self.factory.context, self.a, profile.target);
        const identity = profile.manifest.identity;
        self.control = try self.request("initialize", .{
            .protocol = wire.Version{ .major = 1, .minor = 0 },
            .ide = .{ .name = "Zigide", .version = self.ide_version },
            .extension = wire.Identity{ .id = identity.id, .version = identity.version },
            .declared = profile.manifest.permissions,
            .required = profile.manifest.required,
            .offered = self.offered[0..self.offered_len],
            .roots = profile.roots,
            .limits = wire.limits,
        });
    }

    pub fn execute(self: *Supervisor, command: []const u8, document: ?Document, input: ports.Request, completion: Completion) !u64 {
        try self.enter();
        defer self.in_operation = false;
        if (!self.granted("commands:execute")) return error.ExtensionPermissionDenied;
        const profile = self.profile.?;
        if (!owns(profile.manifest.commands, command)) return error.UnknownExtensionCommand;
        if (document) |doc| {
            if (!self.granted("documents:read")) return error.ExtensionPermissionDenied;
            try self.checkDocument(doc);
            _ = try self.readDocument(doc);
        }
        return self.enqueue("command/execute", .{ .command = command, .document = document }, .command, input, completion);
    }

    pub fn provide(self: *Supervisor, provider: []const u8, scope: []const u8, input: ports.Request, completion: Completion) !u64 {
        try self.enter();
        defer self.in_operation = false;
        if (!self.granted("tasks:provide")) return error.ExtensionPermissionDenied;
        if (!owns(self.profile.?.manifest.task_providers, provider)) return error.UnknownTaskProvider;
        const root = self.findRoot(scope) orelse return error.Unavailable;
        return self.enqueue("task/provide", .{ .provider = provider, .root = root.id }, .{ .tasks = root.id }, input, completion);
    }

    fn enqueue(self: *Supervisor, method: []const u8, params: anytype, operation: Operation, input: ports.Request, completion: Completion) !u64 {
        try input.check(self.clock);
        for (&self.pending) |*slot| {
            if (slot.* != null) continue;
            const id = try self.request(method, params);
            const deadline = @min(input.deadline.ns, self.now() + ms(wire.limits.requestMs));
            slot.* = .{ .id = id, .request = .{ .active = .{
                .operation = operation,
                .completion = completion,
                .input = .{ .cancellation = input.cancellation, .deadline = .{ .ns = deadline } },
            } } };
            return id;
        }
        return error.TooManyPendingRequests;
    }

    pub fn stop(self: *Supervisor) !void {
        try self.enter();
        defer self.in_operation = false;
        switch (self.state) {
            .discovered, .validated => return error.IllegalExtensionTransition,
            .inactive, .failed, .stopped => self.transition(.stopped),
            .starting => self.force(null, .stopped),
            .active => self.shutdown() catch |err| self.force(err, .failed),
            .stopping => {
                if (self.cleanup == .restart) self.cleanup = .stopped;
            },
        }
    }

    fn shutdown(self: *Supervisor) !void {
        self.transition(.stopping);
        self.deadline = self.now() + ms(wire.limits.shutdownMs);
        for (&self.pending) |*slot| {
            if (slot.*) |pending| if (pending.request == .active) {
                try self.cancel(slot, pending, .cancelled);
            };
        }
        self.control = try self.request("shutdown", wire.Empty{});
    }

    pub fn tick(self: *Supervisor) void {
        self.enter() catch return;
        defer self.in_operation = false;
        self.step() catch |err| {
            if (self.cleanup != null) {
                self.failure = err;
                self.cleanup = .failed;
                if (err == error.NoChild) {
                    self.release();
                    self.transition(.failed);
                }
                return;
            }
            const unexpected = err == error.WorkerExited or err == error.BrokenPipe or err == error.TruncatedHeader or err == error.TruncatedBody;
            const recover = self.state == .active and unexpected and self.restarts < wire.limits.restartLimit;
            self.force(err, if (recover) .restart else .failed);
        };
    }

    fn step(self: *Supervisor) !void {
        const stream = self.session orelse return;
        if (self.cleanup) |target| {
            if (try stream.reap(stream.context) != null) {
                self.release();
                switch (target) {
                    .stopped => self.transition(.stopped),
                    .failed => self.transition(.failed),
                    .restart => {
                        self.restarts += 1;
                        self.launch() catch |err| self.force(err, .failed);
                    },
                }
            } else if (self.now() >= self.deadline) {
                self.failure = error.ExtensionCleanupIncomplete;
                // Keep ownership and poll subsequent ticks until reaped.
                self.cleanup = .failed;
            }
            return;
        }
        const instant = self.now();
        if (self.state == .starting and instant >= self.deadline) return error.ExtensionStartupTimeout;
        if (self.state == .stopping and instant >= self.deadline - ms(wire.limits.cancelGraceMs)) {
            const shutdown_end = self.deadline;
            self.force(error.ExtensionShutdownTimeout, .failed);
            self.deadline = @min(self.deadline, shutdown_end);
            return;
        }
        for (&self.pending) |*slot| {
            const pending = slot.* orelse continue;
            switch (pending.request) {
                .active => |call| {
                    if (call.input.cancellation.isCancelled()) {
                        try self.cancel(slot, pending, .cancelled);
                    } else if (instant >= call.input.deadline.ns) {
                        try self.cancel(slot, pending, .timed_out);
                    }
                },
                .cancelled => |until| if (instant >= until and self.state == .active) return error.ExtensionCancellationTimeout,
            }
        }

        const bytes = try stream.advance(stream.context);
        if (bytes != 0) {
            if (self.stderr_redacted_bytes == 0) self.logs.record(.extension, "Extension stderr text withheld");
            self.stderr_redacted_bytes +|= bytes;
        }

        var budget: usize = 64 * 1024;
        for (0..32) |_| {
            const raw = (try stream.receive(stream.context, &budget)) orelse break;
            defer self.a.free(raw);
            try self.dispatch(raw);
        }
        if (!try stream.exited(stream.context)) return;
        if (self.state != .stopping or !self.acknowledged) return error.WorkerExited;
        if (try stream.reap(stream.context)) |status| {
            if (status != 0) return error.ExtensionExitFailed;
            self.release();
            self.transition(.stopped);
        }
    }

    fn cancel(self: *Supervisor, slot: *?Pending, pending: Pending, outcome: Outcome) !void {
        const call = pending.request.active;
        slot.* = .{ .id = pending.id, .request = .{ .cancelled = self.now() + ms(wire.limits.cancelGraceMs) } };
        call.completion.done(call.completion.context, pending.id, outcome);
        try self.note("$/cancelRequest", .{ .id = pending.id });
    }

    fn dispatch(self: *Supervisor, raw: []const u8) !void {
        var arena = std.heap.ArenaAllocator.init(self.a);
        defer arena.deinit();
        const a = arena.allocator();
        const frame = wire.decode(a, raw) catch |err| switch (err) {
            error.MalformedManifest => return self.replyError(null, .parse_error),
            error.InvalidEnvelope, error.ManifestTooDeep => return self.replyError(null, .invalid_request),
            else => return err,
        };
        switch (frame) {
            .request => |message| {
                if (message.id <= self.peer_id) {
                    self.stdout_ignored +|= 1;
                    return;
                }
                self.peer_id = message.id;
                self.incoming(a, message.id, message.method, message.params) catch |err| {
                    try self.replyError(message.id, rpcFailure(err));
                };
            },
            .notification => |message| {
                // Host requests commit on this thread before the next frame.
                if (wire.eq(message.method, "$/cancelRequest")) {
                    const body = wire.shape(struct { id: u64 }, a, message.params) catch return;
                    if (body.id != 0 and body.id <= wire.max_id) return;
                }
                self.stdout_ignored +|= 1;
            },
            .result => |message| try self.response(a, message.id, message.value, false),
            .remote_error => |message| {
                if (message.id) |id| try self.response(a, id, null, message.valid);
            },
        }
    }

    fn response(self: *Supervisor, a: std.mem.Allocator, id: u64, value: ?wire.Value, remote_error: bool) !void {
        if (self.control == id) {
            self.control = null;
            const result = value orelse return error.ControlRequestRejected;
            if (self.state == .starting) {
                try self.accept(a, result);
                return;
            }
            if (result != .null) return error.InvalidShutdownResult;
            try self.note("exit", wire.Empty{});
            self.acknowledged = true;
            const stream = self.session.?;
            stream.closeInput(stream.context);
            return;
        }

        for (&self.pending) |*slot| {
            const pending = slot.* orelse continue;
            if (id != pending.id) continue;
            slot.* = null;
            switch (pending.request) {
                .cancelled => self.stdout_ignored +|= 1,
                .active => |call| {
                    const outcome: Outcome = if (call.input.cancellation.isCancelled())
                        .cancelled
                    else if (self.now() >= call.input.deadline.ns)
                        .timed_out
                    else if (value) |result|
                        self.decodeResult(a, call.operation, result) catch .invalid_response
                    else if (remote_error)
                        .remote_error
                    else
                        .invalid_response;
                    call.completion.done(call.completion.context, id, outcome);
                },
            }
            return;
        }
        self.stdout_ignored +|= 1;
    }

    fn accept(self: *Supervisor, a: std.mem.Allocator, value: wire.Value) !void {
        const reply = try wire.shape(wire.Handshake, a, value);
        const info = self.profile.?.manifest;
        if (!wire.eq(reply.extension.id, info.identity.id) or !wire.eq(reply.extension.version, info.identity.version)) return error.ExtensionIdentityMismatch;
        if (reply.protocol.major != 1 or reply.protocol.minor != 0) return error.IncompatibleExtensionProtocol;
        if ((reply.metadata == null and value.object.contains("metadata")) or !wire.validMetadata(reply.metadata) or reply.accepted.len > self.offered_len)
            return error.InvalidExtensionGrants;
        for (reply.accepted, 0..) |permission, index| {
            if (!wire.includes(self.offered[0..self.offered_len], permission) or wire.includes(reply.accepted[0..index], permission)) return error.InvalidExtensionGrants;
        }
        for (info.required) |required| {
            if (!wire.includes(reply.accepted, required)) return error.RequiredGrantUnavailable;
        }
        self.effective_len = 0;
        for (self.offered[0..self.offered_len]) |permission| {
            if (!wire.includes(reply.accepted, permission)) continue;
            self.effective[self.effective_len] = permission;
            self.effective_len += 1;
        }
        try self.note("initialized", wire.Empty{});
        self.failure = null;
        self.transition(.active);
    }

    fn decodeResult(self: *const Supervisor, a: std.mem.Allocator, operation: Operation, result: wire.Value) !Outcome {
        switch (operation) {
            .command => {
                _ = try wire.shape(wire.Empty, a, result);
                return .command;
            },
            .tasks => |scope| {
                const info = try wire.shape(struct { tasks: []const Task }, a, result);
                if (info.tasks.len > wire.limits.taskCount) return error.Limit;
                for (info.tasks, 0..) |task, index| {
                    if (!wire.validTask(task, self.profile.?.manifest.identity.id, scope)) return error.InvalidParams;
                    for (info.tasks[0..index]) |previous| if (wire.eq(previous.id, task.id)) return error.InvalidParams;
                }
                return .{ .tasks = info.tasks };
            },
        }
    }

    fn incoming(self: *Supervisor, a: std.mem.Allocator, id: u64, method: []const u8, params: wire.Value) !void {
        if (self.state != .active) return error.IllegalExtensionTransition;
        if (wire.eq(method, "document/read")) {
            if (!self.granted("documents:read")) return error.ExtensionPermissionDenied;
            const body = try wire.shape(struct { document: Document }, a, params);
            const bytes = try self.readDocument(body.document);
            return self.answer(id, .{ .document = body.document, .text = bytes });
        }
        if (wire.eq(method, "diagnostics/publish")) {
            if (!self.granted("diagnostics:publish")) return error.ExtensionPermissionDenied;
            const body = try wire.shape(struct { document: Document, diagnostics: []const Diagnostic }, a, params);
            if (body.diagnostics.len > wire.limits.diagnosticsPerSet) return error.Limit;
            const bytes = try self.readDocument(body.document);
            const raw_items = params.object.get("diagnostics").?.array.items;
            for (body.diagnostics, raw_items) |item, raw| {
                if (item.code == null and raw.object.contains("code")) return error.InvalidParams;
                if (!wire.text(item.message, 600) or (item.code != null and !wire.text(item.code.?, 64))) return error.InvalidParams;
                const range = item.range;
                if (range.startByte > range.endByte or !boundary(bytes, range.startByte) or !boundary(bytes, range.endByte)) return error.InvalidParams;
            }
            const host = self.host orelse return error.Unavailable;
            try host.publish(host.context, body.document, body.diagnostics);
            return self.answer(id, wire.Empty{});
        }
        if (wire.eq(method, "notification/show")) {
            if (!self.granted("notifications:show")) return error.ExtensionPermissionDenied;
            const body = try wire.shape(struct { severity: NoticeSeverity, message: []const u8 }, a, params);
            if (!wire.line(body.message)) return error.Limit;
            const host = self.host orelse return error.Unavailable;
            if (self.notice_count != 0 and self.now() >= self.notice_window) self.notice_count = 0;
            if (self.notice_count == wire.limits.notificationCount) return error.Limit;
            if (self.notice_count == 0) self.notice_window = self.now() + ms(wire.limits.notificationWindowMs);
            self.notice_count += 1;
            host.notify(host.context, body.severity, body.message);
            return self.answer(id, wire.Empty{});
        }
        if (wire.eq(method, "output/write")) {
            if (!self.granted("output:write")) return error.ExtensionPermissionDenied;
            const body = try wire.shape(struct { line: []const u8 }, a, params);
            if (!wire.line(body.line)) return error.Limit;
            self.logs.record(.extension, body.line);
            return self.answer(id, wire.Empty{});
        }
        return error.UnknownMethod;
    }

    fn findRoot(self: *const Supervisor, id: []const u8) ?Root {
        for (self.profile.?.roots) |item| if (wire.eq(item.id, id)) return item;
        return null;
    }

    fn checkDocument(self: *const Supervisor, doc: Document) !void {
        if (!wire.validDocument(doc)) return error.InvalidParams;
        if (self.findRoot(doc.root) == null) return error.Unavailable;
    }

    fn readDocument(self: *const Supervisor, doc: Document) ![]const u8 {
        try self.checkDocument(doc);
        const host = self.host orelse return error.Unavailable;
        const bytes = try host.document(host.context, doc);
        if (bytes.len > wire.limits.documentBytes) return error.Limit;
        if (!std.unicode.utf8ValidateSlice(bytes)) return error.Unavailable;
        return bytes;
    }

    fn request(self: *Supervisor, method: []const u8, params: anytype) !u64 {
        const id = self.next_id;
        if (id > wire.max_id) return error.IdExhausted;
        try self.send(.{ .jsonrpc = "2.0", .id = id, .method = method, .params = params });
        self.next_id += 1;
        return id;
    }

    fn note(self: *Supervisor, method: []const u8, params: anytype) !void {
        try self.send(.{ .jsonrpc = "2.0", .method = method, .params = params });
    }

    fn answer(self: *Supervisor, id: u64, result: anytype) !void {
        try self.send(.{ .jsonrpc = "2.0", .id = id, .result = result });
    }

    fn replyError(self: *Supervisor, id: ?u64, code: wire.Code) !void {
        try self.send(.{ .jsonrpc = "2.0", .id = id, .@"error" = .{ .code = @intFromEnum(code), .message = code.message() } });
    }

    fn send(self: *Supervisor, frame: anytype) !void {
        const bytes = try std.json.Stringify.valueAlloc(self.a, frame, .{ .emit_null_optional_fields = @hasField(@TypeOf(frame), "error") });
        defer self.a.free(bytes);
        const stream = self.session orelse return error.WorkerExited;
        try stream.send(stream.context, bytes);
    }

    fn force(self: *Supervisor, failure: ?anyerror, target: Cleanup) void {
        self.failure = failure;
        self.effective_len = 0;
        self.clearPending(if (target == .stopped) .cancelled else .disconnected);
        if (self.session) |stream| {
            stream.kill(stream.context) catch |err| {
                self.failure = err;
            };
            self.cleanup = target;
            self.deadline = self.now() + ms(wire.limits.cancelGraceMs);
            self.transition(.stopping);
        } else {
            self.transition(if (target == .stopped) .stopped else .failed);
        }
    }

    fn clearPending(self: *Supervisor, outcome: Outcome) void {
        for (&self.pending) |*slot| {
            const pending = slot.* orelse continue;
            slot.* = null;
            if (pending.request == .active) {
                const call = pending.request.active;
                call.completion.done(call.completion.context, pending.id, outcome);
            }
        }
    }

    fn release(self: *Supervisor) void {
        if (self.session) |stream| {
            stream.close(stream.context);
            self.session = null;
            if (self.host) |host| host.clear(host.context);
        }
        self.clearPending(.disconnected);
        self.effective_len = 0;
        self.control = null;
        self.cleanup = null;
        self.logs.clear(.extension);
        self.stderr_redacted_bytes = 0;
    }

    pub fn deinit(self: *Supervisor) void {
        std.debug.assert(!self.in_operation);
        self.in_operation = true;
        self.release();
        self.* = undefined;
    }

    fn enter(self: *Supervisor) error{ExtensionBusy}!void {
        if (self.in_operation) return error.ExtensionBusy;
        self.in_operation = true;
    }

    fn transition(self: *Supervisor, state: State) void {
        if (self.state == state) return;
        self.state = state;
        if (self.observer) |observer| observer.changed(observer.context, state);
    }

    fn now(self: *const Supervisor) i96 {
        return self.clock.monotonic().ns;
    }
};

fn ms(milliseconds: i96) i96 {
    return milliseconds * std.time.ns_per_ms;
}

fn owns(declarations: []const manifest.Contribution, id: []const u8) bool {
    for (declarations) |entry| if (wire.eq(entry.id, id)) return true;
    return false;
}

fn boundary(text: []const u8, offset: usize) bool {
    return offset <= text.len and (offset == text.len or text[offset] & 0xc0 != 0x80);
}

fn rpcFailure(err: anyerror) wire.Code {
    return switch (err) {
        error.InvalidParams => .invalid_params,
        error.Limit => .limit,
        error.ExtensionPermissionDenied => .denied,
        error.IllegalExtensionTransition => .lifecycle,
        error.Unavailable => .unavailable,
        error.StaleDocument => .stale,
        error.UnknownMethod => .unknown_method,
        else => .internal,
    };
}

test "ZIT-187 v1.0 manifest and supervisor dispatch replay corpus and fuzz without a process" {
    const corpus = [_][]const u8{
        "",
        "{",
        "{\"manifestVersion\":1,\"id\":\"example.corpus\",\"version\":\"1.0.0\",\"displayName\":\"العربية\",\"protocol\":{\"major\":1,\"minor\":0}}",
        "{\"manifestVersion\":1,\"manifestVersion\":2}",
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"output/write\",\"params\":{\"line\":\"نص\"}}",
        "{\"jsonrpc\":\"2.0\",\"id\":0,\"method\":\"output/write\",\"params\":{}}",
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"document/read\",\"params\":{\"document\":{\"root\":\"local\",\"path\":\"src/نص.zig\",\"version\":1}}}",
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":null}",
        "{\"jsonrpc\":\"2.0\",\"method\":\"$/cancelRequest\",\"params\":{\"id\":1}}",
    };
    const Exercise = struct {
        fn cannotLaunch(_: *anyopaque, _: std.mem.Allocator, _: process.Launch) anyerror!process.Session {
            return error.UnexpectedFixtureLaunch;
        }

        fn one(bytes: []const u8) !void {
            const a = std.testing.allocator;
            var arena = std.heap.ArenaAllocator.init(a);
            defer arena.deinit();
            const scratch = arena.allocator();
            if (manifest.decode(scratch, bytes)) |value| {
                if (manifest.identity(value)) |identity| {
                    _ = manifest.parse(scratch, value, identity) catch |err| switch (err) {
                        error.OutOfMemory => return err,
                        else => null,
                    };
                }
            } else |err| if (err == error.OutOfMemory) return err;

            var clock: foundation.clock.ManualClock = .{};
            var service: Supervisor = .{
                .a = a,
                .clock = clock.clock(),
                .factory = .{ .context = &clock, .start = cannotLaunch },
                .ide_version = "0.0.0",
                .state = .active,
            };
            defer service.deinit();
            service.effective[0] = "output:write";
            service.effective_len = 1;
            service.dispatch(bytes) catch |err| switch (err) {
                // The fixture has no pipe to send a reply on.
                error.WorkerExited => {},
                else => return err,
            };
            try std.testing.expectEqual(.active, service.state);
            try std.testing.expect(service.session == null and service.control == null and service.cleanup == null);
            for (service.pending) |pending| try std.testing.expect(pending == null);
            const lines = service.logs.view(scratch, .extension).lines;
            try std.testing.expect(lines.len <= 1);
            if (lines.len == 1) try std.testing.expect(wire.line(lines[0]));
        }

        fn fuzz(_: void, smith: *std.testing.Smith) !void {
            var bytes: [4096]u8 = undefined;
            const len = smith.sliceWithHash(&bytes, 0x183188);
            try one(bytes[0..len]);
        }
    };

    for (corpus) |bytes| try Exercise.one(bytes);
    var prng = std.Random.DefaultPrng.init(0x183188);
    const random = prng.random();
    var mutated: [1024]u8 = undefined;
    for (0..1024) |iteration| {
        if (iteration % 2 == 0) {
            const len = random.uintLessThan(usize, mutated.len + 1);
            random.bytes(mutated[0..len]);
            try Exercise.one(mutated[0..len]);
        } else {
            const seed = corpus[1 + (iteration / 2) % (corpus.len - 1)];
            @memcpy(mutated[0..seed.len], seed);
            mutated[random.uintLessThan(usize, seed.len)] = random.int(u8);
            try Exercise.one(mutated[0..seed.len]);
        }
    }
    try std.testing.fuzz({}, Exercise.fuzz, .{ .corpus = &corpus });
}
