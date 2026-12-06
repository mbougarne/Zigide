const std = @import("std");
const builtin = @import("builtin");
const application = @import("application");
const adapters = @import("adapters");
const commands = @import("commands");
const foundation = @import("foundation");
const extension = application.extension_contributions;
const discover = application.extension_discovery;
const diagnostic = application.diagnostics;
const keys = application.configuration.keybindings;
const Fixtures = @import("extension_discovery.zig").Fixtures;
const worker = @import("build_options").extension_worker;
const source_text = @embedFile("arabic_sample");
const a = std.testing.allocator;
const io = std.testing.io;
const arabic_file = "workspace/src/نص.zig";

const manifest =
    \\{"manifestVersion":1,"id":"example.arabic","version":"0.1.0","displayName":"العربية",
    \\"protocol":{"major":1,"minor":0},"entrypoints":{"macos-arm64":"bin/arabic"},
    \\"activationEvents":["onCommand:example.arabic.inspect"],
    \\"permissions":["commands:execute","tasks:provide","documents:read","diagnostics:publish","notifications:show","output:write"],
    \\"requiredPermissions":["documents:read"],"contributes":{
    \\"commands":[{"id":"example.arabic.inspect","title":"Inspect Arabic"}],
    \\"keybindings":[{"command":"example.arabic.inspect","key":"ctrl+shift+i"}],
    \\"taskProviders":[{"id":"example.arabic.build","title":"بناء"}],
    \\"languages":[{"id":"ar-note","name":"نص عربي","extensions":[".ar"]}]}}
;
const dormant =
    \\{"manifestVersion":1,"id":"example.notes","version":"0.1.0","displayName":"Notes",
    \\"protocol":{"major":1,"minor":0},"contributes":{"languages":[{"id":"notes",
    \\"name":"عنوان","filenames":["ملاحظات.ar"],"extensions":[".note"]}]}}
;
const denied =
    \\{"manifestVersion":1,"id":"example.denied","version":"0.1.0","displayName":"Denied",
    \\"protocol":{"major":1,"minor":0},"entrypoints":{"macos-arm64":"bin/arabic"},
    \\"activationEvents":["onCommand:example.denied.inspect"],"permissions":["commands:execute"],
    \\"contributes":{"commands":[{"id":"example.denied.inspect","title":"Check Denial"}]}}
;

fn package(f: *Fixtures, folder: []const u8, mode: []const u8, json: []const u8, bytes: []const u8) !void {
    try f.manifest(folder, json);
    try f.executable(folder, bytes, 0o700);
    const mode_path = try std.fs.path.join(f.arena.allocator(), &.{ folder, "mode" });
    try f.temp.dir.writeFile(io, .{ .sub_path = mode_path, .data = mode });
}

fn openWorkspace(f: *Fixtures, service: *application.Workspace) !application.DocumentId {
    try f.temp.dir.createDirPath(io, "workspace/src");
    try f.temp.dir.writeFile(io, .{ .sub_path = arabic_file, .data = source_text });
    try service.open(f.home, "workspace", null);
    const file = try std.fs.path.join(f.arena.allocator(), &.{ f.home, arabic_file });
    return service.openFile(file);
}

fn wait(owner: *extension.Manager) !void {
    const end = owner.clock.monotonic().ns + 7 * std.time.ns_per_s;
    while (owner.actionPending() and owner.clock.monotonic().ns < end) {
        owner.tick();
        try std.Io.sleep(io, .fromMilliseconds(2), .awake);
    }
    try std.testing.expect(!owner.actionPending());
}

fn approve(owner: *extension.Manager, registry: *commands.Registry, id: []const u8, token: foundation.cancellation.Token) !void {
    try registry.dispatch(id, .none, token);
    try std.testing.expect(owner.consent() != null);
    owner.confirm(true);
    try wait(owner);
}

fn count(store: *const diagnostic.Store, source: diagnostic.Owner) usize {
    var result: usize = 0;
    for (store.sets) |slot| {
        if (slot) |set| if (set.key.owner == source) {
            result += set.rows.len;
        };
    }
    return result;
}

fn mac() !void {
    if (builtin.os.tag != .macos or builtin.cpu.arch != .aarch64) return error.SkipZigTest;
}

fn discard(_: *anyopaque, _: application.WorkspacePrompt) !application.WorkspaceDecision {
    return .discard;
}

