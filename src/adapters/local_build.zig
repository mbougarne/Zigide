//! Built-in Zig task process on the first-release POSIX target. The caller
//! polls from the application thread. Pipes are read only when ready.
const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;
const TaskOutput = @import("ports").TaskOutput;

pub const Task = @import("ports").ZigTask;
const grace_ns = 300 * std.time.ns_per_ms;
const drain_ns = 500 * std.time.ns_per_ms;

pub const Output = struct {
    buffer: [64 * 1024]u8 = undefined,
    len: usize = 0,
    dropped: usize = 0,
    new_line: bool = true,

    pub fn slice(self: *const Output) []const u8 {
        return self.buffer[0..self.len];
    }
};

pub const Build = struct {
    io: std.Io,
    child: ?std.process.Child = null,
    deadline: ?i96 = null,
    stopping: ?Stop = null,
    forced: bool = false,
    state: State = .idle,
    completion: ?Completion = null,
    stdout: Output = .{},
    stderr: Output = .{},
    line_starts: [160]LineStart = undefined,
    line_count: usize = 0,
    omitted_lines: bool = false,
    pipes_cut_short: bool = false,

    pub const State = enum { idle, running, stopping, finished };
    pub const Completion = union(enum) {
        exited: u8,
        signal: u32,
        cancelled: bool,
        timed_out: bool,
        failed: anyerror,
    };
    const Stop = enum { cancel, timeout };
    const LineStart = struct { stream: TaskOutput.Stream, offset: u16 };

    /// A tool probe runs outside the workspace with an empty environment.
    pub fn startVersionProbe(self: *Build, executable: []const u8) !void {
        try self.startToolVersionProbe(executable, "--version");
    }

    pub fn startCompilerVersionProbe(self: *Build, executable: []const u8) !void {
        try self.startToolVersionProbe(executable, "version");
    }

    fn startToolVersionProbe(self: *Build, executable: []const u8, argument: []const u8) !void {
        if (self.child != null) return error.BuildInProgress;
        if (!std.fs.path.isAbsolute(executable)) return error.InvalidBuildPath;
        var env = std.process.Environ.Map.init(std.heap.page_allocator);
        defer env.deinit();
        try self.spawn(&.{ executable, argument }, .{ .path = "/" }, &env, 3 * std.time.ns_per_s);
    }

    pub fn start(self: *Build, allocator: std.mem.Allocator, executable: []const u8, root: []const u8, parent: *const std.process.Environ.Map, timeout_ns: ?i96) !void {
        return self.startTask(allocator, executable, root, parent, timeout_ns, .build);
    }

    pub fn startTask(self: *Build, allocator: std.mem.Allocator, executable: []const u8, root: []const u8, parent: *const std.process.Environ.Map, timeout_ns: ?i96, task: Task) !void {
        if (self.child != null) return error.BuildInProgress;
        if (!std.fs.path.isAbsolute(executable) or !std.fs.path.isAbsolute(root)) return error.InvalidBuildPath;
        const directory = std.Io.Dir.openDirAbsolute(self.io, root, .{ .follow_symlinks = false }) catch |err| switch (err) {
            error.FileNotFound, error.NotDir, error.SymLinkLoop => return error.InvalidBuildDirectory,
            error.AccessDenied, error.PermissionDenied => return error.BuildDirectoryDenied,
            else => return err,
        };
        defer directory.close(self.io);
        var actual: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const length = try directory.realPath(self.io, &actual);
        if (!std.mem.eql(u8, root, actual[0..length])) return error.WorkspaceMoved;
        const build_file = directory.statFile(self.io, "build.zig", .{ .follow_symlinks = false }) catch |err| switch (err) {
            error.FileNotFound => return error.NoBuildFile,
            error.AccessDenied, error.PermissionDenied => return error.BuildDirectoryDenied,
            else => return err,
        };
        if (build_file.kind != .file) return error.NoBuildFile;
        var env = std.process.Environ.Map.init(allocator);
        defer env.deinit();
        for ([_][]const u8{ "HOME", "TMPDIR", "LANG", "LC_ALL" }) |key| {
            if (parent.get(key)) |value| try env.put(key, value);
        }
        try env.put("PATH", "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin");
        try env.put("NO_COLOR", "1");
        try env.put("TERM", "dumb");
        const argv = [_][]const u8{ executable, "build", "-j2", @tagName(task) };
        const args = if (task == .build) argv[0..3] else &argv;
        self.spawn(args, .{ .dir = directory }, &env, timeout_ns) catch |err| switch (err) {
            error.FileNotFound, error.NotDir => return error.BuildExecutableMissing,
            error.AccessDenied, error.PermissionDenied => return error.BuildExecutableDenied,
            error.InvalidExe, error.IsDir => return error.InvalidBuildExecutable,
            else => return err,
        };
    }

    fn spawn(self: *Build, argv: []const []const u8, cwd: std.process.Child.Cwd, env: ?*const std.process.Environ.Map, timeout_ns: ?i96) !void {
        self.child = try std.process.spawn(self.io, .{
            .argv = argv,
            .cwd = cwd,
            .environ_map = env,
            .pgid = 0,
            .stdin = .ignore,
            .stdout = .pipe,
            .stderr = .pipe,
        });
        errdefer self.deinit();
        try setNonblocking(self.child.?.stdout.?.handle);
        try setNonblocking(self.child.?.stderr.?.handle);
        self.stdout = .{};
        self.stderr = .{};
        self.line_count = 0;
        self.omitted_lines = false;
        self.pipes_cut_short = false;
        self.completion = null;
        self.state = .running;
        self.stopping = null;
        self.forced = false;
        self.deadline = if (timeout_ns) |duration| self.now() + duration else null;
    }

    fn now(self: *const Build) i96 {
        return std.Io.Clock.awake.now(self.io).nanoseconds;
    }

    pub fn cancel(self: *Build) void {
        self.beginStop(.cancel);
    }

    pub fn timedOut(self: *const Build) bool {
        return self.stopping == .timeout;
    }

    fn beginStop(self: *Build, reason: Stop) void {
        if (self.stopping != null or self.child == null) return;
        self.state = .stopping;
        self.stopping = reason;
        self.deadline = self.now() + grace_ns;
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
            if (fds[0].revents != 0) try self.drain(&child.stdout, .stdout, fds[0].revents);
            if (fds[1].revents != 0) try self.drain(&child.stderr, .stderr, fds[1].revents);
        }
        if (child.stdout == null and child.stderr == null and !try groupAlive(child.id.?) and try self.reap()) return;
        const deadline = self.deadline orelse return;
        const instant = self.now();
        if (instant < deadline) return;
        if (self.stopping == null) {
            self.beginStop(.timeout);
        } else if (!self.forced) {
            // The grace period also bounds draining an inherited pipe held by
            // a process that left the task group.
            if (builtin.os.tag == .macos and !try groupAlive(child.id.?)) {
                self.closePipes(child);
                if (try self.reap()) return;
            }
            try self.signalGroup(.KILL);
            posix.kill(child.id.?, .KILL) catch |err| switch (err) {
                error.ProcessNotFound => {},
                else => return err,
            };
            self.forced = true;
            self.deadline = instant + drain_ns;
        } else {
            self.closePipes(child);
            _ = try self.reap();
        }
    }

    fn groupAlive(id: posix.pid_t) !bool {
        if (builtin.os.tag == .macos) return @import("macos_process_group.zig").hasLiveMember(id);
        return false;
    }

    fn closePipes(self: *Build, child: *std.process.Child) void {
        for ([_]*?std.Io.File{ &child.stdout, &child.stderr }) |pipe| {
            if (pipe.*) |file| {
                file.close(self.io);
                pipe.* = null;
                self.pipes_cut_short = true;
            }
        }
    }

    fn reap(self: *Build) !bool {
        var status: c_int = 0;
        const result = posix.system.waitpid(self.child.?.id.?, &status, posix.W.NOHANG);
        if (result == 0) return false;
        if (result < 0) switch (posix.errno(result)) {
            .INTR => return false,
            .CHILD => {
                self.closePipes(&self.child.?);
                self.child = null;
                return error.BuildChildUnavailable;
            },
            else => |err| return posix.unexpectedErrno(err),
        };
        self.child = null;
        const value: u32 = @bitCast(status);
        self.completion = if (self.stopping) |reason| switch (reason) {
            .cancel => .{ .cancelled = self.forced },
            .timeout => .{ .timed_out = self.forced },
        } else if (posix.W.IFEXITED(value)) .{ .exited = posix.W.EXITSTATUS(value) } else if (posix.W.IFSIGNALED(value)) .{ .signal = @intFromEnum(posix.W.TERMSIG(value)) } else .{ .failed = error.UnknownProcessStatus };
        self.state = .finished;
        self.deadline = null;
        return true;
    }

    fn drain(self: *Build, file: *?std.Io.File, stream_name: TaskOutput.Stream, events: i16) !void {
        const stream = file.* orelse return;
        if (events & posix.POLL.NVAL != 0) return error.InvalidBuildPipe;
        if (events & (posix.POLL.IN | posix.POLL.HUP | posix.POLL.ERR) == 0) return;
        var buffer: [4096]u8 = undefined;
        const count = posix.read(stream.handle, &buffer) catch |err| switch (err) {
            error.WouldBlock => return,
            else => return err,
        };
        if (count == 0) {
            stream.close(self.io);
            file.* = null;
        } else self.capture(stream_name, buffer[0..count]);
    }

    fn capture(self: *Build, stream: TaskOutput.Stream, input: []const u8) void {
        const output = if (stream == .stdout) &self.stdout else &self.stderr;
        const keep = @min(input.len, output.buffer.len - output.len);
        const retained = input[0..keep];
        var offset: usize = 0;
        while (offset < retained.len) {
            if (output.new_line) {
                if (self.line_count < self.line_starts.len) {
                    self.line_starts[self.line_count] = .{ .stream = stream, .offset = @intCast(output.len + offset) };
                    self.line_count += 1;
                } else self.omitted_lines = true;
            }
            const end = std.mem.indexOfScalarPos(u8, retained, offset, '\n');
            output.new_line = end != null;
            offset = if (end) |nl| nl + 1 else retained.len;
        }
        @memcpy(output.buffer[output.len..][0..keep], retained);
        output.len += keep;
        output.dropped +|= input.len - keep;
    }

    pub fn outputLines(self: *const Build, arena: std.mem.Allocator) []const TaskOutput.Line {
        const lines = arena.alloc(TaskOutput.Line, self.line_count) catch return &.{};
        for (lines, self.line_starts[0..self.line_count]) |*line, entry| {
            const raw = (if (entry.stream == .stdout) self.stdout.slice() else self.stderr.slice())[entry.offset..];
            const end = std.mem.indexOfScalar(u8, raw, '\n') orelse raw.len;
            line.* = .{ .stream = entry.stream, .bytes = raw[0..end] };
        }
        return lines;
    }

    pub fn outputIncomplete(self: *const Build) bool {
        return self.omitted_lines or self.pipes_cut_short or self.stdout.dropped != 0 or self.stderr.dropped != 0;
    }

    fn fail(self: *Build, err: anyerror) void {
        self.deinit();
        self.completion = .{ .failed = err };
        self.state = .finished;
    }

    pub fn deinit(self: *Build) void {
        if (self.child) |*child| {
            self.signalGroup(.KILL) catch {};
            child.kill(self.io);
            self.child = null;
        }
    }
};

