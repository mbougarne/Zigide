const std = @import("std");
const application = @import("application");
const config = application.configuration;
const config_commands = application.configuration_commands;
const adapters = @import("adapters");
const commands = @import("commands");
const foundation = @import("foundation");
const a = std.testing.allocator;
const io = std.testing.io;
const expect = std.testing.expect;
const eq = std.testing.expectEqual;

const Fixture = struct {
    temp: std.testing.TmpDir,
    paths: [3][]const u8,
    files: adapters.LocalFiles = .{ .io = io, .max_bytes = config.json.max_bytes },
    configuration: config.Configuration,
    clock: foundation.clock.ManualClock = .{},

    fn init(self: *Fixture) !void {
        self.temp = std.testing.tmpDir(.{});
        errdefer self.temp.cleanup();
        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const root = buffer[0..try self.temp.dir.realPath(io, &buffer)];
        var paths: config.Paths = .initFill(null);
        var count: usize = 0;
        errdefer for (self.paths[0..count]) |path| a.free(path);
        for (std.enums.values(config.Resource), &self.paths) |resource, *path| {
            path.* = try std.fs.path.join(a, &.{ root, @tagName(resource) });
            paths.set(resource, path.*);
            count += 1;
        }
        self.files = .{ .io = io, .max_bytes = config.json.max_bytes };
        self.clock = .{};
        self.configuration = config.Configuration.init(a, paths, self.files.port());
    }

    fn deinit(self: *Fixture) void {
        self.configuration.deinit();
        for (self.paths) |path| a.free(path);
        self.temp.cleanup();
    }

    fn write(self: *Fixture, resource: config.Resource, bytes: []const u8) !void {
        try self.temp.dir.writeFile(io, .{ .sub_path = @tagName(resource), .data = bytes });
    }

    fn disk(self: *Fixture, resource: config.Resource, bytes: []const u8) !void {
        const actual = try self.temp.dir.readFileAlloc(io, @tagName(resource), a, .limited(config.json.max_bytes));
        defer a.free(actual);
        try std.testing.expectEqualStrings(bytes, actual);
    }

    fn tick(self: *Fixture) !void {
        try self.clock.advance(250 * std.time.ns_per_ms);
        try self.configuration.poll(self.clock.monotonic_time);
    }

    fn effective(self: *Fixture, key: config.settings.Key, value: config.settings.Value, source: config.settings.Source) !void {
        try eq(config.settings.Effective{ .value = value, .source = source }, self.configuration.settings.get(key));
    }
};

const Changes = struct {
    configuration: *const config.Configuration,
    seen: *std.ArrayList(config.settings.Change),

    fn receive(raw: *anyopaque, change: config.settings.Change) void {
        const self: *Changes = @ptrCast(@alignCast(raw));
        if (change.layer == .workspace) {
            std.debug.assert(self.configuration.file(.workspace_settings).path != null);
        }
        self.seen.append(a, change) catch unreachable;
    }

    fn destroy(raw: *anyopaque, allocator: std.mem.Allocator) void {
        const self: *Changes = @ptrCast(@alignCast(raw));
        allocator.destroy(self);
    }
};

test "settings layer precedence, partial external edits, malformed reload and removal" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var changes: std.ArrayList(config.settings.Change) = .empty;
    defer changes.deinit(a);
    const observer = try a.create(Changes);
    observer.* = .{ .configuration = &f.configuration, .seen = &changes };
    const subscription = f.configuration.settings.changed.subscribe(.{
        .context = observer,
        .call = Changes.receive,
        .destroy = Changes.destroy,
    }) catch |err| {
        a.destroy(observer);
        return err;
    };
    defer subscription.dispose();

    try f.effective(.tab_size, .{ .integer = 4 }, .default);
    try f.write(.user_settings, "{\"editor.tabSize\":2,\"editor.fontSize\":18}");
    try f.tick();
    try f.effective(.tab_size, .{ .integer = 2 }, .user);
    try f.write(.workspace_settings, "{\"editor.tabSize\":8,\"editor.fontSize\":19,\"editor.wordWrap\":\"yes\"}");
    try f.tick();
    try f.effective(.tab_size, .{ .integer = 8 }, .workspace);
    try f.effective(.font_size, .{ .integer = 18 }, .user);
    try eq(@as(usize, 2), f.configuration.file(.workspace_settings).diagnostics.len);
    try f.write(.user_settings, "{\"editor.tabSize\":3,\"editor.fontSize\":18}");
    try f.tick();
    try expect(changes.items[2].layer_keys.contains(.tab_size));
    try eq(@as(usize, 0), changes.items[2].effective_keys.count());

    try f.write(.workspace_settings, "{\"editor.tabSize\":9,");
    try f.tick();
    try f.effective(.tab_size, .{ .integer = 8 }, .workspace);
    try eq(.malformed_json, f.configuration.file(.workspace_settings).diagnostics[0].code);
    try eq(@as(usize, 3), changes.items.len);
    try f.temp.dir.deleteFile(io, @tagName(config.Resource.workspace_settings));
    try f.tick();
    try f.effective(.tab_size, .{ .integer = 3 }, .user);
    try eq(config.settings.Layer.workspace, changes.items[3].layer);
    try expect(changes.items[3].effective_keys.contains(.tab_size));
    try eq(@as(usize, 0), f.configuration.file(.workspace_settings).diagnostics.len);
    try f.tick();
    try eq(@as(usize, 4), changes.items.len);
}

