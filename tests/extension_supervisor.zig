const std = @import("std");
const builtin = @import("builtin");
const adapters = @import("adapters");
const application = @import("application");
const foundation = @import("foundation");
const sup = application.extension_supervisor;
const Fixtures = @import("extension_discovery.zig").Fixtures;
const options = @import("build_options");
const a = std.testing.allocator;
const io = std.testing.io;
const source_text = @embedFile("arabic_sample");
const package_dir = "dev/العربية";
const package_id = "example.arabic";
const command_name = package_id ++ ".inspect";
const provider_name = package_id ++ ".build";
const doc: sup.Document = .{ .root = "local", .path = "src/نص.zig", .version = 2 };
const roots: []const sup.Root = &.{.{ .id = doc.root, .name = "مشروع Zig" }};
const grants: []const []const u8 = &.{ "commands:execute", "tasks:provide", "documents:read", "diagnostics:publish", "notifications:show", "output:write", "future:optional" };

const manifest =
    \\{"manifestVersion":1,"id":"example.arabic","version":"0.1.0","displayName":"العربية",
    \\"protocol":{"major":1,"minor":2},"entrypoints":{"macos-arm64":"bin/arabic"},
    \\"activationEvents":["onCommand:example.arabic.inspect"],
    \\"permissions":["commands:execute","tasks:provide","documents:read","diagnostics:publish","notifications:show","output:write","future:optional"],
    \\"requiredPermissions":["documents:read"],"contributes":{
    \\"commands":[{"id":"example.arabic.inspect","title":"افحص"}],
    \\"taskProviders":[{"id":"example.arabic.build","title":"بناء"}],
    \\"languages":[{"id":"ar-zig","name":"نص عربي","filenames":["نص.zig"]}]}}
;

const Clock = adapters.SystemClock;
const Adapter = adapters.LocalExtensionProcess;

const Host = struct {
    diagnostics: usize = 0,
    notifications: usize = 0,
    cleanups: usize = 0,
    states: [24]sup.State = undefined,
    states_len: usize = 0,
    last: ?std.meta.Tag(sup.Outcome) = null,
    completions: usize = 0,
    invalid_results: usize = 0,
    task_ok: bool = false,
    stop_during_start: ?*sup.Supervisor = null,
    reentrant_stop: ?anyerror = null,

    fn host(self: *Host) sup.Host {
        return .{ .context = self, .document = read, .publish = publish, .notify = notice, .clear = clear };
    }

    fn observer(self: *Host) sup.Observer {
        return .{ .context = self, .changed = change };
    }

    fn complete(self: *Host) sup.Completion {
        return .{ .context = self, .done = done };
    }

    fn read(_: *anyopaque, reference: sup.Document) error{ Unavailable, StaleDocument }![]const u8 {
        if (!std.mem.eql(u8, reference.root, doc.root) or !std.mem.eql(u8, reference.path, doc.path)) return error.Unavailable;
        if (reference.version != doc.version) return error.StaleDocument;
        return source_text;
    }

    fn publish(raw: *anyopaque, reference: sup.Document, diagnostics: []const sup.Diagnostic) error{ Unavailable, StaleDocument }!void {
        const self: *Host = @ptrCast(@alignCast(raw));
        const bytes = try read(raw, reference);
        if (diagnostics.len != 1) return error.Unavailable;
        const range = diagnostics[0].range;
        if (!std.mem.eql(u8, bytes[range.startByte..range.endByte], "نص")) return error.Unavailable;
        self.diagnostics += 1;
    }

    fn notice(raw: *anyopaque, _: sup.NoticeSeverity, text: []const u8) void {
        const self: *Host = @ptrCast(@alignCast(raw));
        if (std.mem.eql(u8, text, "تم")) self.notifications += 1;
    }

    fn clear(raw: *anyopaque) void {
        const self: *Host = @ptrCast(@alignCast(raw));
        self.cleanups += 1;
        self.diagnostics = 0;
    }

    fn change(raw: *anyopaque, state: sup.State) void {
        const self: *Host = @ptrCast(@alignCast(raw));
        self.states[self.states_len] = state;
        self.states_len += 1;
        if (state != .starting) return;
        if (self.stop_during_start) |service| service.stop() catch |err| {
            self.reentrant_stop = err;
        };
    }

    fn done(raw: *anyopaque, _: u64, outcome: sup.Outcome) void {
        const self: *Host = @ptrCast(@alignCast(raw));
        self.last = std.meta.activeTag(outcome);
        self.completions += 1;
        if (outcome == .invalid_response) self.invalid_results += 1;
        if (outcome == .tasks) {
            const tasks = outcome.tasks;
            self.task_ok = tasks.len == 1 and std.mem.eql(u8, tasks[0].label, "بناء");
        }
    }
};

