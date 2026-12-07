const std = @import("std");

const UserData = @This();

directory: []const u8,

pub const Entry = enum { settings, keybindings, recovery, extensions };

pub fn resolve(allocator: std.mem.Allocator, home: ?[]const u8) !?UserData {
    const home_path = home orelse return null;
    if (!std.fs.path.isAbsolute(home_path)) return error.InvalidHomeDirectory;
    return .{ .directory = try std.fs.path.join(allocator, &.{ home_path, "Library", "Application Support", "Zigide" }) };
}

pub fn path(self: UserData, allocator: std.mem.Allocator, entry: Entry) ![]const u8 {
    const name = switch (entry) {
        .settings => "settings.json",
        .keybindings => "keybindings.json",
        .recovery => "Recovery",
        .extensions => "Extensions",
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
