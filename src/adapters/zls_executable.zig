//! Resolve and identify an installed server before giving it a workspace.
const std = @import("std");
const builtin = @import("builtin");
const Build = @import("local_build.zig").Build;
const is_windows = builtin.os.tag == .windows;
const executable_name = if (is_windows) "zls.exe" else "zls";

pub const supported_version = "0.16.0";
pub const Identity = struct {
    executable: [:0]u8,
    version: []const u8,

    pub fn deinit(self: Identity, a: std.mem.Allocator) void {
        a.free(self.executable);
    }
};

pub fn inspect(a: std.mem.Allocator, io: std.Io, configured: ?[]const u8, path: []const u8, workspace: ?[]const u8) !Identity {
    const executable = try resolve(a, io, configured, path, workspace);
    errdefer a.free(executable);
    var probe: Build = .{ .io = io };
    defer probe.deinit();
    probe.startVersionProbe(executable) catch |err| return lookupError(err);
    while (probe.child != null) {
        probe.tick();
        if (probe.child != null) try std.Io.sleep(io, .fromMilliseconds(5), .awake);
    }
    return .{ .executable = executable, .version = try verifiedVersion(&probe) };
}

pub fn verifiedVersion(probe: *const Build) ![]const u8 {
    switch (probe.completion.?) {
        .exited => |code| if (code != 0) return error.ZlsVersionProbeFailed,
        .timed_out => return error.ZlsVersionTimeout,
        else => return error.ZlsVersionProbeFailed,
    }
    if (probe.outputIncomplete()) return error.InvalidZlsVersion;
    return identifyVersion(probe.stdout.slice());
}

pub fn resolve(a: std.mem.Allocator, io: std.Io, configured: ?[]const u8, path: []const u8, workspace: ?[]const u8) ![:0]u8 {
    return resolveLanguageServer(a, io, configured, path, workspace, executable_name);
}

pub fn resolveLanguageServer(a: std.mem.Allocator, io: std.Io, configured: ?[]const u8, path: []const u8, workspace: ?[]const u8, name: []const u8) ![:0]u8 {
    return resolveNamed(a, io, configured, path, workspace, name, false);
}

pub fn resolveRustAnalyzer(a: std.mem.Allocator, io: std.Io, configured: ?[]const u8, path: []const u8, workspace: []const u8) ![:0]u8 {
    return resolveNamed(a, io, configured, path, workspace, if (is_windows) "rust-analyzer.exe" else "rust-analyzer", true);
}

fn resolveNamed(a: std.mem.Allocator, io: std.Io, configured: ?[]const u8, path: []const u8, workspace: ?[]const u8, name: []const u8, allow_rustup_proxy: bool) ![:0]u8 {
    if (configured) |executable| {
        if (!std.fs.path.isAbsolute(executable)) return error.ExpectedAbsoluteZlsPath;
        return check(a, io, executable, workspace, allow_rustup_proxy);
    }
    var deferred_error: anyerror = error.ZlsNotFound;
    var entries = std.mem.tokenizeScalar(u8, path, std.fs.path.delimiter);
    while (entries.next()) |directory| {
        if (!std.fs.path.isAbsolute(directory)) continue;
        const candidate = try std.fs.path.join(a, &.{ directory, name });
        defer a.free(candidate);
        return check(a, io, candidate, workspace, allow_rustup_proxy) catch |err| switch (err) {
            error.ZlsNotFound => continue,
            error.ZlsPermissionDenied, error.InvalidZlsExecutable, error.ZlsInsideWorkspace => {
                deferred_error = err;
                continue;
            },
            else => return err,
        };
    }
    return deferred_error;
}

