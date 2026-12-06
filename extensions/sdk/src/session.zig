const std = @import("std");
const wire = @import("wire.zig");
const streams = @import("transport.zig");

pub const Handler = *const fn (*Context, ?wire.Document) anyerror!void;
pub const TaskHandler = *const fn (*Context, wire.Root) anyerror![]const wire.Task;
pub const Command = struct { id: []const u8, run: Handler };
pub const TaskProvider = struct { id: []const u8, run: TaskHandler };

/// All configured slices and user data remain borrowed until the session ends.
pub const Options = struct {
    identity: wire.Identity,
    declared: []const []const u8,
    required: []const []const u8 = &.{},
    commands: []const Command = &.{},
    task_providers: []const TaskProvider = &.{},
    user: ?*anyopaque = null,
};

const Initialize = struct {
    protocol: wire.Version,
    ide: struct { name: []const u8, version: []const u8 },
    extension: wire.Identity,
    declared: []const []const u8,
    required: []const []const u8,
    offered: []const []const u8,
    roots: []const wire.Root,
    limits: wire.Value,
    metadata: ?wire.Value = null,
};
const Active = struct { id: u64, deadline: i96, cancelled: bool = false };
const State = enum { new, initialize, initialized, ready, stopping, exited };
const Read = union(enum) { unavailable, discarded, frame: wire.Message };

