const std = @import("std");
const commands = @import("commands");
const foundation = @import("foundation");
pub const Command = commands.Registration;

pub const Entry = struct {
    command: commands.Listed,
    disabled: ?[]const u8,
};

pub fn filter(a: std.mem.Allocator, registry: *commands.Registry, query: []const u8) ![]Entry {
    const listed = try registry.list(a);
    std.mem.sort(commands.Listed, listed, {}, less);
    var result: std.ArrayList(Entry) = .empty;
    var cancellation: foundation.cancellation.Source = .{};
    for (listed) |command| {
        if (!matches(command, query)) continue;
        const disabled: ?[]const u8 = if (command.registration.check(.none, cancellation.token())) |_| null else |err| switch (err) {
            error.DisabledCommand => "Unavailable in the current context",
            error.UnknownCommand => "Command was removed",
            else => "Command is unavailable",
        };
        try result.append(a, .{ .command = command, .disabled = disabled });
        if (result.items.len == 48) break;
    }
    return result.items;
}

fn less(_: void, lhs: commands.Listed, rhs: commands.Listed) bool {
    const order = std.ascii.orderIgnoreCase(lhs.title, rhs.title);
    return if (order == .eq) std.mem.order(u8, lhs.id, rhs.id) == .lt else order == .lt;
}

fn matches(entry: commands.Listed, query: []const u8) bool {
    var tokens = std.mem.tokenizeAny(u8, query, " \t\r\n");
    while (tokens.next()) |token| {
        if (std.ascii.indexOfIgnoreCase(entry.title, token) == null and std.ascii.indexOfIgnoreCase(entry.id, token) == null) return false;
    }
    return true;
}

test "palette orders titles deterministically, supports Arabic search and rejects stale registrations" {
    const a = std.testing.allocator;
    var frame = std.heap.ArenaAllocator.init(a);
    defer frame.deinit();
    var registry = commands.Registry.init(a);
    defer registry.deinit();
    const Handler = struct {
        fn call(raw: *anyopaque, _: commands.Arguments, _: foundation.cancellation.Token) !void {
            const calls: *usize = @ptrCast(@alignCast(raw));
            calls.* += 1;
        }
        fn blocked(_: *anyopaque) bool {
            return false;
        }
    };
    var calls: usize = 0;
    const first = try registry.register("zigide.save", .{ .context = &calls, .title = "Save document", .enabled = Handler.blocked, .call = Handler.call });
    const second = try registry.register("zigide.arabic", .{ .context = &calls, .title = "فتح ملف", .call = Handler.call });
    const found = try filter(frame.allocator(), &registry, "فتح");
    try std.testing.expectEqual(@as(usize, 1), found.len);
    try std.testing.expectEqualStrings("zigide.arabic", found[0].command.id);
    const disabled = try filter(frame.allocator(), &registry, "DOCUMENT save");
    try std.testing.expect(disabled[0].disabled != null);
    try first.dispose();
    try second.dispose();
    _ = try registry.register("zigide.arabic", .{ .context = &calls, .title = "Replacement", .call = Handler.call });
    var cancel: foundation.cancellation.Source = .{};
    try std.testing.expectError(error.UnknownCommand, found[0].command.registration.dispatch(.none, cancel.token()));
    try std.testing.expectEqual(@as(usize, 0), calls);
}
