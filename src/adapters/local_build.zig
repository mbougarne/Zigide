//! Built-in Zig task process on the first-release POSIX target. The caller
//! polls from the application thread. Pipes are read only when ready.
const std = @import("std");
const posix = std.posix;

pub const Output = struct {
    buffer: [64 * 1024]u8 = undefined,
    len: usize = 0,
    dropped: usize = 0,

    pub fn slice(self: *const Output) []const u8 {
        return self.buffer[0..self.len];
    }

    fn append(self: *Output, input: []const u8) void {
        const keep = @min(input.len, self.buffer.len - self.len);
        @memcpy(self.buffer[self.len..][0..keep], input[0..keep]);
        self.len += keep;
        self.dropped +|= input.len - keep;
    }
};

pub const Build = struct {
    io: std.Io,
    child: ?std.process.Child = null,
    deadline: i96 = 0,
    stopping: ?Stop = null,
    forced: bool = false,
    state: State = .idle,
    completion: ?Completion = null,
    stdout: Output = .{},
    stderr: Output = .{},

    pub const State = enum { idle, running, stopping, finished };
    pub const Completion = union(enum) {
        exited: u8,
        signal: u32,
        cancelled: bool,
        timed_out: bool,
        failed: anyerror,
    };
    const Stop = enum { cancel, timeout };

    pub fn start(self: *Build, allocator: std.mem.Allocator, executable: []const u8, root: []const u8, parent: *const std.process.Environ.Map) !void {
        if (self.child != null) return error.BuildInProgress;
        if (!std.fs.path.isAbsolute(executable) or !std.fs.path.isAbsolute(root)) return error.InvalidBuildPath;
        const directory = try std.Io.Dir.openDirAbsolute(self.io, root, .{ .follow_symlinks = false });
        defer directory.close(self.io);
        var actual: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const length = try directory.realPath(self.io, &actual);
        if (!std.mem.eql(u8, root, actual[0..length])) return error.WorkspaceMoved;
        if ((try directory.statFile(self.io, "build.zig", .{ .follow_symlinks = false })).kind != .file) return error.NoBuildFile;
        var env = std.process.Environ.Map.init(allocator);
        defer env.deinit();
        for ([_][]const u8{ "HOME", "TMPDIR", "LANG", "LC_ALL" }) |key| {
            if (parent.get(key)) |value| try env.put(key, value);
        }
        try env.put("PATH", "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin");
        try env.put("NO_COLOR", "1");
        try env.put("TERM", "dumb");
        try self.spawn(&.{ executable, "build", "-j2" }, .{ .dir = directory }, &env, 120 * std.time.ns_per_s);
    }

    fn spawn(self: *Build, argv: []const []const u8, cwd: std.process.Child.Cwd, env: ?*const std.process.Environ.Map, timeout_ns: i96) !void {
        self.child = try std.process.spawn(self.io, .{
            .argv = argv,
            .cwd = cwd,
            .environ_map = env,
            .pgid = 0,
            .stdin = .ignore,
            .stdout = .pipe,
            .stderr = .pipe,
        });
        self.stdout.len = 0;
        self.stdout.dropped = 0;
        self.stderr.len = 0;
        self.stderr.dropped = 0;
        self.completion = null;
        self.state = .running;
        self.stopping = null;
        self.forced = false;
        self.deadline = self.now() + timeout_ns;
    }

    fn now(self: *const Build) i96 {
        return std.Io.Clock.awake.now(self.io).nanoseconds;
    }

    pub fn cancel(self: *Build) void {
        self.beginStop(.cancel);
    }

    fn beginStop(self: *Build, reason: Stop) void {
        if (self.stopping != null or self.child == null) return;
        self.state = .stopping;
        self.stopping = reason;
        self.deadline = self.now() + 300 * std.time.ns_per_ms;
        self.signalGroup(.TERM) catch |err| self.fail(err);
    }

    fn signalGroup(self: *const Build, signal: posix.SIG) !void {
        const id = self.child.?.id.?;
        posix.kill(-id, signal) catch |err| switch (err) {
            error.ProcessNotFound => {},
            else => return err,
        };
    }

    pub fn tick(self: *Build) void {
        self.step() catch |err| self.fail(err);
    }

    fn step(self: *Build) !void {
        const child = if (self.child) |*active| active else return;
        for (0..8) |_| {
            var fds = [_]posix.pollfd{
                .{ .fd = if (child.stdout) |file| file.handle else -1, .events = posix.POLL.IN, .revents = 0 },
                .{ .fd = if (child.stderr) |file| file.handle else -1, .events = posix.POLL.IN, .revents = 0 },
            };
            if (try posix.poll(&fds, 0) == 0) break;
            if (fds[0].revents != 0) try drain(self.io, &child.stdout, &self.stdout, fds[0].revents);
            if (fds[1].revents != 0) try drain(self.io, &child.stderr, &self.stderr, fds[1].revents);
        }
        if (child.stdout == null and child.stderr == null and try self.reap()) return;
        if (self.now() < self.deadline) return;
        if (self.stopping == null) {
            self.beginStop(.timeout);
        } else if (!self.forced) {
            try self.signalGroup(.KILL);
            self.forced = true;
        }
    }

    fn reap(self: *Build) !bool {
        var status: c_int = 0;
        const result = posix.system.waitpid(self.child.?.id.?, &status, posix.W.NOHANG);
        if (result == 0) return false;
        if (result < 0) switch (posix.errno(result)) {
            .INTR => return false,
            else => |err| return posix.unexpectedErrno(err),
        };
        self.child = null;
        const value: u32 = @bitCast(status);
        self.completion = if (self.stopping) |reason| switch (reason) {
            .cancel => .{ .cancelled = self.forced },
            .timeout => .{ .timed_out = self.forced },
        } else if (posix.W.IFEXITED(value)) .{ .exited = posix.W.EXITSTATUS(value) } else if (posix.W.IFSIGNALED(value)) .{ .signal = @intFromEnum(posix.W.TERMSIG(value)) } else .{ .failed = error.UnknownProcessStatus };
        self.state = .finished;
        return true;
    }

    fn drain(io: std.Io, file: *?std.Io.File, output: *Output, events: i16) !void {
        const stream = file.* orelse return;
        if (events & posix.POLL.NVAL != 0) return error.InvalidBuildPipe;
        if (events & (posix.POLL.IN | posix.POLL.HUP | posix.POLL.ERR) == 0) return;
        var buffer: [4096]u8 = undefined;
        const count = posix.read(stream.handle, &buffer) catch |err| switch (err) {
            error.WouldBlock => return,
            else => return err,
        };
        if (count == 0) {
            stream.close(io);
            file.* = null;
        } else output.append(buffer[0..count]);
    }

    fn fail(self: *Build, err: anyerror) void {
        self.deinit();
        self.completion = .{ .failed = err };
        self.state = .finished;
    }

    pub fn deinit(self: *Build) void {
        if (self.child) |*child| {
            self.signalGroup(.KILL) catch {
                child.kill(self.io);
                self.child = null;
                return;
            };
            _ = child.wait(self.io) catch {
                child.kill(self.io);
            };
            self.child = null;
        }
    }
};