/// One protocol connection. Uses only the caller's allocator and byte driver.
/// No background threads call a handler. Call run once, then deinit.
pub const Session = struct {
    a: std.mem.Allocator,
    options: Options,
    channel: streams.Channel,
    storage: std.heap.ArenaAllocator,
    state: State = .new,
    roots: []const wire.Root = &.{},
    granted: std.EnumSet(wire.Capability) = .{},
    selected: wire.Version = wire.supported,
    clock_deadline: i96 = 0,
    last_peer: u64 = 0,
    next_id: u64 = 1,
    active: ?Active = null,
    shutdown_id: ?u64 = null,
    queued: [wire.limits.pendingPerDirection - 1]wire.Message = undefined,
    count: usize = 0,

    pub fn init(a: std.mem.Allocator, io: streams.Transport, options: Options) !Session {
        try validateOptions(options);
        return .{ .a = a, .options = options, .channel = streams.Channel.init(a, io), .storage = .init(a) };
    }

    pub fn deinit(self: *Session) void {
        for (self.queued[0..self.count]) |*message| message.deinit();
        self.storage.deinit();
        self.channel.deinit();
        self.* = undefined;
    }

    pub fn run(self: *Session) !void {
        if (self.state != .new) return error.IllegalLifecycle;
        self.state = .initialize;
        self.clock_deadline = self.now() +| ms(wire.limits.startupMs);
        while (self.state != .exited) {
            if ((self.state != .ready or self.shutdown_id != null) and self.now() >= self.clock_deadline)
                return error.DeadlineExceeded;
            if (self.shutdown_id) |id| {
                try self.answer(id, null);
                self.shutdown_id = null;
                self.state = .stopping;
            }
            if (self.count != 0) {
                var next = self.remove(0);
                defer next.deinit();
                try self.dispatch(next.frame.request);
                continue;
            }
            const wait: streams.Wait = if (self.state == .ready) .forever else .{ .until = self.clock_deadline };
            switch (try self.read(wait)) {
                .unavailable => return error.DeadlineExceeded,
                .discarded => {},
                .frame => |value| {
                    var message = value;
                    defer message.deinit();
                    switch (message.frame) {
                        .request => |request| {
                            if (!self.newPeerId(request.id)) continue;
                            try self.dispatch(request);
                        },
                        .notification => |notice| try self.notification(notice.method, notice.params),
                        .result, .failure => {},
                    }
                },
            }
        }
    }

    fn dispatch(self: *Session, request: wire.Request) !void {
        if (wire.eq(request.method, "initialize") and self.state == .initialize) {
            self.initialize(request) catch |err| {
                if (self.channel.failed or err == error.OutOfMemory) return err;
                try self.reject(request.id, codeFor(err));
                return err;
            };
            return;
        }
        if (self.state != .ready) return self.reject(request.id, .lifecycle);
        if (wire.eq(request.method, "shutdown")) return self.beginShutdown(request);

        var scratch: std.heap.ArenaAllocator = .init(self.a);
        defer scratch.deinit();
        self.active = .{ .id = request.id, .deadline = self.now() +| ms(wire.limits.requestMs) };
        defer self.active = null;
        var context: Context = .{ .session = self, .allocator = scratch.allocator(), .user = self.options.user };
        self.handle(&context, request) catch |err| {
            if (self.channel.failed or err == error.PeerClosed or err == error.OutOfMemory) return err;
            try self.reject(request.id, codeFor(err));
        };
    }

    fn initialize(self: *Session, request: wire.Request) !void {
        const a = self.storage.allocator();
        const init_message = try wire.shape(Initialize, a, request.params);
        if (init_message.protocol.major != wire.supported.major) return error.IncompatibleProtocol;
        if (!wire.eq(init_message.ide.name, "Zigide") or !wire.validVersion(init_message.ide.version) or
            !wire.eq(init_message.extension.id, self.options.identity.id) or !wire.eq(init_message.extension.version, self.options.identity.version) or
            !wire.validLimits(init_message.limits) or !sameSet(init_message.declared, self.options.declared) or !sameSet(init_message.required, self.options.required))
            return error.InvalidParams;
        if (request.params.object.get("metadata")) |metadata| if (!wire.validMetadata(metadata)) return error.InvalidParams;
        if (init_message.offered.len > 16 or init_message.roots.len > 16) return error.InvalidParams;

        for (init_message.offered) |name| {
            const capability = std.meta.stringToEnum(wire.Capability, name) orelse return error.InvalidParams;
            if (self.granted.contains(capability) or !wire.includes(self.options.declared, name)) return error.InvalidParams;
            self.granted.insert(capability);
        }
        for (self.options.required) |name| {
            if (!wire.includes(init_message.offered, name)) return error.RequiredGrantUnavailable;
        }
        const roots = try a.alloc(wire.Root, init_message.roots.len);
        for (init_message.roots, roots, 0..) |root, *owned, index| {
            if (!wire.rootId(root.id) or !wire.text(root.name, 160)) return error.InvalidParams;
            for (roots[0..index]) |earlier| if (wire.eq(earlier.id, root.id)) return error.InvalidParams;
            owned.* = .{ .id = try a.dupe(u8, root.id), .name = try a.dupe(u8, root.name) };
        }
        self.roots = roots;
        self.selected = .{ .major = wire.supported.major, .minor = @min(wire.supported.minor, init_message.protocol.minor) };
        try self.answer(request.id, .{ .extension = self.options.identity, .protocol = self.selected, .accepted = init_message.offered });
        self.state = .initialized;
    }

    fn handle(self: *Session, context: *Context, request: wire.Request) !void {
        const a = context.allocator;
        if (wire.eq(request.method, "command/execute")) {
            if (!context.has(.@"commands:execute")) return error.PermissionDenied;
            const params = try wire.shape(struct { command: []const u8, document: ?wire.Document = null }, a, request.params);
            if (params.document) |doc| {
                if (!context.has(.@"documents:read")) return error.PermissionDenied;
                try self.checkDocument(doc);
            } else if (request.params.object.contains("document")) return error.InvalidParams;
            for (self.options.commands) |command| {
                if (!wire.eq(command.id, params.command)) continue;
                try command.run(context, params.document);
                try self.checkActive();
                return self.answer(request.id, wire.Empty{});
            }
            return error.UnknownMethod;
        }
        if (wire.eq(request.method, "task/provide")) {
            if (!context.has(.@"tasks:provide")) return error.PermissionDenied;
            const params = try wire.shape(struct { provider: []const u8, root: []const u8 }, a, request.params);
            const root = self.findRoot(params.root) orelse return error.ResourceUnavailable;
            for (self.options.task_providers) |provider| {
                if (!wire.eq(provider.id, params.provider)) continue;
                const tasks = try provider.run(context, root);
                try self.checkActive();
                if (tasks.len > wire.limits.taskCount) return error.LimitExceeded;
                for (tasks, 0..) |task, index| {
                    if (!wire.ownedId(self.options.identity, task.id) or !wire.text(task.label, 160) or !wire.eq(task.root, root.id))
                        return error.InvalidParams;
                    for (tasks[0..index]) |previous| if (wire.eq(previous.id, task.id)) return error.InvalidParams;
                }
                return self.answer(request.id, .{ .tasks = tasks });
            }
        }
        return error.UnknownMethod;
    }

    fn notification(self: *Session, method: []const u8, params: wire.Value) !void {
        if (wire.eq(method, "initialized") and self.state == .initialized and empty(params)) {
            self.state = .ready;
        } else if (wire.eq(method, "exit") and self.state == .stopping and empty(params)) {
            self.state = .exited;
        } else if (wire.eq(method, "$/cancelRequest") and params == .object and params.object.count() == 1) {
            const request_id = wire.id(params.object.get("id") orelse return) orelse return;
            if (self.active) |*active| {
                if (active.id == request_id) {
                    active.cancelled = true;
                    return;
                }
            }
            for (self.queued[0..self.count], 0..) |message, index| {
                if (message.frame.request.id != request_id) continue;
                var cancelled = self.remove(index);
                defer cancelled.deinit();
                return self.reject(request_id, .cancelled);
            }
        }
    }

    fn beginShutdown(self: *Session, request: wire.Request) !void {
        if (!empty(request.params)) return self.reject(request.id, .invalid_params);
        if (self.shutdown_id != null) return self.reject(request.id, .lifecycle);
        self.shutdown_id = request.id;
        self.clock_deadline = self.now() +| ms(wire.limits.shutdownMs);
        if (self.active) |*active| active.cancelled = true;
        while (self.count != 0) {
            var message = self.remove(0);
            defer message.deinit();
            try self.reject(message.frame.request.id, .cancelled);
        }
    }

    /// Processes control notifications while a callback is waiting for a
    /// response or voluntarily checking cancellation. Queue other requests.
    fn pump(self: *Session, message: *wire.Message) !bool {
        switch (message.frame) {
            .notification => |note| try self.notification(note.method, note.params),
            .request => |request| {
                if (!self.newPeerId(request.id)) return false;
                if (wire.eq(request.method, "shutdown")) {
                    try self.beginShutdown(request);
                } else if (self.shutdown_id != null) {
                    try self.reject(request.id, .lifecycle);
                } else if (self.count == self.queued.len) {
                    try self.reject(request.id, .limit);
                } else {
                    self.queued[self.count] = message.*;
                    self.count += 1;
                    return true;
                }
            },
            .result, .failure => {},
        }
        return false;
    }

    fn remove(self: *Session, index: usize) wire.Message {
        const message = self.queued[index];
        std.mem.copyForwards(wire.Message, self.queued[index .. self.count - 1], self.queued[index + 1 .. self.count]);
        self.count -= 1;
        return message;
    }

    fn newPeerId(self: *Session, id: u64) bool {
        if (id <= self.last_peer) return false;
        self.last_peer = id;
        return true;
    }

    fn read(self: *Session, wait: streams.Wait) !Read {
        const body = (try self.channel.receive(wait)) orelse return .unavailable;
        defer self.a.free(body);
        const message = wire.decode(self.a, body) catch |err| {
            const code: wire.Code = switch (err) {
                error.MalformedJson => .parse_error,
                error.InvalidEnvelope => .invalid_request,
                else => return err,
            };
            try self.reject(null, code);
            return .discarded;
        };
        return .{ .frame = message };
    }

    fn checkActive(self: *const Session) !void {
        const active = self.active orelse return error.IllegalLifecycle;
        if (active.cancelled) return error.Cancelled;
        if (self.now() >= active.deadline) return error.DeadlineExceeded;
    }

    fn findRoot(self: *const Session, id: []const u8) ?wire.Root {
        for (self.roots) |root| if (wire.eq(root.id, id)) return root;
        return null;
    }

    fn checkDocument(self: *const Session, doc: wire.Document) !void {
        if (!wire.validDocument(doc)) return error.InvalidParams;
        if (self.findRoot(doc.root) == null) return error.ResourceUnavailable;
    }

    fn answer(self: *Session, id: u64, result: anytype) !void {
        try self.channel.send(.{ .jsonrpc = "2.0", .id = id, .result = result }, self.writeDeadline(false));
    }

    fn reject(self: *Session, id: ?u64, code: wire.Code) !void {
        try self.channel.send(.{ .jsonrpc = "2.0", .id = id, .@"error" = .{ .code = @intFromEnum(code), .message = code.message() } }, self.writeDeadline(true));
    }

    fn writeDeadline(self: *const Session, terminal_error: bool) i96 {
        const grace = ms(wire.limits.cancelGraceMs);
        const default = self.now() +| (if (terminal_error) grace else ms(wire.limits.requestMs));
        if (self.state != .ready or self.shutdown_id != null) return @min(default, self.clock_deadline);
        if (self.active) |active| return @min(default, if (terminal_error) active.deadline +| grace else active.deadline);
        return default;
    }

    fn now(self: *const Session) i96 {
        return self.channel.io.now(self.channel.io.context);
    }
};