fn check(a: std.mem.Allocator, io: std.Io, candidate: []const u8, workspace: ?[]const u8, allow_rustup_proxy: bool) ![:0]u8 {
    const executable = std.Io.Dir.cwd().realPathFileAlloc(io, candidate, a) catch |err| return lookupError(err);
    errdefer a.free(executable);
    if (workspace) |root| if (inside(root, executable)) return error.ZlsInsideWorkspace;
    const stat = std.Io.Dir.cwd().statFile(io, executable, .{}) catch |err| return lookupError(err);
    if (stat.kind != .file) return error.InvalidZlsExecutable;
    std.Io.Dir.accessAbsolute(io, executable, .{ .execute = true }) catch |err| return lookupError(err);
    // Rustup dispatches its installed component by the invoked name.
    if (allow_rustup_proxy and std.mem.eql(u8, std.fs.path.basename(executable), if (is_windows) "rustup.exe" else "rustup")) {
        const parent_path = std.fs.path.dirname(candidate) orelse return error.InvalidZlsExecutable;
        var parent = try std.Io.Dir.openDirAbsolute(io, parent_path, .{});
        defer parent.close(io);
        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const directory = buffer[0..try parent.realPath(io, &buffer)];
        if (workspace) |root| if (inside(root, directory)) return error.ZlsInsideWorkspace;
        const proxy = try std.fs.path.joinZ(a, &.{ directory, std.fs.path.basename(candidate) });
        a.free(executable);
        return proxy;
    }
    return executable;
}

pub fn inside(root: []const u8, path: []const u8) bool {
    return root.len != 0 and (std.mem.eql(u8, root, path) or (root.len < path.len and std.mem.startsWith(u8, path, root) and
        (std.fs.path.isSep(root[root.len - 1]) or std.fs.path.isSep(path[root.len]))));
}

fn lookupError(err: anyerror) anyerror {
    return switch (err) {
        error.FileNotFound, error.NotDir => error.ZlsNotFound,
        error.AccessDenied, error.PermissionDenied => error.ZlsPermissionDenied,
        error.InvalidExe, error.IsDir => error.InvalidZlsExecutable,
        else => err,
    };
}

fn identifyVersion(raw: []const u8) ![]const u8 {
    if (raw.len > 128) return error.InvalidZlsVersion;
    const version = std.mem.trim(u8, raw, " \t\r\n");
    _ = std.SemanticVersion.parse(version) catch return error.InvalidZlsVersion;
    if (!std.mem.eql(u8, version, supported_version)) return error.UnsupportedZlsVersion;
    return supported_version;
}

pub fn failureMessage(err: anyerror) []const u8 {
    return switch (err) {
        error.ZlsNotFound => "Install ZLS 0.16.0 or provide its absolute path.",
        error.ExpectedAbsoluteZlsPath => "Provide an absolute path to ZLS.",
        error.ZlsInsideWorkspace => "Choose a ZLS executable located outside the workspace.",
        error.ZlsPermissionDenied => "Check execute permissions on the ZLS binary and its directory.",
        error.InvalidZlsExecutable => "Choose a runnable ZLS executable.",
        error.InvalidZlsVersion => "ZLS returned an invalid version. Check the selected binary.",
        error.UnsupportedZlsVersion => "This Zigide build expects ZLS 0.16.0.",
        error.ZlsVersionTimeout => "The ZLS version check timed out.",
        else => "Unable to run the ZLS version check.",
    };
}

test "ZLS identity requires the pinned semantic version" {
    try std.testing.expectEqualStrings(supported_version, try identifyVersion("0.16.0\r\n"));
    try std.testing.expectError(error.UnsupportedZlsVersion, identifyVersion("0.16.1"));
    try std.testing.expectError(error.InvalidZlsVersion, identifyVersion("0.16.0\nother output"));
}

test "explicit and discovered paths cannot select a workspace executable" {
    const io = std.testing.io;
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = executable_name, .data = "workspace fixture" });
    var path: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root = path[0..try tmp.dir.realPath(io, &path)];
    const candidate = try std.fs.path.join(a, &.{ root, executable_name });
    defer a.free(candidate);
    try std.testing.expectError(error.ExpectedAbsoluteZlsPath, resolve(a, io, "./zls", "", root));
    try std.testing.expectError(error.ZlsNotFound, resolve(a, io, null, ".", root));
    try std.testing.expectError(error.ZlsInsideWorkspace, resolve(a, io, candidate, "", root));
    try std.testing.expectError(error.ZlsInsideWorkspace, resolve(a, io, null, root, root));
    // Windows has no execute bit; the version probe rejects a non-executable.
    if (!is_windows) try std.testing.expectError(error.ZlsPermissionDenied, resolve(a, io, candidate, "", null));
}