pub fn setNonblocking(fd: posix.fd_t) !void {
    const flags = posix.system.fcntl(fd, posix.F.GETFL);
    if (posix.errno(flags) != .SUCCESS) return error.PipeSetupFailed;
    const mask = @as(u32, @bitCast(posix.O{ .NONBLOCK = true }));
    const result = posix.system.fcntl(fd, posix.F.SETFL, @as(c_int, @intCast(flags)) | @as(c_int, @intCast(mask)));
    if (posix.errno(result) != .SUCCESS) return error.PipeSetupFailed;
}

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
    try std.testing.expect(!build.completion.?.cancelled);
    try build.spawn(&.{ "/bin/sleep", "8" }, .inherit, null, 25 * std.time.ns_per_ms);
    try waitForTest(&build);
    if (build.completion.? == .failed) return build.completion.?.failed;
    try std.testing.expectEqual(.timed_out, std.meta.activeTag(build.completion.?));
    try std.testing.expect(!build.completion.?.timed_out);
}

test "captured lines retain stream observation order and reconstruct split UTF-8" {
    var build: Build = .{ .io = std.testing.io };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    build.capture(.stdout, "\xd8");
    build.capture(.stderr, "error\n");
    build.capture(.stdout, "\xb3لام\nlast\n");
    const lines = build.outputLines(arena.allocator());
    try std.testing.expectEqual(@as(usize, 3), lines.len);
    try std.testing.expectEqual(.stdout, lines[0].stream);
    try std.testing.expectEqualStrings("سلام", lines[0].bytes);
    try std.testing.expectEqual(.stderr, lines[1].stream);
    try std.testing.expectEqualStrings("error", lines[1].bytes);
    try std.testing.expectEqualStrings("last", lines[2].bytes);
}