test "stale reloads are rejected after newer reads, workspace switch and successful save" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try f.write(.workspace_settings, "{\"editor.tabSize\":8}");
    var first = (try f.configuration.beginReload(.workspace_settings)).?;
    defer first.deinit();
    var older = try first.read(a, f.files.port());
    defer older.deinit();

    try f.write(.workspace_settings, "{\"editor.tabSize\":9}");
    var second = (try f.configuration.beginReload(.workspace_settings)).?;
    defer second.deinit();
    var newer = try second.read(a, f.files.port());
    defer newer.deinit();
    try expect(try f.configuration.apply(&newer));
    try expect(!try f.configuration.apply(&older));
    try expect(!try f.configuration.apply(&newer));
    try f.effective(.tab_size, .{ .integer = 9 }, .workspace);

    var third = (try f.configuration.beginReload(.workspace_settings)).?;
    defer third.deinit();
    var workspace_result = try third.read(a, f.files.port());
    defer workspace_result.deinit();
    try f.configuration.setWorkspacePath(null);
    try expect(!try f.configuration.apply(&workspace_result));
    try f.effective(.tab_size, .{ .integer = 4 }, .default);

    var fourth = (try f.configuration.beginReload(.user_settings)).?;
    defer fourth.deinit();
    var missing = try fourth.read(a, f.files.port());
    defer missing.deinit();
    _ = try f.configuration.save(.user_settings, "{\"editor.tabSize\":3}", null);
    try expect(!try f.configuration.apply(&missing));
    try f.effective(.tab_size, .{ .integer = 3 }, .user);
}

const Interrupt = struct {
    stage: adapters.FileStage,
    hits: usize = 0,

    fn call(raw: *anyopaque, stage: adapters.FileStage) !void {
        const self: *Interrupt = @ptrCast(@alignCast(raw));
        if (stage != self.stage) return;
        self.hits += 1;
        if (stage != .write or self.hits == 2) return error.Interrupted;
    }
};

test "changing one setting preserves siblings and detects concurrent disk edits" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try f.write(.user_settings, "{\"editor.tabSize\": 3}");
    try f.write(.workspace_settings, "{\"editor.tabSize\": 6,\"editor.insertSpaces\": false}");
    try f.tick();

    try f.configuration.saveSetting(.workspace, .tab_size, .{ .integer = 8 });
    try f.effective(.tab_size, .{ .integer = 8 }, .workspace);
    try f.effective(.insert_spaces, .{ .boolean = false }, .workspace);
    try f.configuration.saveSetting(.workspace, .tab_size, null);
    try f.effective(.tab_size, .{ .integer = 3 }, .user);
    try f.effective(.insert_spaces, .{ .boolean = false }, .workspace);

    const concurrent = "{\"editor.tabSize\": 11,\"editor.insertSpaces\": true}";
    try f.write(.workspace_settings, concurrent);
    try std.testing.expectError(error.ExternalChange, f.configuration.saveSetting(.workspace, .tab_size, .{ .integer = 12 }));
    try f.disk(.workspace_settings, concurrent);
    try f.tick();
    try f.effective(.tab_size, .{ .integer = 11 }, .workspace);

    const invalid = "{\"editor.tabSize\": 11,\"unknown.example\": true}";
    try f.write(.workspace_settings, invalid);
    try f.tick();
    try std.testing.expectError(error.InvalidExistingConfiguration, f.configuration.saveSetting(.workspace, .tab_size, .{ .integer = 12 }));
    try f.disk(.workspace_settings, invalid);
}

