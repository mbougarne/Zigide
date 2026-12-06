const std = @import("std");
const builtin = @import("builtin");
const discovery = @import("application").extension_discovery;
const adapters = @import("adapters");
const options = @import("build_options");
const io = std.testing.io;
const a = std.testing.allocator;
const user_dir = "Library/Application Support/Zigide/Extensions";
const manifest_name = "zigide-extension.json";
const probe_marker = "zigide-extension-probe-launched";
const published = @embedFile("extension_fixtures");

pub const Fixtures = struct {
    temp: std.testing.TmpDir,
    arena: std.heap.ArenaAllocator,
    home: []const u8,
    dev: []const u8,
    user: []const u8,

    pub fn init() !Fixtures {
        var temp = std.testing.tmpDir(.{});
        errdefer temp.cleanup();
        var arena = std.heap.ArenaAllocator.init(a);
        errdefer arena.deinit();
        const owned = arena.allocator();
        try temp.dir.createDirPath(io, user_dir);
        try temp.dir.createDir(io, "dev", .default_dir);
        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const home = try owned.dupe(u8, buffer[0..try temp.dir.realPath(io, &buffer)]);
        const dev = try std.fs.path.join(owned, &.{ home, "dev" });
        const user = try std.fs.path.join(owned, &.{ home, user_dir });
        return .{
            .temp = temp,
            .arena = arena,
            .home = home,
            .dev = dev,
            .user = user,
        };
    }

    pub fn deinit(self: *Fixtures) void {
        self.arena.deinit();
        self.temp.cleanup();
    }

    fn path(self: *Fixtures, segments: []const []const u8) ![]const u8 {
        return std.fs.path.join(self.arena.allocator(), segments);
    }

    pub fn manifest(self: *Fixtures, package: []const u8, json: []const u8) !void {
        const dir = self.temp.dir;
        try dir.createDirPath(io, package);
        try dir.writeFile(io, .{ .sub_path = try self.path(&.{ package, manifest_name }), .data = json });
    }

    pub fn executable(self: *Fixtures, package: []const u8, bytes: []const u8, mode: u16) !void {
        try self.executableAt(package, "arabic", bytes, mode);
    }

    pub fn executableAt(self: *Fixtures, package: []const u8, name: []const u8, bytes: []const u8, mode: u16) !void {
        const dir = self.temp.dir;
        try dir.createDirPath(io, try self.path(&.{ package, "bin" }));
        const file = try dir.createFile(io, try self.path(&.{ package, "bin", name }), .{ .permissions = .fromMode(mode) });
        defer file.close(io);
        try file.writePositionalAll(io, bytes, 0);
    }

    pub fn catalog(self: *const Fixtures) !discovery.Catalog {
        var files: adapters.LocalExtensionPackages = .{ .io = io };
        return discovery.discover(a, files.port(), .{ .user = self.user, .development = self.dev });
    }
};

fn expectStatus(catalog: discovery.Catalog, name: []const u8, status: discovery.Status) !void {
    for (catalog.entries) |entry| {
        if (!std.mem.eql(u8, entry.name, name)) continue;
        if (entry.status != status) std.debug.print("unexpected status for {s}\n", .{name});
        return std.testing.expectEqual(status, entry.status);
    }
    std.debug.print("missing package {s}\n", .{name});
    return error.MissingPackage;
}

fn probeBytes(allocator: std.mem.Allocator) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, options.extension_probe, allocator, .limited(8 * 1024 * 1024));
}

fn universalProbe(allocator: std.mem.Allocator, binary: []const u8) ![]u8 {
    const offset = 16 * 1024;
    const bytes = try allocator.alloc(u8, offset + binary.len);
    @memset(bytes[0..offset], 0);
    std.mem.writeInt(u32, bytes[0..4], std.macho.FAT_MAGIC, .big);
    std.mem.writeInt(u32, bytes[4..8], 1, .big);
    std.mem.writeInt(u32, bytes[8..12], @intCast(std.macho.CPU_TYPE_ARM64), .big);
    std.mem.writeInt(u32, bytes[16..20], offset, .big);
    std.mem.writeInt(u32, bytes[20..24], @intCast(binary.len), .big);
    std.mem.writeInt(u32, bytes[24..28], 14, .big);
    @memcpy(bytes[offset..], binary);
    return bytes;
}