/// Borrowed by a single handler. The allocator is scratch space valid until
/// its result has been serialized. Retain long-lived state in Options.user.
pub const Context = struct {
    session: *Session,
    allocator: std.mem.Allocator,
    user: ?*anyopaque,

    pub fn roots(self: *const Context) []const wire.Root {
        return self.session.roots;
    }

    pub fn version(self: *const Context) wire.Version {
        return self.session.selected;
    }

    pub fn has(self: *const Context, capability: wire.Capability) bool {
        return self.session.granted.contains(capability);
    }

    /// Cooperative checkpoint for CPU work. No transport internals are exposed.
    pub fn checkCancelled(self: *Context) !void {
        const session = self.session;
        try session.checkActive();
        for (0..wire.limits.pendingPerDirection) |_| {
            switch (try session.read(.poll)) {
                .unavailable => break,
                .discarded => {},
                .frame => |value| {
                    var message = value;
                    var moved = false;
                    defer if (!moved) message.deinit();
                    moved = try session.pump(&message);
                },
            }
            try session.checkActive();
        }
    }

    /// The returned UTF-8 bytes belong to allocator. Use Context.allocator
    /// for a copy that is automatically released at the end of the handler.
    pub fn readDocument(self: *Context, document: wire.Document, allocator: std.mem.Allocator) ![]u8 {
        try self.session.checkDocument(document);
        var result = try self.call(.@"documents:read", "document/read", .{ .document = document });
        defer result.deinit();
        const read_result = try wire.shape(struct { document: wire.Document, text: []const u8 }, self.allocator, result.frame.result.value);
        if (!wire.sameDocument(read_result.document, document) or !std.unicode.utf8ValidateSlice(read_result.text)) return error.InvalidParams;
        if (read_result.text.len > wire.limits.documentBytes) return error.LimitExceeded;
        return allocator.dupe(u8, read_result.text);
    }

    /// An empty slice clears this extension's set for the given revision.
    pub fn publishDiagnostics(self: *Context, document: wire.Document, diagnostics: []const wire.Diagnostic) !void {
        try self.session.checkDocument(document);
        if (diagnostics.len > wire.limits.diagnosticsPerSet) return error.LimitExceeded;
        for (diagnostics) |item| {
            const range = item.range;
            if (range.startByte > range.endByte or range.endByte > wire.limits.documentBytes or !wire.text(item.message, 600))
                return error.InvalidParams;
            if (item.code) |code| if (!wire.text(code, 64)) return error.InvalidParams;
        }
        try self.callEmpty(.@"diagnostics:publish", "diagnostics/publish", .{ .document = document, .diagnostics = diagnostics });
    }

    pub fn notify(self: *Context, severity: wire.NoticeSeverity, message: []const u8) !void {
        try checkLine(message);
        try self.callEmpty(.@"notifications:show", "notification/show", .{ .severity = severity, .message = message });
    }

    pub fn output(self: *Context, line: []const u8) !void {
        try checkLine(line);
        try self.callEmpty(.@"output:write", "output/write", .{ .line = line });
    }

    fn callEmpty(self: *Context, capability: wire.Capability, method: []const u8, params: anytype) !void {
        var result = try self.call(capability, method, params);
        defer result.deinit();
        if (!empty(result.frame.result.value)) return error.InvalidParams;
    }

    fn call(self: *Context, capability: wire.Capability, method: []const u8, params: anytype) !wire.Message {
        if (!self.has(capability)) return error.PermissionDenied;
        try self.checkCancelled();
        const session = self.session;
        const request_id = session.next_id;
        if (request_id > wire.max_id) return error.LimitExceeded;
        session.next_id += 1;
        try session.channel.send(.{ .jsonrpc = "2.0", .id = request_id, .method = method, .params = params }, session.writeDeadline(false));
        var response = self.waitFor(request_id) catch |err| {
            if (err == error.Cancelled or err == error.DeadlineExceeded) {
                try session.channel.send(.{ .jsonrpc = "2.0", .method = "$/cancelRequest", .params = .{ .id = request_id } }, session.writeDeadline(true));
            }
            return err;
        };
        if (response.frame == .failure) {
            defer response.deinit();
            return remoteError(response.frame.failure.code);
        }
        return response;
    }

    fn waitFor(self: *Context, request_id: u64) !wire.Message {
        const session = self.session;
        while (true) {
            try session.checkActive();
            switch (try session.read(.{ .until = session.active.?.deadline })) {
                .unavailable => return error.DeadlineExceeded,
                .discarded => {},
                .frame => |value| {
                    var message = value;
                    var moved = false;
                    defer if (!moved) message.deinit();
                    switch (message.frame) {
                        .result => |result| if (result.id == request_id) {
                            try session.checkActive();
                            moved = true;
                            return message;
                        },
                        .failure => |failure| if (failure.id == request_id) {
                            try session.checkActive();
                            moved = true;
                            return message;
                        },
                        else => moved = try session.pump(&message),
                    }
                },
            }
        }
    }
};

