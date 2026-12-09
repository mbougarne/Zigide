//! User-scoped tool selections and bounded version probes shared by the native
//! task and language workflows.
const std = @import("std");
const adapters = @import("adapters");
const application = @import("application");

pub const Kind = enum { zig, zls };
pub const Phase = enum { checking, missing, incompatible, unusable, ready };
pub const Tool = struct {
    selected: ?[]const u8,
    executable: ?[]const u8,
    version: ?[]const u8,
    phase: Phase,
};

const Picks = struct { zig: ?[]const u8 = null, zls: ?[]const u8 = null };
const Slot = struct {
    phase: Phase = .checking,
    candidate: ?[]u8 = null,
    version: ?[]const u8 = null,
    probe: adapters.LocalBuild.Build,
};

pub const Setup = struct {
    a: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    paths: Picks = .{},
    slots: std.EnumArray(Kind, Slot),
    generation: ?u64 = null,
    profile: ?[]const u8 = null,
    files: adapters.LocalFiles,
    profile_problem: bool = false,

    pub fn init(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) Setup {
        return .{
            .a = a,
            .io = io,
            .env = env,
            .slots = .initFill(.{ .probe = .{ .io = io } }),
            .files = .{ .io = io, .max_bytes = 16 * 1024 },
        };
    }

    pub fn deinit(self: *Setup) void {
        for (&self.slots.values) |*slot| {
            slot.probe.deinit();
            if (slot.candidate) |path| self.a.free(path);
        }
        self.freePaths(self.paths);
    }

    pub fn attach(self: *Setup, path: []const u8) void {
        self.profile = path;
        const loaded = self.read() catch {
            self.profile_problem = true;
            return;
        };
        self.paths = loaded.picks;
    }

    const Stored = struct { picks: Picks = .{}, stamp: ?application.FileStamp = null };

    fn read(self: *Setup) !Stored {
        const profile = self.profile orelse return .{};
        const files = self.files.port();
        var data = files.read(files.context, self.a, profile) catch |err| switch (err) {
            error.FileNotFound => return .{},
            else => return err,
        };
        defer data.deinit();
        const parsed = try std.json.parseFromSlice(Picks, self.a, data.bytes, .{});
        defer parsed.deinit();
        var copy: Picks = .{};
        errdefer self.freePaths(copy);
        inline for (std.enums.values(Kind)) |kind| {
            if (@field(parsed.value, @tagName(kind))) |path| {
                if (!validPath(path)) return error.InvalidToolPath;
                @field(copy, @tagName(kind)) = try self.a.dupe(u8, path);
            }
        }
        return .{ .picks = copy, .stamp = data.stamp };
    }

    pub fn save(self: *Setup, kind: Kind, path: ?[]const u8) !void {
        const profile = self.profile orelse return error.ProfileUnavailable;
        if (path) |value| if (!validPath(value)) return error.InvalidToolPath;
        // Read the latest file and compare its stamp at save time so a second
        // Zigide instance cannot silently overwrite the other tool selection.
        var current = try self.read();
        errdefer self.freePaths(current.picks);
        const field = switch (kind) {
            .zig => &current.picks.zig,
            .zls => &current.picks.zls,
        };
        const replacement = if (path) |value| try self.a.dupe(u8, value) else null;
        if (field.*) |old| self.a.free(old);
        field.* = replacement;
        const serialized = try std.json.Stringify.valueAlloc(self.a, current.picks, .{ .whitespace = .indent_2, .emit_null_optional_fields = false });
        defer self.a.free(serialized);
        const files = self.files.port();
        _ = try files.save(files.context, profile, serialized, current.stamp);
        self.freePaths(self.paths);
        self.paths = current.picks;
        self.generation = null;
        self.profile_problem = false;
    }

    fn freePaths(self: *Setup, paths: Picks) void {
        if (paths.zig) |path| self.a.free(path);
        if (paths.zls) |path| self.a.free(path);
    }

    fn validPath(path: []const u8) bool {
        return path.len <= std.Io.Dir.max_path_bytes and std.fs.path.isAbsolute(path) and std.mem.indexOfScalar(u8, path, 0) == null;
    }

    pub fn recheck(self: *Setup) !void {
        self.generation = null;
        const loaded = try self.read();
        self.freePaths(self.paths);
        self.paths = loaded.picks;
        self.profile_problem = false;
    }

    pub fn tick(self: *Setup, generation: u64, root: ?[]const u8) void {
        if (self.generation != generation) {
            self.generation = generation;
            for (std.enums.values(Kind)) |kind| self.startProbe(kind, root);
        }
        for (&self.slots.values) |*slot| {
            if (slot.phase != .checking) continue;
            slot.probe.tick();
            if (slot.probe.child != null) continue;
            const completion = slot.probe.completion orelse {
                slot.phase = .unusable;
                continue;
            };
            if (completion != .exited or completion.exited != 0 or slot.probe.outputIncomplete()) {
                slot.phase = .unusable;
                continue;
            }
            const version = std.mem.trim(u8, slot.probe.stdout.slice(), " \t\r\n");
            if (version.len > 128) {
                slot.phase = .unusable;
                continue;
            }
            _ = std.SemanticVersion.parse(version) catch {
                slot.phase = .unusable;
                continue;
            };
            slot.version = version;
            slot.phase = if (std.mem.eql(u8, version, adapters.ZlsExecutable.supported_version)) .ready else .incompatible;
        }
    }

    fn startProbe(self: *Setup, kind: Kind, root: ?[]const u8) void {
        const slot = self.slots.getPtr(kind);
        slot.probe.deinit();
        if (slot.candidate) |old| self.a.free(old);
        slot.* = .{ .probe = .{ .io = self.io } };
        slot.candidate = self.resolve(kind, root) catch |err| {
            slot.phase = switch (err) {
                error.ZigNotFound, error.ZlsNotFound => .missing,
                else => .unusable,
            };
            return;
        };
        if (root) |workspace| {
            if (std.mem.eql(u8, workspace, slot.candidate.?) or application.work_loop.relativePath(workspace, slot.candidate.?) != null) {
                slot.phase = .unusable;
                return;
            }
        }
        const started = switch (kind) {
            .zig => slot.probe.startVersionSubcommandProbe(slot.candidate.?),
            .zls => slot.probe.startVersionProbe(slot.candidate.?),
        };
        started catch {
            slot.phase = .unusable;
        };
    }

    fn resolve(self: *const Setup, kind: Kind, root: ?[]const u8) ![]u8 {
        const selected = self.selection(kind);
        if (kind == .zig and selected == null) return adapters.LocalBuild.findZig(self.a, self.io, self.env);
        const path = try std.fmt.allocPrint(self.a, "{s}:/opt/homebrew/bin:/usr/local/bin", .{self.env.get("PATH") orelse ""});
        defer self.a.free(path);
        const resolved = try adapters.ZlsExecutable.resolve(self.a, self.io, selected, path, root);
        defer self.a.free(resolved);
        return self.a.dupe(u8, resolved);
    }

    fn selection(self: *const Setup, kind: Kind) ?[]const u8 {
        return switch (kind) {
            .zig => self.paths.zig orelse self.env.get("ZIGIDE_ZIG"),
            .zls => self.paths.zls orelse self.env.get("ZIGIDE_ZLS"),
        };
    }

    pub fn view(self: *const Setup, kind: Kind) Tool {
        const slot = self.slots.getPtrConst(kind);
        return .{
            .selected = switch (kind) {
                .zig => self.paths.zig,
                .zls => self.paths.zls,
            },
            .executable = slot.candidate orelse self.selection(kind),
            .version = slot.version,
            .phase = slot.phase,
        };
    }

    pub fn executable(self: *const Setup, kind: Kind) ![]const u8 {
        if (self.generation == null) return error.ToolchainChecking;
        const slot = self.slots.getPtrConst(kind);
        return switch (slot.phase) {
            .ready => slot.candidate.?,
            .checking => error.ToolchainChecking,
            .missing => error.ToolchainMissing,
            .incompatible => error.ToolchainIncompatible,
            .unusable => error.ToolchainUnusable,
        };
    }
};