test "ZIT-156–159 published manifest fixtures index Arabic metadata without launch" {
    if (builtin.os.tag != .macos or builtin.cpu.arch != .aarch64) return error.SkipZigTest;
    const parsed = try std.json.parseFromSlice(std.json.Value, a, published, .{});
    defer parsed.deinit();
    const cases = parsed.value.object;
    const binary = try probeBytes(a);
    defer a.free(binary);

    for (cases.get("validManifests").?.array.items, 0..) |item, index| {
        var f = try Fixtures.init();
        defer f.deinit();
        const json = try std.json.Stringify.valueAlloc(f.arena.allocator(), item, .{});
        try f.manifest("dev/العربية", json);
        if (item.object.contains("entrypoints")) {
            const executable = if (index == 2) try universalProbe(f.arena.allocator(), binary) else binary;
            try f.executable("dev/العربية", executable, 0o700);
        }
        var catalog = try f.catalog();
        defer catalog.deinit();
        try expectStatus(catalog, "العربية", .inactive);
        const entry = catalog.entries[0];
        try std.testing.expectEqualStrings("العربية", entry.identity.?.name);
        try std.testing.expectEqualStrings("نص عربي", entry.manifest.?.languages[0].name);
        try std.testing.expect(entry.manifest_stamp != null);
        if (index > 0) {
            try std.testing.expectEqualStrings("bin/arabic", entry.entrypoint.?.path);
            const command = (try catalog.command("example.arabic.inspect")).?;
            try std.testing.expectEqualStrings("Inspect Arabic", command.contribution.title);
            try std.testing.expect(command.owner == &catalog.entries[0]);
            try std.testing.expectEqualStrings("example.arabic.inspect", entry.manifest.?.activation[0].command);
            try std.testing.expectEqualStrings("arabic-text", entry.manifest.?.activation[1].language);
            try std.testing.expectEqual(@as(usize, 1), entry.manifest.?.keybindings.len);
            try std.testing.expectEqual(@as(usize, 1), entry.manifest.?.task_providers.len);
        }
        try std.testing.expectError(error.FileNotFound, f.temp.dir.access(io, probe_marker, .{}));
        try std.testing.expectError(error.FileNotFound, f.temp.dir.access(io, "dev/العربية/" ++ probe_marker, .{}));
    }

    var f = try Fixtures.init();
    defer f.deinit();
    for (cases.get("invalidManifests").?.array.items, 0..) |item, index| {
        const package = try std.fmt.allocPrint(f.arena.allocator(), "dev/invalid-{d:0>3}", .{index});
        const json = try std.json.Stringify.valueAlloc(f.arena.allocator(), item, .{});
        try f.manifest(package, json);
    }
    var catalog = try f.catalog();
    defer catalog.deinit();
    try std.testing.expectEqual(cases.get("invalidManifests").?.array.items.len, catalog.entries.len);
    for (catalog.entries) |entry| {
        try std.testing.expect(entry.status == .invalid_manifest or entry.status == .invalid_entrypoint_path);
        try std.testing.expect(entry.manifest == null);
    }
}

const arabic =
    \\{"manifestVersion":1,"id":"example.arabic","version":"1.0.0","displayName":"إضافة عربية",
    \\"protocol":{"major":1,"minor":0},"contributes":{"languages":[{"id":"ar-zig","name":"نص عربي","filenames":["نص.zig"]}]}}
;
const executable_head =
    \\{"manifestVersion":1,"id":"example.arabic","version":"1.0.0","displayName":"إضافة عربية",
    \\"protocol":{"major":1,"minor":0},"contributes":{"languages":[{"id":"ar-zig","name":"نص عربي","filenames":["نص.zig"]}],
    \\"commands":[{"id":"example.arabic.inspect","title":"افحص"}]},
    \\"activationEvents":["onCommand:example.arabic.inspect","onLanguage:ar-zig"],
;
const executable_manifest = executable_head ++
    \\"permissions":["commands:execute"],"entrypoints":{"macos-arm64":"bin/arabic"}}
;
const unsupported_permission = executable_head ++
    \\"permissions":["commands:execute","future:required"],"requiredPermissions":["future:required"],
    \\"entrypoints":{"macos-arm64":"bin/arabic"}}
;