fn setup(f: *Fixtures, mode: []const u8, contents: []const u8) !application.extension_discovery.Catalog {
    const image = try std.Io.Dir.cwd().readFileAlloc(io, options.extension_worker, f.arena.allocator(), .limited(8 * 1024 * 1024));
    try f.manifest(package_dir, contents);
    try f.executable(package_dir, image, 0o700);
    try f.temp.dir.writeFile(io, .{ .sub_path = package_dir ++ "/mode", .data = mode });
    return f.catalog();
}

fn worker(clock: *const Clock, adapter: *Adapter, host: *Host) sup.Supervisor {
    return .{ .a = a, .clock = clock.clock(), .factory = adapter.factory(), .ide_version = "0.0.0", .host = host.host(), .observer = host.observer() };
}

fn start(service: *sup.Supervisor, catalog: *const application.extension_discovery.Catalog, fixture: *const Fixtures) !void {
    try service.prepare(&catalog.entries[0], fixture.dev, .{ .trusted = true, .permissions = grants, .roots = roots });
    try service.start();
}

fn now() i96 {
    return std.Io.Clock.awake.now(io).nanoseconds;
}

fn pause() !void {
    try std.Io.sleep(io, .fromMilliseconds(2), .awake);
}

fn waitState(service: *sup.Supervisor, state: sup.State, timeout_ms: i96) !void {
    const end = now() + timeout_ms * std.time.ns_per_ms;
    while (now() < end) {
        service.tick();
        if (service.state == state) return;
        if (service.state == .failed) break;
        try pause();
    }
    std.debug.print("waited for {s}, got {s}, failure {any}\n", .{ @tagName(state), @tagName(service.state), service.failure });
    return error.ExtensionStateTimeout;
}

fn awaitCalls(service: *sup.Supervisor, host: *Host, count: usize) !void {
    const end = now() + 6 * std.time.ns_per_s;
    while (host.completions < count and now() < end) {
        service.tick();
        try pause();
    }
    try std.testing.expectEqual(count, host.completions);
}

fn request(cancel: *const foundation.cancellation.Source, deadline_ms: i96) @import("ports").Request {
    return .{ .cancellation = cancel.token(), .deadline = .{ .ns = now() + deadline_ms * std.time.ns_per_ms } };
}

fn readPid(f: *Fixtures, comptime name: []const u8) !std.posix.pid_t {
    const text = try f.temp.dir.readFileAlloc(io, package_dir ++ "/" ++ name, f.arena.allocator(), .limited(32));
    return std.fmt.parseInt(std.posix.pid_t, text, 10);
}

fn reaped(pid: std.posix.pid_t) !void {
    try std.testing.expectError(error.ProcessNotFound, std.posix.kill(pid, @enumFromInt(0)));
}

fn mac() !void {
    if (builtin.os.tag != .macos or builtin.cpu.arch != .aarch64) return error.SkipZigTest;
}