fn validateOptions(options: Options) !void {
    if (!wire.validIdentity(options.identity) or options.declared.len > 16 or options.required.len > 16 or
        options.commands.len > 32 or options.task_providers.len > 16) return error.InvalidOptions;
    for (options.declared, 0..) |name, i| {
        if (!wire.capabilityToken(name) or wire.includes(options.declared[0..i], name)) return error.InvalidOptions;
    }
    for (options.required, 0..) |name, i| {
        if (std.meta.stringToEnum(wire.Capability, name) == null or !wire.includes(options.declared, name) or wire.includes(options.required[0..i], name))
            return error.InvalidOptions;
    }
    if (options.commands.len != 0 and !wire.includes(options.declared, "commands:execute")) return error.InvalidOptions;
    for (options.commands, 0..) |command, i| {
        if (!wire.ownedId(options.identity, command.id)) return error.InvalidOptions;
        for (options.commands[0..i]) |earlier| if (wire.eq(earlier.id, command.id)) return error.InvalidOptions;
    }
    if (options.task_providers.len != 0 and !wire.includes(options.declared, "tasks:provide")) return error.InvalidOptions;
    for (options.task_providers, 0..) |task, i| {
        if (!wire.ownedId(options.identity, task.id)) return error.InvalidOptions;
        for (options.task_providers[0..i]) |earlier| if (wire.eq(earlier.id, task.id)) return error.InvalidOptions;
    }
}