test "ZIT-155–160 bounded filesystem scan isolates invalid siblings and prints Arabic package data" {
    if (builtin.os.tag != .macos or builtin.cpu.arch != .aarch64) return error.SkipZigTest;
    var f = try Fixtures.init();
    defer f.deinit();
    const dir = f.temp.dir;
    try f.manifest("dev/العربية", executable_manifest);
    const binary = try probeBytes(f.arena.allocator());
    try f.executable("dev/العربية", binary, 0o700);
    try f.manifest("dev/malformed", "{");
    try f.manifest("dev/bom", "\xef\xbb\xbf" ++ arabic);
    try f.manifest("dev/invalid-utf8", "\xff");
    try f.manifest("dev/duplicate-field", "{\"id\":1,\"id\":2}");
    try f.manifest("dev/deep", "[" ** 25 ++ "0" ++ "]" ** 25);
    try f.manifest("dev/large", " " ** (64 * 1024 + 1));
    try f.manifest("dev/future-generation", try std.mem.replaceOwned(u8, f.arena.allocator(), arabic, "\"manifestVersion\":1", "\"manifestVersion\":2"));
    try f.manifest("dev/future-protocol", try std.mem.replaceOwned(u8, f.arena.allocator(), arabic, "\"major\":1", "\"major\":2"));
    try f.manifest("dev/future-permission", unsupported_permission);
    try f.manifest("dev/other-platform", try std.mem.replaceOwned(u8, f.arena.allocator(), executable_manifest, "macos-arm64", "linux-x86_64"));
    try f.manifest("dev/traversal", try std.mem.replaceOwned(u8, f.arena.allocator(), executable_manifest, "bin/arabic", "../outside/secret"));
    try f.manifest("dev/absolute", try std.mem.replaceOwned(u8, f.arena.allocator(), executable_manifest, "bin/arabic", "/outside/secret"));
    try f.manifest("dev/missing-executable", executable_manifest);
    try f.manifest("dev/no-permission", executable_manifest);
    try f.executable("dev/no-permission", binary, 0o600);
    try f.manifest("dev/script", executable_manifest);
    try f.executable("dev/script", "#!/bin/sh\nexit 0\n", 0o700);
    try f.manifest("dev/wrong-cpu", executable_manifest);
    const wrong_cpu = try f.arena.allocator().dupe(u8, binary);
    std.mem.writeInt(u32, wrong_cpu[4..8], @intCast(std.macho.CPU_TYPE_X86_64), .little);
    try f.executable("dev/wrong-cpu", wrong_cpu, 0o700);
    try f.manifest("dev/truncated-universal", executable_manifest);
    const universal = try universalProbe(f.arena.allocator(), binary);
    try f.executable("dev/truncated-universal", universal[0 .. universal.len - 1], 0o700);
    try f.manifest("dev/directory-leaf", executable_manifest);
    try dir.createDirPath(io, "dev/directory-leaf/bin/arabic");
    try f.manifest("dev/link-folder", executable_manifest);
    try dir.symLink(io, "../العربية/bin", "dev/link-folder/bin", .{ .is_directory = true });
    try f.manifest("dev/link-leaf", executable_manifest);
    try dir.createDirPath(io, "dev/link-leaf/bin");
    try dir.symLink(io, "../../العربية/bin/arabic", "dev/link-leaf/bin/arabic", .{});
    try dir.createDir(io, "dev/link-manifest", .default_dir);
    try dir.symLink(io, "../العربية/" ++ manifest_name, "dev/link-manifest/" ++ manifest_name, .{});
    try dir.symLink(io, "العربية", "dev/link-package", .{ .is_directory = true });
    try dir.createDir(io, "dev/missing-manifest", .default_dir);

    var catalog = try f.catalog();
    defer catalog.deinit();
    const expected: []const struct { []const u8, discovery.Status } = &.{
        .{ "العربية", .inactive },
        .{ "malformed", .malformed_manifest },
        .{ "bom", .malformed_manifest },
        .{ "invalid-utf8", .malformed_manifest },
        .{ "duplicate-field", .malformed_manifest },
        .{ "deep", .manifest_too_deep },
        .{ "large", .manifest_too_large },
        .{ "future-generation", .unsupported_manifest },
        .{ "future-protocol", .incompatible_protocol },
        .{ "future-permission", .unknown_required_permission },
        .{ "other-platform", .platform_unavailable },
        .{ "traversal", .invalid_entrypoint_path },
        .{ "absolute", .invalid_entrypoint_path },
        .{ "missing-executable", .entrypoint_missing },
        .{ "no-permission", .entrypoint_not_executable },
        .{ "script", .entrypoint_wrong_format },
        .{ "wrong-cpu", .entrypoint_wrong_format },
        .{ "truncated-universal", .entrypoint_wrong_format },
        .{ "directory-leaf", .invalid_entrypoint_path },
        .{ "link-folder", .invalid_entrypoint_path },
        .{ "link-leaf", .invalid_entrypoint_path },
        .{ "link-manifest", .manifest_unreadable },
        .{ "link-package", .invalid_package_directory },
        .{ "missing-manifest", .manifest_missing },
    };
    for (expected) |item| try expectStatus(catalog, item[0], item[1]);
    const command = (try catalog.command("example.arabic.inspect")).?;
    try std.testing.expectEqualStrings("نص.zig", command.owner.manifest.?.languages[0].filenames[0]);

    const emitted = try std.Io.Dir.cwd().realPathFileAlloc(io, options.zigide_executable, f.arena.allocator());
    var env: std.process.Environ.Map = .init(a);
    defer env.deinit();
    try env.put("HOME", f.home);
    const result = try std.process.run(a, io, .{
        .argv = &.{ emitted, "zigide.extensions.list", f.dev },
        .cwd = .{ .dir = dir },
        .environ_map = &env,
        .stdout_limit = .limited(16 * 1024),
        .stderr_limit = .limited(1024),
    });
    defer a.free(result.stdout);
    defer a.free(result.stderr);
    try std.testing.expectEqual(std.process.Child.Term{ .exited = 0 }, result.term);
    try std.testing.expectEqualStrings("", result.stderr);
    for ([_][]const u8{ "user extensions: scanned", "\"العربية\"", "valid, inactive", "نص عربي", "افحص", "example.arabic.inspect", "unsafe entrypoint path", "unsupported manifest generation" }) |line| {
        errdefer std.debug.print("missing CLI text: {s}\n{s}", .{ line, result.stdout });
        try std.testing.expect(std.mem.indexOf(u8, result.stdout, line) != null);
    }
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, f.home) == null);
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "/outside/secret") == null);
    try std.testing.expectError(error.FileNotFound, dir.access(io, probe_marker, .{}));
    try std.testing.expectError(error.FileNotFound, dir.access(io, "dev/العربية/" ++ probe_marker, .{}));
}