test "selections survive restart and both version probes reject an incompatible tool" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try tmp.dir.realPathFileAlloc(io, ".", a);
    const profile = try std.fs.path.join(a, &.{ root, "toolchain.json" });
    const compiler = try std.fs.path.join(a, &.{ root, "zig" });
    const server = try std.fs.path.join(a, &.{ root, "zls" });

    const names = [_][]const u8{ "zig", "zls" };
    const scripts = [_][]const u8{
        "#!/bin/sh\n[ \"$1\" = version ] || exit 2\nprintf '0.15.2\\n'\n",
        "#!/bin/sh\n[ \"$1\" = --version ] || exit 2\nprintf '0.16.1\\n'\n",
    };
    var env = std.process.Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    {
        var setup = Setup.init(std.testing.allocator, io, &env);
        defer setup.deinit();
        setup.attach(profile);
        try setup.save(.zig, compiler);
        try setup.save(.zls, server);
    }
    var restored = Setup.init(std.testing.allocator, io, &env);
    defer restored.deinit();
    restored.attach(profile);
    restored.tick(1, null);
    try std.testing.expectError(error.ToolchainMissing, restored.executable(.zig));
    try std.testing.expectError(error.ToolchainMissing, restored.executable(.zls));
    try std.testing.expectEqualStrings(compiler, restored.view(.zig).selected.?);
    try std.testing.expectEqualStrings(server, restored.view(.zls).selected.?);
    for (names, scripts) |name, script| {
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = script, .flags = .{ .permissions = .fromMode(0o700) } });
    }
    try restored.recheck();
    const deadline = std.Io.Clock.awake.now(io).nanoseconds + 4 * std.time.ns_per_s;
    while (std.Io.Clock.awake.now(io).nanoseconds < deadline) {
        restored.tick(1, null);
        if (restored.view(.zig).phase != .checking and restored.view(.zls).phase != .checking) break;
        try std.Io.sleep(io, .fromMilliseconds(10), .awake);
    }
    try std.testing.expectError(error.ToolchainIncompatible, restored.executable(.zig));
    try std.testing.expectError(error.ToolchainIncompatible, restored.executable(.zls));
    try std.testing.expectEqualStrings("0.15.2", restored.view(.zig).version.?);
    try std.testing.expectEqualStrings("0.16.1", restored.view(.zls).version.?);
    try restored.save(.zig, null);
    try std.testing.expect(restored.view(.zig).selected == null);
    try std.testing.expectEqualStrings(server, restored.view(.zls).selected.?);
}