fn sameSet(received: []const []const u8, declared: []const []const u8) bool {
    if (received.len != declared.len) return false;
    for (received, 0..) |name, i| if (!wire.includes(declared, name) or wire.includes(received[0..i], name)) return false;
    return true;
}

fn checkLine(line: []const u8) !void {
    if (line.len > wire.limits.logLineBytes) return error.LimitExceeded;
    if (!wire.text(line, wire.limits.logLineBytes)) return error.InvalidParams;
}

fn empty(value: wire.Value) bool {
    return value == .object and value.object.count() == 0;
}

fn ms(n: i96) i96 {
    return n * std.time.ns_per_ms;
}

fn codeFor(err: anyerror) wire.Code {
    return switch (err) {
        error.InvalidParams => .invalid_params,
        error.IncompatibleProtocol => .incompatible,
        error.RequiredGrantUnavailable => .required_grant,
        error.PermissionDenied => .denied,
        error.ResourceUnavailable => .unavailable,
        error.StaleDocument => .stale,
        error.LimitExceeded => .limit,
        error.IllegalLifecycle => .lifecycle,
        error.DeadlineExceeded => .deadline,
        error.Cancelled => .cancelled,
        error.UnknownMethod => .unknown_method,
        else => .internal,
    };
}

fn remoteError(code: wire.Code) anyerror {
    return switch (code) {
        .denied => error.PermissionDenied,
        .unavailable => error.ResourceUnavailable,
        .stale => error.StaleDocument,
        .limit => error.LimitExceeded,
        .deadline => error.DeadlineExceeded,
        .cancelled => error.Cancelled,
        else => error.RemoteRejected,
    };
}