test "interrupted configuration writes leave the last valid settings and bindings readable" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const original_settings = "{\"editor.tabSize\":2}";
    const original_bindings = "[{\"key\":\"cmd+k\",\"command\":\"zigide.configuration.inspectSettings\"}]";
    const settings_stamp = try f.configuration.save(.user_settings, original_settings, null);
    const bindings_stamp = try f.configuration.save(.user_keybindings, original_bindings, null);
    var interrupt: Interrupt = .{ .stage = .write };
    f.files.checkpoint = .{ .context = &interrupt, .call = Interrupt.call };
    const proposed = "{\"editor.tabSize\":8}" ++ " " ** 4096;
    try std.testing.expectError(error.Interrupted, f.configuration.save(.user_settings, proposed, settings_stamp));
    try eq(@as(usize, 2), interrupt.hits);
    interrupt = .{ .stage = .rename };
    if (@import("builtin").os.tag == .macos) {
        try std.testing.expectError(error.Interrupted, f.configuration.save(.user_keybindings, "[]", bindings_stamp));
        try eq(@as(usize, 1), interrupt.hits);
    } else {
        // Overwrites stop before rename where metadata cannot be preserved.
        try std.testing.expectError(error.MetadataCopyUnsupported, f.configuration.save(.user_keybindings, "[]", bindings_stamp));
    }
    f.files.checkpoint = null;

    try f.disk(.user_settings, original_settings);
    try f.disk(.user_keybindings, original_bindings);
    try f.effective(.tab_size, .{ .integer = 2 }, .user);
    try eq(config.keybindings.Source.user, f.configuration.candidates().at(0).?.source);
    if (@import("builtin").os.tag == .macos) {
        _ = try f.configuration.save(.user_settings, proposed, settings_stamp);
        _ = try f.configuration.save(.user_keybindings, "[]", bindings_stamp);
        try f.disk(.user_settings, proposed);
        try f.disk(.user_keybindings, "[]");
        try f.effective(.tab_size, .{ .integer = 8 }, .user);
        try eq(config.keybindings.Source.default, f.configuration.candidates().at(0).?.source);
    }
}

const Commands = struct {
    action: ?config_commands.Action = null,
    scope: ?config.settings.Source = null,
    diagnostics: usize = 0,

    fn receive(raw: *anyopaque, action: config_commands.Action, configuration: *const config.Configuration) !void {
        const self: *Commands = @ptrCast(@alignCast(raw));
        self.action = action;
        self.scope = configuration.settings.get(.tab_size).source;
        if (action.resource()) |resource| self.diagnostics = configuration.file(resource).diagnostics.len;
    }
};

test "inspection and editing commands expose scope and diagnostics without overwriting invalid content" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var registry = commands.Registry.init(a);
    defer registry.deinit();
    var observed: Commands = .{};
    var owner: config_commands.Owner = .{
        .configuration = &f.configuration,
        .sink = .{ .context = &observed, .receive = Commands.receive },
    };
    try owner.register(&registry);
    defer owner.dispose() catch unreachable;
    var source: foundation.cancellation.Source = .{};
    const original = "{\"editor.tabSize\":2,\"typo\":true}";
    try f.write(.user_settings, original);
    try f.tick();

    try registry.dispatch(config_commands.Action.inspect_settings.id(), .none, source.token());
    try eq(@as(?config_commands.Action, .inspect_settings), observed.action);
    try eq(@as(?config.settings.Source, .user), observed.scope);

    try registry.dispatch(config_commands.Action.edit_user.id(), .none, source.token());
    try eq(@as(?config_commands.Action, .edit_user), observed.action);
    try eq(@as(usize, 1), observed.diagnostics);

    const stamp = f.configuration.file(.user_settings).stamp.?;
    const valid = "{\"editor.tabSize\":8}";
    try std.testing.expectError(error.InvalidConfiguration, f.configuration.save(.user_settings, "{\"typo\":true}", stamp));
    try std.testing.expectError(error.InvalidExistingConfiguration, f.configuration.save(.user_settings, valid, stamp));
    try std.testing.expectError(error.DestinationExists, f.configuration.save(.user_settings, valid, null));
    try f.disk(.user_settings, original);

    try f.write(.user_settings, "{}");
    try std.testing.expectError(error.ExternalChange, f.configuration.save(.user_settings, valid, stamp));
    try f.disk(.user_settings, "{}");

    try f.configuration.setWorkspacePath(null);
    try std.testing.expectError(error.DisabledCommand, registry.dispatch(config_commands.Action.edit_workspace.id(), .none, source.token()));
}