test "simultaneous pipe floods remain bounded and yield before completion" {
    const io = std.testing.io;
    const fixture = @import("task_test_options").task_child;
    var build: Build = .{ .io = io };
    defer build.deinit();
    const started = build.now();
    try build.spawn(&.{ fixture, "flood" }, .inherit, null, 8 * std.time.ns_per_s);
    var first_output: ?i96 = null;
    const until = build.now() + 5 * std.time.ns_per_s;
    while (build.state != .finished and build.now() < until) {
        build.tick();
        if (first_output == null and build.state == .running and (build.stdout.len != 0 or build.stderr.len != 0))
            first_output = build.now();
        try std.Io.sleep(io, .fromMilliseconds(2), .awake);
    }
    try std.testing.expectEqual(Build.State.finished, build.state);
    try std.testing.expectEqual(Build.Completion{ .exited = 0 }, build.completion.?);
    const output_at = first_output orelse return error.BuildOutputNotStreamed;
    previewTiming("task_first_output", output_at - started);
    previewTiming("task_complete", build.now() - started);
    for ([_]*const Output{ &build.stdout, &build.stderr }) |output| {
        try std.testing.expectEqual(output.buffer.len, output.len);
        try std.testing.expectEqual(256 * 1024 + 1, output.len + output.dropped);
    }
    try std.testing.expect(build.outputIncomplete());
    try std.testing.expect(build.child == null);
}