test "ZIT-161–166 Mac startup gates dispatch, reads Arabic source and shuts down in order" {
    try mac();
    var f = try Fixtures.init();
    defer f.deinit();
    var catalog = try setup(&f, "healthy", manifest);
    defer catalog.deinit();
    const clock: Clock = .{ .io = io };
    var adapter: Adapter = .{ .io = io };
    var host: Host = .{};
    var service = worker(&clock, &adapter, &host);
    defer service.deinit();
    host.stop_during_start = &service;
    var cancel: foundation.cancellation.Source = .{};
    try std.testing.expectError(error.IllegalExtensionTransition, service.start());
    try std.testing.expectError(error.TrustRequired, service.prepare(&catalog.entries[0], f.dev, .{ .trusted = false }));
    try std.testing.expectError(error.RequiredGrantUnavailable, service.prepare(&catalog.entries[0], f.dev, .{ .trusted = true }));
    try start(&service, &catalog, &f);
    try std.testing.expectEqual(error.ExtensionBusy, host.reentrant_stop.?);
    try std.testing.expectError(error.ExtensionPermissionDenied, service.execute(command_name, doc, request(&cancel, 5000), host.complete()));
    try std.testing.expectError(error.IllegalExtensionTransition, service.start());
    try waitState(&service, .active, 5000);
    try std.testing.expect(service.granted("documents:read"));
    try std.testing.expect(!service.granted("future:optional"));
    const pid = try readPid(&f, "first-pid");
    _ = try service.execute(command_name, doc, request(&cancel, 5000), host.complete());
    try awaitCalls(&service, &host, 1);
    try std.testing.expectEqual(.command, host.last.?);
    try std.testing.expectEqual(@as(usize, 1), host.diagnostics);
    try std.testing.expectEqual(@as(usize, 1), host.notifications);
    try std.testing.expect(service.stdout_ignored >= 1);
    try std.testing.expectEqual(@as(usize, ("fixture-private-stderr\n" ** 1024).len), service.stderr_redacted_bytes);
    const log = service.logs.view(f.arena.allocator(), .extension);
    try std.testing.expectEqual(@as(usize, 40), log.lines.len);
    try std.testing.expect(log.dropped >= 4);
    for (log.lines) |line| try std.testing.expectEqualStrings("مخرجات عربية", line);

    _ = try service.provide(provider_name, doc.root, request(&cancel, 5000), host.complete());
    try awaitCalls(&service, &host, 2);
    try std.testing.expectEqual(.tasks, host.last.?);
    try std.testing.expect(host.task_ok);
    try service.stop();
    try waitState(&service, .stopped, 2000);
    try reaped(pid);
    try f.temp.dir.access(io, package_dir ++ "/graceful", .{});
    try std.testing.expectEqualSlices(sup.State, &.{ .validated, .inactive, .starting, .active, .stopping, .stopped }, host.states[0..host.states_len]);
    try std.testing.expectEqual(@as(usize, 1), host.cleanups);
    try std.testing.expectEqual(@as(usize, 0), host.diagnostics);
}

test "ZIT-167 worker signal death restarts once and leaves the other worker active" {
    try mac();
    var f = try Fixtures.init();
    defer f.deinit();
    var catalog = try setup(&f, "crash_always", manifest);
    defer catalog.deinit();
    var other = try Fixtures.init();
    defer other.deinit();
    const other_manifest = try std.mem.replaceOwned(u8, other.arena.allocator(), manifest, package_id, "example.other");
    var other_catalog = try setup(&other, "healthy", other_manifest);
    defer other_catalog.deinit();
    const clock: Clock = .{ .io = io };
    var adapter: Adapter = .{ .io = io };
    var host: Host = .{};
    var other_host: Host = .{};
    var crashing = worker(&clock, &adapter, &host);
    defer crashing.deinit();
    var healthy = worker(&clock, &adapter, &other_host);
    defer healthy.deinit();
    try start(&crashing, &catalog, &f);
    try start(&healthy, &other_catalog, &other);
    try waitState(&crashing, .active, 5000);
    try waitState(&healthy, .active, 5000);
    const original_pid = try readPid(&f, "first-pid");
    const healthy_pid = try readPid(&other, "first-pid");
    var cancel: foundation.cancellation.Source = .{};
    _ = try crashing.execute(command_name, null, request(&cancel, 5000), host.complete());
    try awaitCalls(&crashing, &host, 1);
    try std.testing.expectEqual(.disconnected, host.last.?);
    try waitState(&crashing, .active, 5000);
    try std.testing.expectEqual(@as(usize, 1), crashing.restarts);
    const replacement_pid = try readPid(&f, "last-pid");
    try std.testing.expect(original_pid != replacement_pid);
    try reaped(original_pid);

    _ = try healthy.provide("example.other.build", doc.root, request(&cancel, 5000), other_host.complete());
    try awaitCalls(&healthy, &other_host, 1);
    try std.testing.expect(other_host.task_ok);
    _ = try crashing.execute(command_name, null, request(&cancel, 5000), host.complete());
    try waitState(&crashing, .failed, 5000);
    try reaped(replacement_pid);
    try std.testing.expectEqual(@as(usize, 1), crashing.restarts);
    try std.testing.expectEqual(@as(usize, 2), host.completions);
    try std.testing.expectEqual(.active, healthy.state);
    try serviceStop(&healthy, healthy_pid);
}

