//! Byte transport shared by stdio and the deterministic test driver.
const std = @import("std");
const builtin = @import("builtin");
const framing = @import("framing");

pub const Wait = union(enum) { poll, until: i96, forever };

/// A transport lends its context to one Session. Zero bytes means EOF;
/// null means that a poll or a finite wait did not have input.
pub const Transport = struct {
    context: *anyopaque,
    read: *const fn (*anyopaque, []u8, Wait) anyerror!?usize,
    writeAll: *const fn (*anyopaque, []const u8, i96) anyerror!void,
    now: *const fn (*anyopaque) i96,
};

pub const Channel = struct {
    io: Transport,
    decoder: framing.Decoder,
    input: [8192]u8 = undefined,
    start: usize = 0,
    end: usize = 0,
    /// Framing and pipe errors retire this byte stream.
    failed: bool = false,

    pub fn init(a: std.mem.Allocator, io: Transport) Channel {
        return .{ .io = io, .decoder = framing.Decoder.init(a, .{}) };
    }

    pub fn deinit(self: *Channel) void {
        self.decoder.deinit();
    }

    pub fn receive(self: *Channel, wait: Wait) !?[]u8 {
        if (self.failed) return error.TransportClosed;
        errdefer self.failed = true;
        while (true) {
            if (self.start < self.end) {
                const chunk = try self.decoder.feed(self.input[self.start..self.end]);
                self.start += chunk.consumed;
                if (chunk.payload) |payload| return payload;
            }
            self.start = 0;
            self.end = 0;
            self.end = (try self.io.read(self.io.context, &self.input, wait)) orelse return null;
            if (self.end > self.input.len) return error.InvalidTransportRead;
            if (self.end == 0) {
                try self.decoder.finish();
                return error.PeerClosed;
            }
        }
    }

    pub fn send(self: *Channel, message: anytype, deadline: i96) !void {
        if (self.failed) return error.TransportClosed;
        const a = self.decoder.allocator;
        const body = try std.json.Stringify.valueAlloc(a, message, .{ .emit_null_optional_fields = @hasField(@TypeOf(message), "error") });
        defer a.free(body);
        const frame = try framing.encode(a, body, .{});
        defer a.free(frame);
        self.io.writeAll(self.io.context, frame, deadline) catch |err| {
            self.failed = true;
            return err;
        };
    }
};

/// The packaged examples target macOS. The public Session works with any
/// driver that preserves these read, write, and deadline semantics.
pub const Stdio = struct {
    io: std.Io,

    pub fn init(io: std.Io) !Stdio {
        if (builtin.os.tag != .macos) return error.UnsupportedStdioPlatform;
        const output = std.Io.File.stdout().handle;
        // Keep a closed IDE pipe from terminating the process before cleanup.
        const f_setnosigpipe = 73; // Darwin F_SETNOSIGPIPE
        if (std.posix.errno(std.posix.system.fcntl(output, f_setnosigpipe, @as(c_int, 1))) != .SUCCESS)
            return error.StdioSetupFailed;
        const flags = std.posix.system.fcntl(output, std.posix.F.GETFL, @as(c_int, 0));
        if (std.posix.errno(flags) != .SUCCESS) return error.StdioSetupFailed;
        const bits: std.posix.O = @bitCast(@as(u32, @intCast(flags)));
        var nonblocking = bits;
        nonblocking.NONBLOCK = true;
        if (std.posix.errno(std.posix.system.fcntl(output, std.posix.F.SETFL, @as(u32, @bitCast(nonblocking)))) != .SUCCESS)
            return error.StdioSetupFailed;
        return .{ .io = io };
    }

    pub fn transport(self: *Stdio) Transport {
        return .{ .context = self, .read = read, .writeAll = writeAll, .now = now };
    }

    fn now(raw: *anyopaque) i96 {
        const self: *Stdio = @ptrCast(@alignCast(raw));
        return std.Io.Clock.awake.now(self.io).nanoseconds;
    }

    fn read(raw: *anyopaque, buffer: []u8, wait: Wait) !?usize {
        const input = std.Io.File.stdin().handle;
        if (!try poll(raw, input, std.posix.POLL.IN, wait)) return null;
        return std.posix.read(input, buffer) catch |err| switch (err) {
            error.WouldBlock => null,
            else => return err,
        };
    }

    fn writeAll(raw: *anyopaque, bytes: []const u8, deadline: i96) !void {
        const output = std.Io.File.stdout().handle;
        var remaining = bytes;
        while (remaining.len != 0) {
            if (!try poll(raw, output, std.posix.POLL.OUT, .{ .until = deadline })) return error.WriteDeadlineExceeded;
            const n = std.posix.system.write(output, remaining.ptr, remaining.len);
            switch (std.posix.errno(n)) {
                .SUCCESS => if (n > 0) {
                    remaining = remaining[@intCast(n)..];
                } else return error.TransportClosed,
                .AGAIN, .INTR => {},
                .PIPE => return error.PeerClosed,
                else => |err| return std.posix.unexpectedErrno(err),
            }
        }
    }

    fn poll(raw: *anyopaque, fd: std.posix.fd_t, mask: i16, wait: Wait) !bool {
        const timeout: i32 = switch (wait) {
            .poll => 0,
            .forever => -1,
            .until => |deadline| blk: {
                const left = deadline -| now(raw);
                if (left <= 0) return false;
                break :blk @intCast(@min(std.math.maxInt(i32), @divTrunc(left - 1, std.time.ns_per_ms) + 1));
            },
        };
        var fds = [_]std.posix.pollfd{.{ .fd = fd, .events = mask, .revents = 0 }};
        if (try std.posix.poll(&fds, timeout) == 0) return false;
        if (fds[0].revents & std.posix.POLL.NVAL != 0) return error.TransportClosed;
        return fds[0].revents & (mask | std.posix.POLL.HUP | std.posix.POLL.ERR) != 0;
    }
};
