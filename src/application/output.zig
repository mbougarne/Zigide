//! Bounded, in-memory status channels. Producers publish structured status
//! text here; tool payloads and source excerpts are kept out of this store.
const std = @import("std");

pub const Channel = enum { task, zls, extension, application };
pub const max_lines = 40;
pub const max_line_bytes = 240;
const Line = struct { text: [max_line_bytes]u8 = undefined, len: usize = 0 };
const Buffer = struct {
    lines: [max_lines]Line = undefined,
    next: usize = 0,
    count: usize = 0,
    dropped: usize = 0,
    clipped: bool = false,
};
pub const View = struct { lines: []const []const u8 = &.{}, dropped: usize = 0, clipped: bool = false };

pub const Channels = struct {
    buffers: [std.enums.values(Channel).len]Buffer = @splat(.{}),

    pub fn reset(self: *Channels) void {
        self.* = .{};
    }

    pub fn clear(self: *Channels, channel: Channel) void {
        self.buffers[@intFromEnum(channel)] = .{};
    }

    pub fn record(self: *Channels, channel: Channel, message: []const u8) void {
        const buffer = &self.buffers[@intFromEnum(channel)];
        const line = &buffer.lines[buffer.next];
        line.len = 0;
        if (std.unicode.utf8ValidateSlice(message)) {
            var scalars = (std.unicode.Utf8View.initUnchecked(message)).iterator();
            while (scalars.nextCodepointSlice()) |bytes| {
                if (bytes.len == 1 and std.ascii.isControl(bytes[0])) continue;
                if (line.len + bytes.len > max_line_bytes) {
                    buffer.clipped = true;
                    break;
                }
                @memcpy(line.text[line.len..][0..bytes.len], bytes);
                line.len += bytes.len;
            }
        } else {
            const invalid = "Invalid output text";
            @memcpy(line.text[0..invalid.len], invalid);
            line.len = invalid.len;
        }
        if (buffer.count == max_lines) buffer.dropped +|= 1 else buffer.count += 1;
        buffer.next = (buffer.next + 1) % max_lines;
    }

    pub fn view(self: *const Channels, a: std.mem.Allocator, channel: Channel) View {
        const buffer = &self.buffers[@intFromEnum(channel)];
        const records = a.alloc([]const u8, buffer.count) catch return .{ .clipped = true };
        const first = (buffer.next + max_lines - buffer.count) % max_lines;
        for (records, 0..) |*entry, i| {
            const line = &buffer.lines[(first + i) % max_lines];
            entry.* = a.dupe(u8, line.text[0..line.len]) catch return .{ .clipped = true };
        }
        return .{ .lines = records, .dropped = buffer.dropped, .clipped = buffer.clipped };
    }
};

test "output floods retain the newest bounded records and report loss" {
    var channels: Channels = .{};
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for (0..max_lines + 2) |_| channels.record(.task, "First");
    const long = [_]u8{'x'} ** (max_line_bytes - 1) ++ "نص";
    channels.record(.task, long);
    channels.record(.task, "bad\xff");
    channels.record(.zls, "ZLS ready");
    const task = channels.view(arena.allocator(), .task);
    try std.testing.expectEqual(@as(usize, max_lines), task.lines.len);
    try std.testing.expectEqual(@as(usize, 4), task.dropped);
    try std.testing.expect(task.clipped);
    try std.testing.expectEqual(@as(usize, max_line_bytes - 1), task.lines[max_lines - 2].len);
    try std.testing.expectEqualStrings("Invalid output text", task.lines[max_lines - 1]);
    try std.testing.expectEqualStrings("ZLS ready", channels.view(arena.allocator(), .zls).lines[0]);
}