test "ZIT-169–176 contributed command lazily activates, publishes Arabic diagnostics and revokes only its owner" {
    try mac();
    var f = try Fixtures.init();
    defer f.deinit();
    const binary = try std.Io.Dir.cwd().readFileAlloc(io, worker, f.arena.allocator(), .limited(8 * 1024 * 1024));
    try package(&f, "dev/arabic", "healthy", manifest, binary);
    const other = try std.mem.replaceOwned(u8, f.arena.allocator(), manifest, "example.arabic", "example.second");
    try package(&f, "dev/second", "healthy", other, binary);
    try f.manifest("dev/notes", dormant);
    var catalog = try f.catalog();
    defer catalog.deinit();
    var resources: adapters.LocalResources = .{ .io = io };
    var files: adapters.LocalFiles = .{ .io = io };
    var app = application.Workspace.init(a, resources.port());
    defer app.deinit();
    defer app.close(.{ .context = &app, .decide = discard }) catch unreachable;
    app.files = files.port();
    const doc = try openWorkspace(&f, &app);
    var registry = commands.Registry.init(a);
    defer registry.deinit();
    var store: diagnostic.Store = .{ .a = a };
    defer store.reset();
    var process: adapters.LocalExtensionProcess = .{ .io = io };
    const clock: adapters.SystemClock = .{ .io = io };
    var manager: extension.Manager = .{
        .a = a,
        .registry = &registry,
        .session = &app.session,
        .problems = &store,
        .clock = clock.clock(),
        .factory = process.factory(),
        .ide_version = "0.0.0",
    };
    defer manager.deinit();
    try manager.install(&catalog, .{ .user = f.user, .development = f.dev });
    try std.testing.expectEqualStrings("Zig", manager.language(arabic_file).?);
    try std.testing.expectEqualStrings("عنوان", manager.language("ملاحظات.ar").?);
    try std.testing.expectEqualStrings("نص عربي", manager.language("other.ar").?);
    try std.testing.expectError(error.FileNotFound, f.temp.dir.access(io, "dev/arabic/first-pid", .{}));

    const Override = struct {
        fn call(raw: *anyopaque, _: commands.Arguments, _: foundation.cancellation.Token) !void {
            const used: *bool = @ptrCast(@alignCast(raw));
            used.* = true;
        }
    };
    var used = false;
    const override = try registry.register("zigide.test.override", .{ .context = &used, .call = Override.call });
    defer override.dispose() catch unreachable;
    const chord = try keys.Chord.parse("ctrl+shift+i");
    var input: keys.Input = .{};
    var cancel: foundation.cancellation.Source = .{};
    const bindings = manager.keybindings(f.arena.allocator());
    try std.testing.expectEqual(.dispatched, try input.press(.{
        .user = &.{.{ .chord = chord, .command = "zigide.test.override", .entry = 1 }},
        .defaults = &.{},
        .extensions = bindings,
    }, &registry, chord.first, clock.clock().monotonic(), cancel.token()));
    try std.testing.expect(used);
    try std.testing.expect(manager.consent() == null);
    try std.testing.expectEqual(.dispatched, try input.press(.{ .user = &.{}, .defaults = &.{}, .extensions = bindings }, &registry, chord.first, clock.clock().monotonic(), cancel.token()));
    try std.testing.expectEqualStrings("example.arabic", manager.consent().?.id);
    try std.testing.expectError(error.FileNotFound, f.temp.dir.access(io, "dev/arabic/first-pid", .{}));
    manager.confirm(false);
    try std.testing.expectError(error.FileNotFound, f.temp.dir.access(io, "dev/arabic/first-pid", .{}));

    const stale_handle = try registry.lookup("example.arabic.inspect");
    try stale_handle.dispatch(.none, cancel.token());
    manager.confirm(true);
    try wait(&manager);
    try f.temp.dir.access(io, "dev/arabic/command-ok", .{});
    try std.testing.expectEqual(@as(usize, 1), count(&store, .extension));
    for (store.sets) |slot| if (slot) |set| {
        const row = set.rows[0];
        const span = row.target.?.buffer.span;
        try std.testing.expectEqualStrings("نص", source_text[span.start..span.end]);
        try std.testing.expectEqualStrings("نتيجة عربية", row.entry.message);
    };
    try std.testing.expectEqualStrings("example.arabic", manager.notice().?.owner);
    const logs = manager.outputView(f.arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, logs.lines[0], "example.arabic") != null);
    try std.testing.expect(logs.dropped > 0);

    try approve(&manager, &registry, "example.second.inspect", cancel.token());
    try f.temp.dir.access(io, "dev/second/command-ok", .{});
    try std.testing.expectEqual(@as(usize, 2), count(&store, .extension));
    _ = try store.replace(.{ .owner = .build }, null, &.{.{ .entry = .{ .severity = .warning, .message = "Build warning" } }}, false);

    try registry.dispatch("zigide.extensions.tasks.example.arabic.build", .none, cancel.token());
    try wait(&manager);
    try std.testing.expectEqualStrings("بناء", manager.tasks[0].label);
    try std.testing.expect(manager.chooseTask(3) == null);
    const authorization = manager.chooseTask(0).?;
    try std.testing.expect(manager.taskAllowed(authorization));
    try registry.dispatch("zigide.extensions.stop.example.arabic", .none, cancel.token());
    try std.testing.expect(!manager.taskAllowed(authorization));
    try wait(&manager);
    try std.testing.expectError(error.UnknownCommand, stale_handle.dispatch(.none, cancel.token()));
    try registry.dispatch("example.second.inspect", .none, cancel.token());
    try wait(&manager);
    try std.testing.expectEqual(@as(usize, 1), count(&store, .extension));
    try std.testing.expectEqual(@as(usize, 1), count(&store, .build));
    try f.temp.dir.access(io, "dev/arabic/graceful", .{});

    try app.session.edit(doc, &.{.{ .start = source_text.len, .end = source_text.len, .inserted = "// محرر\n" }});
    manager.tick();
    try std.testing.expectEqual(@as(usize, 0), count(&store, .extension));
    try std.testing.expectEqual(@as(usize, 1), count(&store, .build));
}

