//! Deterministic byte transport for exercising SDK handlers and framing.
const std = @import("std");
const streams = @import("transport.zig");

pub const Fragment = struct {
    bytes: []const u8,
    /// Expose this response after at least this many writes by the SDK.
    after_write: usize = 0,
};

/// Borrows input fragments. Owns the concatenated output until deinit.
/// A finite wait advances the manual clock when no bytes are available.
pub const Memory = struct {
    allocator: std.mem.Allocator,
    input: []const Fragment,
    output: std.ArrayList(u8) = .empty,
    cursor: usize = 0,
    offset: usize = 0,
    writes: usize = 0,
    instant: i96 = 0,
    fail_write_after: ?usize = null,

    pub fn deinit(self: *Memory) void {
        self.output.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn transport(self: *Memory) streams.Transport {
        return .{ .context = self, .read = read, .writeAll = writeAll, .now = now };
    }

    fn read(raw: *anyopaque, dest: []u8, wait: streams.Wait) !?usize {
        const self: *Memory = @ptrCast(@alignCast(raw));
        while (self.cursor < self.input.len) {
            const fragment = self.input[self.cursor];
            if (fragment.after_write > self.writes) {
                return switch (wait) {
                    .poll => null,
                    .until => |end| blk: {
                        self.instant = @max(self.instant, end);
                        break :blk null;
                    },
                    .forever => error.UnwrittenTestResponse,
                };
            }
            const bytes = fragment.bytes[self.offset..];
            if (bytes.len == 0) {
                self.cursor += 1;
                self.offset = 0;
                continue;
            }
            const count = @min(dest.len, bytes.len);
            @memcpy(dest[0..count], bytes[0..count]);
            self.offset += count;
            return count;
        }
        return if (wait == .poll) null else 0;
    }

    fn writeAll(raw: *anyopaque, bytes: []const u8, deadline: i96) !void {
        const self: *Memory = @ptrCast(@alignCast(raw));
        if (self.instant >= deadline) return error.WriteDeadlineExceeded;
        if (self.fail_write_after) |max| if (self.writes >= max) return error.PeerClosed;
        try self.output.appendSlice(self.allocator, bytes);
        self.writes += 1;
    }

    fn now(raw: *anyopaque) i96 {
        const self: *Memory = @ptrCast(@alignCast(raw));
        return self.instant;
    }
};