test "ZIT-155 and ZIT-158–160 precedence and snapshots survive directory changes" {
    var f = try Fixtures.init();
    defer f.deinit();
    const wide_version = try std.mem.replaceOwned(u8, f.arena.allocator(), arabic, "1.0.0", "18446744073709551616.0.0-18446744073709551616+001");
    try f.manifest(user_dir ++ "/user", wide_version);
    try f.manifest("dev/z-invalid", "{");
    try f.manifest("dev/b-dev", arabic);
    var first = try f.catalog();
    defer first.deinit();
    try expectStatus(first, "b-dev", .inactive);
    try expectStatus(first, "user", .shadowed);

    try f.manifest("dev/a-dev", arabic);
    var conflict = try f.catalog();
    defer conflict.deinit();
    try std.testing.expectEqualStrings("a-dev", conflict.entries[0].name);
    try std.testing.expectEqualStrings("b-dev", conflict.entries[1].name);
    try expectStatus(conflict, "a-dev", .duplicate_id);
    try expectStatus(conflict, "b-dev", .duplicate_id);
    try expectStatus(conflict, "user", .duplicate_id);

    try f.temp.dir.rename("dev", f.temp.dir, "gone", io);
    var missing = try f.catalog();
    defer missing.deinit();
    try std.testing.expectEqual(.missing, missing.roots.get(.development));
    try expectStatus(missing, "user", .inactive);
    try expectStatus(first, "b-dev", .inactive);

    try f.temp.dir.writeFile(io, .{ .sub_path = "dev", .data = "" });
    var unavailable = try f.catalog();
    defer unavailable.deinit();
    try std.testing.expectEqual(.unavailable, unavailable.roots.get(.development));
    try expectStatus(unavailable, "user", .inactive);
    try f.temp.dir.deleteFile(io, "dev");
    try f.temp.dir.createDir(io, "dev", .default_dir);

    for (0..discovery.max_directory_entries + 1) |index| {
        const path = try std.fmt.allocPrint(f.arena.allocator(), "dev/{d}", .{index});
        try f.temp.dir.writeFile(io, .{ .sub_path = path, .data = "" });
    }
    var bounded = try f.catalog();
    defer bounded.deinit();
    try std.testing.expectEqual(.too_many_entries, bounded.roots.get(.development));
    try expectStatus(bounded, "user", .inactive);
}

test "ZIT-160 package replacement is detected against the pinned directory" {
    var f = try Fixtures.init();
    defer f.deinit();
    try f.manifest("dev/current", arabic);
    var files: adapters.LocalExtensionPackages = .{ .io = io };
    const source = files.port();
    const root = try source.open(source.context, a, f.dev);
    defer root.close(root.context);
    const opened = try root.openPackage(root.context, "current");
    defer opened.close(opened.context);
    var manifest = try opened.readManifest(opened.context, a, 64 * 1024);
    defer manifest.deinit();
    try f.temp.dir.rename("dev/current", f.temp.dir, "dev/previous", io);
    try f.temp.dir.symLink(io, "previous", "dev/current", .{ .is_directory = true });
    try std.testing.expectError(error.ExternalChange, opened.verify(opened.context, manifest.stamp, null));
}