test "ZIT-173 and ZIT-176 denies ungranted reads and rejects unsupported contribution types" {
    try mac();
    var f = try Fixtures.init();
    defer f.deinit();
    const binary = try std.Io.Dir.cwd().readFileAlloc(io, worker, f.arena.allocator(), .limited(8 * 1024 * 1024));
    try package(&f, "dev/denied", "denied_read", denied, binary);
    const crashing = try std.mem.replaceOwned(u8, f.arena.allocator(), denied, "example.denied", "example.crash");
    try package(&f, "dev/crash", "crash_always", crashing, binary);
    for ([_][]const u8{ "menus", "themes", "views", "webviews", "debuggers", "ui" }) |unsupported| {
        const owned = f.arena.allocator();
        const field = try std.fmt.allocPrint(owned, "\"contributes\":{{\"{s}\":[],", .{unsupported});
        const bad = try std.mem.replaceOwned(u8, owned, dormant, "\"contributes\":{", field);
        try f.manifest(try std.fmt.allocPrint(owned, "dev/bad-{s}", .{unsupported}), bad);
    }
    var catalog = try f.catalog();
    defer catalog.deinit();
    for (catalog.entries[0..6]) |entry| try std.testing.expectEqual(.invalid_manifest, entry.status);
    var resources: adapters.LocalResources = .{ .io = io };
    var files: adapters.LocalFiles = .{ .io = io };
    var app = application.Workspace.init(a, resources.port());
    defer app.deinit();
    defer app.close(.{ .context = &app, .decide = discard }) catch unreachable;
    app.files = files.port();
    _ = try openWorkspace(&f, &app);
    var registry = commands.Registry.init(a);
    defer registry.deinit();
    var store: diagnostic.Store = .{ .a = a };
    defer store.reset();
    var process: adapters.LocalExtensionProcess = .{ .io = io };
    const clock: adapters.SystemClock = .{ .io = io };
    var manager: extension.Manager = .{
        .a = a,
        .registry = &registry,
        .session = &app.session,
        .problems = &store,
        .clock = clock.clock(),
        .factory = process.factory(),
        .ide_version = "0.0.0",
    };
    defer manager.deinit();
    try manager.install(&catalog, .{ .user = f.user, .development = f.dev });
    var cancel: foundation.cancellation.Source = .{};
    try approve(&manager, &registry, "example.denied.inspect", cancel.token());
    try f.temp.dir.access(io, "dev/denied/command-ok", .{});
    try std.testing.expectEqual(@as(usize, 0), count(&store, .extension));
    try std.testing.expect(manager.language("ملاحظات.ar") == null);
    const stale = try registry.lookup("example.crash.inspect");
    try approve(&manager, &registry, "example.crash.inspect", cancel.token());
    const end = clock.clock().monotonic().ns + 6 * std.time.ns_per_s;
    while (clock.clock().monotonic().ns < end) {
        manager.tick();
        if (registry.lookup("example.crash.inspect")) |fresh| {
            if (fresh.serial != stale.serial) break;
        } else |_| {}
        try std.Io.sleep(io, .fromMilliseconds(2), .awake);
    }
    try std.testing.expectError(error.UnknownCommand, stale.dispatch(.none, cancel.token()));
    try registry.dispatch("example.crash.inspect", .none, cancel.token());
    const cleanup = clock.clock().monotonic().ns + 3 * std.time.ns_per_s;
    while (clock.clock().monotonic().ns < cleanup) {
        manager.tick();
        _ = registry.lookup("example.crash.inspect") catch break;
        try std.Io.sleep(io, .fromMilliseconds(2), .awake);
    }
    try std.testing.expectError(error.UnknownCommand, registry.lookup("example.crash.inspect"));
    try registry.dispatch("example.denied.inspect", .none, cancel.token());
    try wait(&manager);
    try std.testing.expect(manager.consent() == null);
}