fn serviceStop(service: *sup.Supervisor, pid: std.posix.pid_t) !void {
    try service.stop();
    try waitState(service, .stopped, 2000);
    try reaped(pid);
}

test "ZIT-163 and ZIT-165 startup rejects wrong identity, missing grants and timeout without restart" {
    try mac();
    const clock: Clock = .{ .io = io };
    var adapter: Adapter = .{ .io = io };
    const scenarios: []const struct { []const u8, anyerror } = &.{
        .{ "bad_identity", error.ExtensionIdentityMismatch },
        .{ "bad_grants", error.RequiredGrantUnavailable },
        .{ "bad_protocol", error.IncompatibleExtensionProtocol },
        .{ "startup_timeout", error.ExtensionStartupTimeout },
    };
    for (scenarios) |scenario| {
        var f = try Fixtures.init();
        defer f.deinit();
        var catalog = try setup(&f, scenario[0], manifest);
        defer catalog.deinit();
        var host: Host = .{};
        var service = worker(&clock, &adapter, &host);
        defer service.deinit();
        try start(&service, &catalog, &f);
        try waitState(&service, .failed, 6000);
        try std.testing.expectEqual(scenario[1], service.failure.?);
        try std.testing.expectEqual(@as(usize, 0), service.restarts);
        try reaped(try readPid(&f, "first-pid"));
    }
}

test "ZIT-165 Mac cancellation retires late results and request deadlines clean up a stalled worker" {
    try mac();
    const clock: Clock = .{ .io = io };
    var adapter: Adapter = .{ .io = io };
    for ([_][]const u8{ "cancel", "ignore_cancel" }, 0..) |mode, index| {
        var f = try Fixtures.init();
        defer f.deinit();
        var catalog = try setup(&f, mode, manifest);
        defer catalog.deinit();
        var host: Host = .{};
        var service = worker(&clock, &adapter, &host);
        defer service.deinit();
        try start(&service, &catalog, &f);
        try waitState(&service, .active, 5000);
        const pid = try readPid(&f, "first-pid");
        var cancel: foundation.cancellation.Source = .{};
        _ = try service.execute(command_name, null, request(&cancel, if (index == 0) 5000 else 90), host.complete());
        if (index == 0) {
            const until = now() + 2 * std.time.ns_per_s;
            while (now() < until) {
                service.tick();
                if (f.temp.dir.access(io, package_dir ++ "/command-seen", .{})) |_| break else |err| switch (err) {
                    error.FileNotFound => try pause(),
                    else => return err,
                }
            }
            try f.temp.dir.access(io, package_dir ++ "/command-seen", .{});
            _ = cancel.cancel();
            try awaitCalls(&service, &host, 1);
            try std.testing.expectEqual(.cancelled, host.last.?);
            const deadline = now() + 2 * std.time.ns_per_s;
            while (service.stdout_ignored == 0 and now() < deadline) {
                service.tick();
                try pause();
            }
            try std.testing.expectEqual(@as(usize, 1), service.stdout_ignored);
            try std.testing.expectEqual(@as(usize, 1), host.completions);
            try f.temp.dir.access(io, package_dir ++ "/cancel-seen", .{});
            try serviceStop(&service, pid);
        } else {
            try awaitCalls(&service, &host, 1);
            try std.testing.expectEqual(.timed_out, host.last.?);
            try waitState(&service, .failed, 1000);
            try std.testing.expectEqual(error.ExtensionCancellationTimeout, service.failure.?);
            try reaped(pid);
        }
    }
}