pub fn findZig(allocator: std.mem.Allocator, io: std.Io, parent: *const std.process.Environ.Map) ![]u8 {
    var paths = std.mem.tokenizeScalar(u8, parent.get("PATH") orelse "", ':');
    while (paths.next()) |directory| {
        if (!std.fs.path.isAbsolute(directory)) continue;
        if (try resolveExecutable(allocator, io, directory)) |path| return path;
    }
    for ([_][]const u8{ "/opt/homebrew/bin", "/usr/local/bin" }) |directory| {
        if (try resolveExecutable(allocator, io, directory)) |path| return path;
    }
    return error.ZigNotFound;
}

fn resolveExecutable(allocator: std.mem.Allocator, io: std.Io, directory: []const u8) !?[]u8 {
    const candidate = try std.fs.path.join(allocator, &.{ directory, "zig" });
    defer allocator.free(candidate);
    var resolved: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const length = std.Io.Dir.cwd().realPathFile(io, candidate, &resolved) catch return null;
    const path = resolved[0..length];
    const stat = std.Io.Dir.cwd().statFile(io, path, .{}) catch return null;
    if (stat.kind != .file) return null;
    std.Io.Dir.accessAbsolute(io, path, .{ .execute = true }) catch return null;
    return try allocator.dupe(u8, path);
}

test "local task reports output, completion, and cancellation while polled" {
    const io = std.testing.io;
    var build: Build = .{ .io = io };
    defer build.deinit();
    try build.spawn(&.{ "/usr/bin/printf", "%s", "العربية" }, .inherit, null, 3 * std.time.ns_per_s);
    try waitForTest(&build);
    try std.testing.expectEqual(@as(u8, 0), build.completion.?.exited);
    try std.testing.expectEqualStrings("العربية", build.stdout.slice());
    try build.spawn(&.{ "/bin/sleep", "8" }, .inherit, null, 3 * std.time.ns_per_s);
    build.cancel();
    try waitForTest(&build);
    if (build.completion.? == .failed) return build.completion.?.failed;
    try std.testing.expectEqual(.cancelled, std.meta.activeTag(build.completion.?));
    try build.spawn(&.{ "/bin/sleep", "8" }, .inherit, null, 25 * std.time.ns_per_ms);
    try waitForTest(&build);
    if (build.completion.? == .failed) return build.completion.?.failed;
    try std.testing.expectEqual(.timed_out, std.meta.activeTag(build.completion.?));
}

fn waitForTest(build: *Build) !void {
    const until = build.now() + 4 * std.time.ns_per_s;
    while (build.state != .finished and build.now() < until) {
        build.tick();
        try std.Io.sleep(build.io, .fromMilliseconds(5), .awake);
    }
    try std.testing.expectEqual(Build.State.finished, build.state);
}