test "ZIT-182 standalone SDK packages activate through the host and clear owned Arabic diagnostics" {
    try mac();
    const build = @import("build_options");
    const examples = .{
        .{ "dev/arabic", "zigide-arabic-diagnostics", build.extension_example_arabic, @embedFile("example_arabic_manifest") },
        .{ "dev/hello", "zigide-hello", build.extension_example_command, @embedFile("example_command_manifest") },
    };
    var f = try Fixtures.init();
    defer f.deinit();
    inline for (examples) |example| {
        const image = try std.Io.Dir.cwd().readFileAlloc(io, example[2], f.arena.allocator(), .limited(8 * 1024 * 1024));
        try f.manifest(example[0], example[3]);
        try f.executableAt(example[0], example[1], image, 0o700);
    }
    var catalog = try f.catalog();
    defer catalog.deinit();
    try std.testing.expectEqual(@as(usize, 2), catalog.entries.len);
    for (catalog.entries) |entry| try std.testing.expectEqual(.inactive, entry.status);

    var resources: adapters.LocalResources = .{ .io = io };
    var files: adapters.LocalFiles = .{ .io = io };
    var app = application.Workspace.init(a, resources.port());
    defer app.deinit();
    defer app.close(.{ .context = &app, .decide = discard }) catch unreachable;
    app.files = files.port();
    _ = try openWorkspace(&f, &app);
    var registry = commands.Registry.init(a);
    defer registry.deinit();
    var store: diagnostic.Store = .{ .a = a };
    defer store.reset();
    const clock: adapters.SystemClock = .{ .io = io };
    var factory: adapters.LocalExtensionProcess = .{ .io = io };
    var manager: extension.Manager = .{
        .a = a,
        .registry = &registry,
        .session = &app.session,
        .problems = &store,
        .clock = clock.clock(),
        .factory = factory.factory(),
        .ide_version = "0.0.0",
    };
    defer manager.deinit();
    try manager.install(&catalog, .{ .user = f.user, .development = f.dev });
    const command = "example.arabic-diagnostics.inspect";
    const original = try registry.lookup(command);
    var cancellation: foundation.cancellation.Source = .{};
    try original.dispatch(.none, cancellation.token());
    try std.testing.expect(manager.consent() != null);
    try std.testing.expect(!manager.busy());
    manager.confirm(false);
    try std.testing.expect(!manager.busy());

    try approve(&manager, &registry, "example.hello.sayHello", cancellation.token());
    try std.testing.expectEqualStrings("Hello from the Zig extension SDK.", manager.notice().?.text);
    try approve(&manager, &registry, command, cancellation.token());
    try std.testing.expectEqual(@as(usize, 1), count(&store, .extension));
    const row = store.sets[0].?.rows[0];
    const span = row.target.?.buffer.span;
    try std.testing.expectEqualStrings("نص", source_text[span.start..span.end]);
    try std.testing.expectEqualStrings("تم العثور على نص عربي", row.entry.message);
    const log = manager.outputView(f.arena.allocator());
    try std.testing.expect(std.mem.indexOf(u8, log.lines[0], "نشر مثال Zig") != null);
    try registry.dispatch("zigide.extensions.stop.example.arabic-diagnostics", .none, cancellation.token());
    try wait(&manager);
    try std.testing.expectError(error.UnknownCommand, original.dispatch(.none, cancellation.token()));
    try std.testing.expectEqual(@as(usize, 0), count(&store, .extension));
    try registry.dispatch("example.hello.sayHello", .none, cancellation.token());
    try wait(&manager);
    try std.testing.expectEqualStrings("example.hello", manager.notice().?.owner);
    manager.stopAll();
    try wait(&manager);
    try std.testing.expect(!manager.busy());
}