test "ZIT-162 and ZIT-168 launch revalidates approval and force-reaps nonresponsive shutdown" {
    try mac();
    const clock: Clock = .{ .io = io };
    var adapter: Adapter = .{ .io = io };
    var host: Host = .{};
    var f = try Fixtures.init();
    defer f.deinit();
    var catalog = try setup(&f, "shutdown_timeout", manifest);
    defer catalog.deinit();
    var service = worker(&clock, &adapter, &host);
    defer service.deinit();
    try start(&service, &catalog, &f);
    try waitState(&service, .active, 5000);
    const pid = try readPid(&f, "first-pid");
    try service.stop();
    try waitState(&service, .failed, 2500);
    try std.testing.expectEqual(error.ExtensionShutdownTimeout, service.failure.?);
    try reaped(pid);
    const descendant = try readPid(&f, "descendant-pid");
    const until = now() + std.time.ns_per_s;
    while (now() < until) {
        std.posix.kill(descendant, @enumFromInt(0)) catch |err| switch (err) {
            error.ProcessNotFound => break,
            else => return err,
        };
        try pause();
    }
    try reaped(descendant);

    try f.temp.dir.rename(package_dir ++ "/bin/arabic", f.temp.dir, package_dir ++ "/bin/old", io);
    try f.temp.dir.symLink(io, "old", package_dir ++ "/bin/arabic", .{});
    try f.temp.dir.deleteFile(io, package_dir ++ "/first-pid");
    try service.start();
    try waitState(&service, .failed, 1000);
    try std.testing.expect(service.failure != null);
    try std.testing.expectError(error.FileNotFound, f.temp.dir.access(io, package_dir ++ "/first-pid", .{}));
}

test "ZIT-164 Mac wrong-shaped command result completes only its own request" {
    try mac();
    var f = try Fixtures.init();
    defer f.deinit();
    var catalog = try setup(&f, "wrong_result", manifest);
    defer catalog.deinit();
    const clock: Clock = .{ .io = io };
    var adapter: Adapter = .{ .io = io };
    var host: Host = .{};
    var service = worker(&clock, &adapter, &host);
    defer service.deinit();
    try start(&service, &catalog, &f);
    try waitState(&service, .active, 5000);
    var cancel: foundation.cancellation.Source = .{};
    _ = try service.execute(command_name, null, request(&cancel, 5000), host.complete());
    _ = try service.provide(provider_name, doc.root, request(&cancel, 5000), host.complete());
    try awaitCalls(&service, &host, 2);
    try std.testing.expect(host.task_ok);
    try std.testing.expectEqual(@as(usize, 1), host.invalid_results);
    try std.testing.expectEqual(@as(usize, 1), service.stdout_ignored);
    try serviceStop(&service, try readPid(&f, "first-pid"));
}

test "ZIT-162 Mac probe CLI previews approval and then performs a graceful handshake" {
    try mac();
    var f = try Fixtures.init();
    defer f.deinit();
    const optional = try std.mem.replaceOwned(u8, f.arena.allocator(), manifest, "\"requiredPermissions\":[\"documents:read\"]", "\"requiredPermissions\":[]");
    var catalog = try setup(&f, "healthy", optional);
    defer catalog.deinit();
    const binary = try std.Io.Dir.cwd().realPathFileAlloc(io, options.zigide_executable, f.arena.allocator());
    var environment: std.process.Environ.Map = .init(a);
    defer environment.deinit();
    try environment.put("HOME", f.home);
    try environment.put("ZIGIDE_TEST_INHERITED_SENTINEL", "must-stay-in-parent");
    for ([_]bool{ false, true }) |trust| {
        const argv: []const []const u8 = if (trust)
            &.{ binary, "zigide.extensions.probe", "--trust", package_id, f.dev }
        else
            &.{ binary, "zigide.extensions.probe", package_id, f.dev };
        const result = try std.process.run(a, io, .{ .argv = argv, .cwd = .{ .dir = f.temp.dir }, .environ_map = &environment, .stdout_limit = .limited(4096), .stderr_limit = .limited(4096) });
        defer a.free(result.stdout);
        defer a.free(result.stderr);
        errdefer std.debug.print("probe output: {s}\n{s}", .{ result.stdout, result.stderr });
        try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, result.term);
        try std.testing.expect(std.mem.indexOf(u8, result.stdout, "Run trusted local extension example.arabic") != null);
        if (trust) {
            try std.testing.expect(std.mem.indexOf(u8, result.stdout, "initialized, shut down, and was reaped") != null);
            try reaped(try readPid(&f, "first-pid"));
        } else try std.testing.expectError(error.FileNotFound, f.temp.dir.access(io, package_dir ++ "/first-pid", .{}));
    }
}
