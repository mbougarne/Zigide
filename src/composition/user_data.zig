const std = @import("std");

const UserData = @This();
const profile_subdirectory = "Library" ++ std.fs.path.sep_str ++ "Application Support" ++ std.fs.path.sep_str ++ "Zigide";

home: []const u8,
directory: []const u8,

pub const Entry = enum { settings, keybindings, recovery, extensions, toolchain };

pub fn resolve(allocator: std.mem.Allocator, home: ?[]const u8) !?UserData {
    const home_path = home orelse return null;
    if (!std.fs.path.isAbsolute(home_path)) return error.InvalidHomeDirectory;
    return .{ .home = home_path, .directory = try std.fs.path.join(allocator, &.{ home_path, profile_subdirectory }) };
}

pub fn prepare(self: UserData, io: std.Io) !void {
    var home = try std.Io.Dir.openDirAbsolute(io, self.home, .{});
    defer home.close(io);
    _ = try home.createDirPathStatus(io, profile_subdirectory, .fromMode(0o700));
}

test "first launch creates the private profile below an existing empty home" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const io = std.testing.io;
    const allocator = arena.allocator();
    const home = try temporary.dir.realPathFileAlloc(io, ".", allocator);
    const profile = (try resolve(allocator, home)).?;

    try profile.prepare(io);
    try profile.prepare(io);
    var directory = try std.Io.Dir.openDirAbsolute(io, profile.directory, .{ .follow_symlinks = false });
    defer directory.close(io);
    try std.testing.expectEqual(@as(std.posix.mode_t, 0o700), (try directory.stat(io)).permissions.toMode() & 0o777);

    const missing_home = try std.fs.path.join(allocator, &.{ home, "missing" });
    const unavailable = (try resolve(allocator, missing_home)).?;
    try std.testing.expectError(error.FileNotFound, unavailable.prepare(io));
}

pub fn path(self: UserData, allocator: std.mem.Allocator, entry: Entry) ![]const u8 {
    const name = switch (entry) {
        .settings => "settings.json",
        .keybindings => "keybindings.json",
        .recovery => "Recovery",
        .extensions => "Extensions",
        .toolchain => "toolchain.json",
    };
    return std.fs.path.join(allocator, &.{ self.directory, name });
}

test "macOS profile paths are stable and independent of the launch directory" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const base = "/Users/Preview Test/Library/Application Support/Zigide";
    const profile = (try resolve(allocator, "/Users/Preview Test")).?;
    try std.testing.expectEqualStrings(base, profile.directory);
    try std.testing.expectEqualStrings(base ++ "/settings.json", try profile.path(allocator, .settings));
    try std.testing.expectEqualStrings(base ++ "/keybindings.json", try profile.path(allocator, .keybindings));
    try std.testing.expectEqualStrings(base ++ "/Recovery", try profile.path(allocator, .recovery));
    try std.testing.expectEqualStrings(base ++ "/Extensions", try profile.path(allocator, .extensions));
    try std.testing.expect((try resolve(allocator, null)) == null);
    try std.testing.expectError(error.InvalidHomeDirectory, resolve(allocator, ""));
    try std.testing.expectError(error.InvalidHomeDirectory, resolve(allocator, "Zigide.app/Contents"));
}