const Counter = struct {
    calls: usize = 0,
    allowed: bool = true,

    fn enabled(raw: *anyopaque) bool {
        const self: *Counter = @ptrCast(@alignCast(raw));
        return self.allowed;
    }

    fn run(raw: *anyopaque, _: commands.Arguments, _: foundation.cancellation.Token) !void {
        const self: *Counter = @ptrCast(@alignCast(raw));
        self.calls += 1;
    }
};

test "keybinding precedence skips invalid or ineligible matches and resolves a timed two-stroke chord" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var registry = commands.Registry.init(a);
    defer registry.deinit();
    var source: foundation.cancellation.Source = .{};
    var short: Counter = .{};
    var long: Counter = .{};
    var disabled: Counter = .{ .allowed = false };
    _ = try registry.register("zigide.configuration.editUser", .{ .context = &short, .call = Counter.run });
    _ = try registry.register("test.long", .{ .context = &long, .call = Counter.run });
    _ = try registry.register("test.disabled", .{ .context = &disabled, .enabled = Counter.enabled, .call = Counter.run });
    _ = try registry.register("test.needsText", .{ .context = &disabled, .argument_kind = .text, .call = Counter.run });

    try f.write(.user_keybindings,
        \\[
        \\  {"key":"cmd+comma","command":"test.long"},
        \\  {"key":"cmd+comma","command":"test.disabled"},
        \\  {"key":"cmd+comma","command":"test.needsText"},
        \\  {"key":"cmd+comma","command":"test.missing"},
        \\  {"key":"cmd+comma cmd+x","command":"test.long"},
        \\  {"key":"cmd+k cmd+x","command":"test.long"},
        \\  {"key":"cmd+j cmd+x","command":"test.missing"},
        \\  {"key":"cmd+k","command":"bad-id"}
        \\]
    );
    try f.tick();
    const candidates = f.configuration.candidates();
    try eq(@as(usize, 7), candidates.at(0).?.binding.entry);
    try eq(.prefix, candidates.at(2).?.conflict(candidates.at(3).?).?);
    try eq(.same_chord, candidates.at(3).?.conflict(candidates.at(4).?).?);
    try eq(@as(usize, 1), f.configuration.file(.user_keybindings).diagnostics.len);
    const comma = (try config.keybindings.Chord.parse("cmd+comma")).first;
    const k = (try config.keybindings.Chord.parse("cmd+k")).first;
    const j = (try config.keybindings.Chord.parse("cmd+j")).first;
    const x = (try config.keybindings.Chord.parse("cmd+x")).first;

    try eq(.dispatched, try f.configuration.press(&registry, comma, f.clock.monotonic_time, source.token()));
    try eq(@as(usize, 1), long.calls);
    try eq(@as(usize, 0), short.calls);
    try eq(@as(usize, 0), disabled.calls);
    try eq(.unmatched, try f.configuration.press(&registry, j, f.clock.monotonic_time, source.token()));
    try eq(.waiting, try f.configuration.press(&registry, k, f.clock.monotonic_time, source.token()));
    try f.tick();
    try eq(.dispatched, try f.configuration.press(&registry, x, f.clock.monotonic_time, source.token()));
    try eq(@as(usize, 2), long.calls);
    try eq(.waiting, try f.configuration.press(&registry, k, f.clock.monotonic_time, source.token()));
    try f.clock.advance(std.time.ns_per_s);
    try eq(.unmatched, try f.configuration.press(&registry, x, f.clock.monotonic_time, source.token()));

    try f.write(.user_keybindings, "[");
    try f.tick();
    try eq(.malformed_json, f.configuration.file(.user_keybindings).diagnostics[0].code);
    try eq(.dispatched, try f.configuration.press(&registry, comma, f.clock.monotonic_time, source.token()));
    try eq(@as(usize, 3), long.calls);
    try f.temp.dir.deleteFile(io, @tagName(config.Resource.user_keybindings));
    try f.tick();
    try eq(.dispatched, try f.configuration.press(&registry, comma, f.clock.monotonic_time, source.token()));
    try eq(@as(usize, 1), short.calls);
}
