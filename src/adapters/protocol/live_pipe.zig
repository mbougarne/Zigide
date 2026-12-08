//! Bounded nonblocking LSP pipe I/O on the application thread. POSIX uses a
//! process group and Windows a Job Object (ADR-0006).
const std = @import("std");
const builtin = @import("builtin");
const framing = @import("framing.zig");
const posix = std.posix;
const setNonblocking = @import("../local_build.zig").setNonblocking;
const windows_process = @import("../windows_process.zig");
const is_windows = builtin.os.tag == .windows;

pub const Pipe = struct {
    a: std.mem.Allocator,
    io: std.Io,
    child: std.process.Child,
    decoder: framing.Decoder,
    output: std.ArrayList(u8) = .empty,
    sent: usize = 0,
    input: [8192]u8 = undefined,
    cursor: usize = 0,
    input_len: usize = 0,
    stderr_bytes: usize = 0,
    close_input: bool = false,
    job: if (is_windows) ?windows_process.Job else void = if (is_windows) null else {},

    const limits: framing.Limits = .{};
    const max_queued = 2 * 1024 * 1024;
    extern "c" fn waitid(kind: c_int, id: u32, info: *std.c.siginfo_t, flags: c_int) c_int;

    pub fn start(a: std.mem.Allocator, io: std.Io, argv: []const []const u8, env: *const std.process.Environ.Map) !Pipe {
        return startAt(a, io, argv, env, .{ .path = if (is_windows) "\\" else "/" });
    }

    pub fn startAt(a: std.mem.Allocator, io: std.Io, argv: []const []const u8, env: *const std.process.Environ.Map, cwd: std.process.Child.Cwd) !Pipe {
        var child = try std.process.spawn(io, .{
            .argv = argv,
            .cwd = cwd,
            .environ_map = env,
            .pgid = if (is_windows) null else 0,
            // The job must own the child before it can start descendants.
            .start_suspended = is_windows,
            .stdin = .pipe,
            .stdout = .pipe,
            .stderr = .pipe,
        });
        if (is_windows) {
            errdefer child.kill(io);
            const job = try windows_process.Job.create();
            errdefer {
                job.terminate(1) catch {};
                job.close();
            }
            try job.adopt(&child);
            try windows_process.setNoWait(child.stdin.?.handle);
            return .{ .a = a, .io = io, .child = child, .decoder = framing.Decoder.init(a, limits), .job = job };
        }
        errdefer {
            if (child.id) |pid| posix.kill(-pid, .KILL) catch {};
            child.kill(io);
        }
        const input_fd = child.stdin.?.handle;
        const no_sigpipe = 73; // Darwin F_SETNOSIGPIPE
        if (builtin.os.tag == .macos and posix.errno(posix.system.fcntl(input_fd, no_sigpipe, @as(c_int, 1))) != .SUCCESS)
            return error.PipeSetupFailed;
        try setNonblocking(input_fd);
        try setNonblocking(child.stdout.?.handle);
        try setNonblocking(child.stderr.?.handle);
        return .{ .a = a, .io = io, .child = child, .decoder = framing.Decoder.init(a, limits) };
    }

    pub fn deinit(self: *Pipe) void {
        if (is_windows) {
            if (self.job) |job| {
                job.terminate(1) catch {};
                job.close();
            }
            self.child.kill(self.io);
        } else if (self.child.id) |pid| {
            posix.kill(-pid, .KILL) catch {};
            self.child.kill(self.io);
        }
        self.decoder.deinit();
        self.output.deinit(self.a);
    }

    pub fn killGroup(self: *Pipe) !void {
        if (is_windows) return if (self.job) |job| job.terminate(1);
        const pid = self.child.id orelse return;
        posix.kill(-pid, .KILL) catch |err| switch (err) {
            error.ProcessNotFound => {},
            else => return err,
        };
    }

    pub fn send(self: *Pipe, payload: []const u8) !void {
        if (self.close_input or self.child.stdin == null) return error.ServerInputClosed;
        const bytes = try framing.encode(self.a, payload, limits);
        defer self.a.free(bytes);
        if (self.sent != 0) {
            const remaining = self.output.items[self.sent..];
            std.mem.copyForwards(u8, self.output.items, remaining);
            self.output.items.len = remaining.len;
            self.sent = 0;
        }
        if (self.output.items.len + bytes.len > max_queued) return error.ServerBackpressure;
        try self.output.appendSlice(self.a, bytes);
    }

    pub fn queued(self: *const Pipe) usize {
        return self.output.items.len - self.sent;
    }

    pub fn advance(self: *Pipe) !void {
        if (self.child.stdin) |file| {
            const remaining = self.output.items[self.sent..];
            if (is_windows) {
                if (remaining.len != 0) self.sent += try windows_process.writeReady(file.handle, remaining[0..@min(remaining.len, 32768)]);
            } else if (remaining.len != 0) {
                const result = posix.system.write(file.handle, remaining.ptr, @min(remaining.len, 32768));
                switch (posix.errno(result)) {
                    .SUCCESS => self.sent += @intCast(result),
                    .AGAIN, .INTR => {},
                    .PIPE => return error.BrokenPipe,
                    else => |err| return posix.unexpectedErrno(err),
                }
            }
            if (self.queued() == 0) {
                self.output.clearRetainingCapacity();
                self.sent = 0;
                if (self.close_input) self.close(&self.child.stdin);
            }
        }
        if (self.child.stderr) |file| {
            var bytes: [8192]u8 = undefined;
            if (is_windows) {
                const count = try windows_process.readReady(self.io, file, &bytes) orelse return self.close(&self.child.stderr);
                self.stderr_bytes +|= count;
                return;
            }
            const count = posix.read(file.handle, &bytes) catch |err| switch (err) {
                error.WouldBlock => return,
                else => return err,
            };
            self.stderr_bytes +|= count;
            if (count == 0) self.close(&self.child.stderr);
        }
    }

    /// One read budget is shared by all decoded frames in an application frame.
    pub fn receive(self: *Pipe, budget: *usize) !?[]u8 {
        while (true) {
            if (self.cursor < self.input_len) {
                const result = try self.decoder.feed(self.input[self.cursor..self.input_len]);
                self.cursor += result.consumed;
                if (result.payload) |payload| return payload;
            }
            const file = self.child.stdout orelse return null;
            if (budget.* == 0) return null;
            const window = self.input[0..@min(self.input.len, budget.*)];
            const count = if (is_windows) windows: {
                // Null is end of stream (count 0 below); 0 is nothing ready yet.
                const ready = try windows_process.readReady(self.io, file, window) orelse break :windows 0;
                if (ready == 0) return null;
                break :windows ready;
            } else posix.read(file.handle, window) catch |err| switch (err) {
                error.WouldBlock => return null,
                else => return err,
            };
            if (count == 0) {
                self.close(&self.child.stdout);
                try self.decoder.finish();
                return null;
            }
            budget.* -= count;
            self.cursor = 0;
            self.input_len = count;
        }
    }

    pub fn leaderExited(self: *const Pipe) !bool {
        if (is_windows) return try windows_process.exitCode(self.child.id orelse return true) != null;
        if (builtin.os.tag != .macos) return self.child.stdout == null;
        // Darwin P_PID, WEXITED | WNOWAIT | WNOHANG. Retain ownership of the
        // process-group identifier until descendants are gone or killed.
        var info: std.c.siginfo_t = std.mem.zeroes(std.c.siginfo_t);
        const result = waitid(1, @intCast(self.child.id.?), &info, 0x25);
        switch (posix.errno(result)) {
            // Darwin may still report a stopped child here. Only CLD_EXITED,
            // CLD_KILLED and CLD_DUMPED are terminal.
            .SUCCESS => return info.pid != 0 and info.code >= 1 and info.code <= 3,
            .INTR => return false,
            else => |err| return posix.unexpectedErrno(err),
        }
    }

    pub fn reap(self: *Pipe) !?u8 {
        const pid = self.child.id orelse return error.NoChild;
        if (is_windows) {
            // Like the macOS group check: wait until every job member is gone.
            if (try self.job.?.activeProcesses() != 0) return null;
            const code = try windows_process.exitCode(pid) orelse return null;
            // The process has exited, so waiting only releases its handles.
            _ = self.child.wait(self.io) catch {};
            return if (code <= std.math.maxInt(u8)) @intCast(code) else 255;
        }
        if (builtin.os.tag == .macos and try @import("../macos_process_group.zig").hasLiveMember(pid)) return null;
        var raw: c_int = 0;
        const result = posix.system.waitpid(pid, &raw, posix.W.NOHANG);
        if (result == 0) return null;
        if (result < 0) switch (posix.errno(result)) {
            .INTR => return null,
            .CHILD => {
                self.release();
                return error.NoChild;
            },
            else => |err| return posix.unexpectedErrno(err),
        };
        self.release();
        const status: u32 = @bitCast(raw);
        return if (posix.W.IFEXITED(status)) posix.W.EXITSTATUS(status) else 255;
    }

    fn release(self: *Pipe) void {
        self.close(&self.child.stdin);
        self.close(&self.child.stdout);
        self.close(&self.child.stderr);
        self.child.id = null;
    }

    fn close(self: *Pipe, stream: *?std.Io.File) void {
        if (stream.*) |file| file.close(self.io);
        stream.* = null;
    }
};