test "cancel and timeout stop an orphaned same-group descendant with closed pipes" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const io = std.testing.io;
    const fixture = @import("task_test_options").task_child;
    var build: Build = .{ .io = io };
    defer build.deinit();
    for ([_]Build.Stop{ .cancel, .timeout }) |reason| {
        try build.spawn(&.{ fixture, "descendant" }, .inherit, null, null);
        const group = build.child.?.id.?;
        const until = build.now() + 3 * std.time.ns_per_s;
        while (build.now() < until) {
            build.tick();
            const child = build.child orelse return error.DescendantEscapedCompletion;
            if (child.stdout == null and child.stderr == null) break;
            try std.Io.sleep(io, .fromMilliseconds(5), .awake);
        }
        try std.testing.expectEqual(Build.State.running, build.state);
        try std.testing.expect(build.child.?.stdout == null and build.child.?.stderr == null);
        try std.testing.expect(std.mem.startsWith(u8, build.stdout.slice(), "descendant ready "));
        const stop_started = build.now();
        if (reason == .cancel) build.cancel() else build.deadline = build.now() + 25 * std.time.ns_per_ms;
        try waitForTest(&build);
        const expected: Build.Completion = if (reason == .cancel) .{ .cancelled = true } else .{ .timed_out = true };
        try std.testing.expectEqual(expected, build.completion.?);
        try std.testing.expect(!try Build.groupAlive(group));
        previewTiming(if (reason == .cancel) "task_cancel_cleanup" else "task_timeout_cleanup", build.now() - stop_started);
    }
}

test "spawn failures distinguish executable, directory and permissions and leave no handles" {
    const io = std.testing.io;
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "build.zig", .data = "" });
    var path: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root = path[0..try tmp.dir.realPath(io, &path)];
    const missing = try std.fs.path.join(a, &.{ root, "missing" });
    defer a.free(missing);
    const unexecutable = try std.fs.path.join(a, &.{ root, "build.zig" });
    defer a.free(unexecutable);
    var env = std.process.Environ.Map.init(a);
    defer env.deinit();
    var build: Build = .{ .io = io };
    defer build.deinit();
    try std.testing.expectError(error.InvalidBuildDirectory, build.start(a, "/bin/sleep", missing, &env, null));
    try std.testing.expectError(error.BuildExecutableMissing, build.start(a, missing, root, &env, null));
    try std.testing.expectError(error.BuildExecutableDenied, build.start(a, unexecutable, root, &env, null));
    try std.testing.expect(build.child == null);
    const fixture = @import("task_test_options").task_child;
    const failure_started = build.now();
    try build.spawn(&.{ fixture, "exit" }, .inherit, null, null);
    try waitForTest(&build);
    try std.testing.expectEqual(Build.Completion{ .exited = 7 }, build.completion.?);
    previewTiming("task_failure_observed", build.now() - failure_started);
    const recovery_started = build.now();
    try build.spawn(&.{ fixture, "signal" }, .inherit, null, null);
    try waitForTest(&build);
    try std.testing.expectEqual(Build.Completion{ .signal = @intFromEnum(posix.SIG.TERM) }, build.completion.?);
    previewTiming("task_reuse_after_failure", build.now() - recovery_started);
}

fn previewTiming(name: []const u8, elapsed: i96) void {
    if (@import("task_test_options").preview_timings)
        std.debug.print("preview,{s},0,{d},0\n", .{ name, elapsed });
}

fn waitForTest(build: *Build) !void {
    const until = build.now() + 4 * std.time.ns_per_s;
    while (build.state != .finished and build.now() < until) {
        build.tick();
        try std.Io.sleep(build.io, .fromMilliseconds(5), .awake);
    }
    try std.testing.expectEqual(Build.State.finished, build.state);
}
