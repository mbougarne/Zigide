//! Owns native work-loop requests and admits results only for their originating
//! workspace. Search runs off-thread and the host polls the build process.
const std = @import("std");
const foundation = @import("foundation");
const application = @import("application");
const adapters = @import("adapters");

const loop = application.work_loop;
const diagnostics = application.diagnostics;

pub const Workbench = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    environment: *const std.process.Environ.Map,
    generation: u64 = 0,
    workspace_search: Search,
    quick_open: Search,
    build: adapters.LocalBuild.Build,
    build_task: adapters.LocalBuild.Task = .build,
    requested_task: adapters.LocalBuild.Task = .build,
    build_generation: ?u64 = null,
    build_started_at: i96 = 0,
    task_started_at: i96 = 0,
    task_runs: std.EnumArray(adapters.LocalBuild.Task, ?loop.TaskRun.Retained) = .initFill(null),
    build_timeout_seconds: u16 = 120,
    executable: ?[]u8 = null,
    trusted: ?u64 = null,
    approval: bool = false,
    build_failure: ?anyerror = null,
    problems: diagnostics.Store,
    problem_failure: bool = false,
    output: application.output.Channels = .{},

    pub fn init(allocator: std.mem.Allocator, io: std.Io, environment: *const std.process.Environ.Map) Workbench {
        return .{
            .allocator = allocator,
            .io = io,
            .environment = environment,
            .workspace_search = .{ .io = io },
            .quick_open = .{ .io = io },
            .build = .{ .io = io },
            .problems = .{ .a = allocator },
        };
    }

    pub fn deinit(self: *Workbench) void {
        self.reset(self.generation);
        self.workspace_search.deinit();
        self.quick_open.deinit();
        self.build.deinit();
        if (self.executable) |exe| self.allocator.free(exe);
    }

    pub fn reset(self: *Workbench, generation: u64) void {
        self.generation = generation;
        self.workspace_search.reset(generation);
        self.quick_open.reset(generation);
        self.build.cancel();
        self.build_generation = null;
        self.clearFinishedTasks();
        self.approval = false;
        self.trusted = null;
        self.problems.reset();
        self.problem_failure = false;
        self.output.reset();
    }

    pub fn invalidateSearch(self: *Workbench) void {
        self.workspace_search.invalidateSearch();
        self.quick_open.invalidateSearch();
    }

    pub fn beginBuild(self: *Workbench, root: []const u8, has_unsaved_files: bool, timeout_seconds: u16, task: adapters.LocalBuild.Task, compiler: anyerror![]const u8) void {
        self.prepareBuild(root, has_unsaved_files, timeout_seconds, false, task, compiler);
    }

    pub fn beginExtensionBuild(self: *Workbench, root: []const u8, has_unsaved_files: bool, timeout_seconds: u16, compiler: anyerror![]const u8) void {
        self.prepareBuild(root, has_unsaved_files, timeout_seconds, true, .build, compiler);
    }

    fn prepareBuild(self: *Workbench, root: []const u8, has_unsaved_files: bool, timeout_seconds: u16, ask: bool, task: adapters.LocalBuild.Task, compiler: anyerror![]const u8) void {
        if (self.build.child != null or self.approval) return;
        self.build_failure = null;
        self.requested_task = task;
        self.build_timeout_seconds = timeout_seconds;
        const detected = compiler catch |err| {
            self.build_failure = err;
            return;
        };
        if (self.executable == null or !std.mem.eql(u8, self.executable.?, detected)) {
            const replacement = self.allocator.dupe(u8, detected) catch |err| {
                self.build_failure = err;
                return;
            };
            if (self.executable) |old| self.allocator.free(old);
            self.executable = replacement;
            self.trusted = null;
        }
        if (loop.relativePath(root, self.executable.?) != null) {
            self.build_failure = error.ExecutableInsideWorkspace;
            return;
        }
        if (!ask and self.trusted == self.generation and !has_unsaved_files) self.startBuild(root) else self.approval = true;
    }

    pub fn confirmBuild(self: *Workbench, root: []const u8, approved: bool) void {
        if (!self.approval) return;
        self.approval = false;
        if (!approved) return;
        self.trusted = self.generation;
        self.startBuild(root);
    }

    fn startBuild(self: *Workbench, root: []const u8) void {
        self.build_generation = null;
        self.build_task = self.requested_task;
        self.build_started_at = std.Io.Clock.real.now(self.io).nanoseconds;
        self.task_started_at = std.Io.Clock.awake.now(self.io).nanoseconds;
        const timeout_ns: ?i96 = if (self.build_timeout_seconds == 0) null else @as(i96, self.build_timeout_seconds) * std.time.ns_per_s;
        self.build.startTask(self.allocator, self.executable.?, root, self.environment, timeout_ns, self.build_task) catch |err| {
            self.build_failure = err;
            return;
        };
        self.build_generation = self.generation;
        self.problems.clearOwner(.build);
        self.problem_failure = false;
        self.output.clear(.task);
        var buffer: [32]u8 = undefined;
        self.output.record(.task, std.fmt.bufPrint(&buffer, "Zig {s} started", .{self.build_task.name()}) catch unreachable);
    }

    pub fn tick(self: *Workbench, tree: *adapters.LocalTree, root: ?[]const u8) void {
        self.workspace_search.tick(root);
        self.quick_open.tick(root);
        const previous = self.build.state;
        self.build.tick();
        if (self.build_generation == self.generation and previous != .finished and self.build.state == .finished) {
            var arena = std.heap.ArenaAllocator.init(self.allocator);
            defer arena.deinit();
            const scratch = arena.allocator();
            var finished = self.currentTask(scratch);
            finished.lines = self.build.outputLines(scratch);
            finished.incomplete = self.build.outputIncomplete() or finished.lines.len != self.build.line_count;
            const slot = self.task_runs.getPtr(self.build_task);
            if (slot.*) |*old| old.deinit();
            slot.* = loop.TaskRun.Retained.copy(self.allocator, finished) catch null;
            self.output.record(.task, finished.status);
            if (self.build.outputIncomplete()) self.output.record(.task, "Some raw task output was omitted");
            self.collect(tree, root orelse return) catch {
                self.problem_failure = true;
            };
        }
    }

    fn collect(self: *Workbench, tree: *adapters.LocalTree, root: []const u8) !void {
        var rows: [diagnostics.max_batch]diagnostics.Diagnostic = undefined;
        var count: usize = 0;
        var limited = self.build.outputIncomplete();
        streams: for ([_][]const u8{ self.build.stderr.slice(), self.build.stdout.slice() }) |stream| {
            var lines = std.mem.splitScalar(u8, stream, '\n');
            while (lines.next()) |line| {
                var entry = loop.diagnostic(root, line) orelse continue;
                if (count == rows.len) {
                    limited = true;
                    break :streams;
                }
                if (entry.entry.line != null and entry.path.len != 0) {
                    const stamp = tree.stamp(root, entry.path) catch null;
                    if (stamp) |disk| if (disk.mtime <= self.build_started_at and disk.ctime <= self.build_started_at) {
                        entry.target = .{ .disk = .{ .stamp = disk, .point = .{ .line = entry.entry.line.?, .column = entry.entry.column.? } } };
                    };
                }
                rows[count] = entry;
                count += 1;
            }
        }
        _ = try self.problems.replace(.{ .owner = .build }, null, rows[0..count], limited);
    }

    pub fn hasFinishedTasks(self: *const Workbench) bool {
        if (self.build_failure != null) return true;
        for (self.task_runs.values) |run| if (run != null) return true;
        return false;
    }

    pub fn clearFinishedTasks(self: *Workbench) void {
        for (&self.task_runs.values) |*slot| {
            if (slot.*) |*run| run.deinit();
            slot.* = null;
        }
        self.build_failure = null;
    }

    pub fn taskRun(self: *const Workbench, a: std.mem.Allocator, task: adapters.LocalBuild.Task, include_output: bool) loop.TaskRun {
        if (task == self.requested_task and self.build_failure != null)
            return .{ .phase = .failed, .status = self.buildStatus(a) };
        if (self.build_generation == self.generation and task == self.build_task and self.build.child != null) {
            var run = self.currentTask(a);
            if (include_output) {
                run.lines = self.build.outputLines(a);
                run.incomplete = self.build.outputIncomplete() or run.lines.len != self.build.line_count;
            }
            return run;
        }
        if (self.task_runs.get(task)) |run| {
            var view = run.view;
            view.link_diagnostics = self.build_generation == self.generation and self.build_task == task and self.build.state == .finished;
            return view;
        }
        return .{};
    }

    fn currentTask(self: *const Workbench, a: std.mem.Allocator) loop.TaskRun {
        const phase: loop.TaskRun.Phase = switch (self.build.state) {
            .idle => .idle,
            .running => .running,
            .stopping => .stopping,
            .finished => switch (self.build.completion orelse unreachable) {
                .exited => |code| if (code == 0) .passed else .failed,
                .cancelled => .cancelled,
                .timed_out => .timed_out,
                .signal, .failed => .failed,
            },
        };
        const elapsed = std.Io.Clock.awake.now(self.io).nanoseconds - self.task_started_at;
        return .{
            .phase = phase,
            .status = self.buildStatus(a),
            .elapsed_ms = @intCast(@max(0, @divTrunc(elapsed, std.time.ns_per_ms))),
        };
    }

    pub fn buildStatus(self: *const Workbench, a: std.mem.Allocator) []const u8 {
        if (self.build_failure) |err| return switch (err) {
            error.ZigNotFound, error.BuildExecutableMissing => "Zig executable not found.",
            error.ToolchainChecking => "Checking Zig. Try again when it is ready.",
            error.ToolchainMissing => "Zig is missing. Choose it in Toolchain Settings.",
            error.ToolchainIncompatible => "Use Zig 0.16.0. Change the executable in Toolchain Settings.",
            error.ToolchainUnusable => "Zig could not be verified. Choose a runnable executable outside the workspace.",
            error.ExecutableInsideWorkspace => "Use a Zig executable installed outside the workspace.",
            error.NoBuildFile => "The workspace needs a regular build.zig file.",
            error.InvalidBuildDirectory, error.WorkspaceMoved => "The build directory moved or is unavailable. Reopen the workspace.",
            error.BuildDirectoryDenied => "Permission denied while opening the build directory.",
            error.BuildExecutableDenied => "Permission denied while launching Zig.",
            error.InvalidBuildExecutable => "The Zig executable could not be run.",
            else => "Unable to start or collect the Zig build.",
        };
        if (self.build_generation != self.generation) return "No build run";
        const task = self.build_task.name();
        return switch (self.build.state) {
            .idle => "No build run",
            .running => taskStatus(a, task, "running on saved files…"),
            .stopping => taskStatus(a, task, if (self.build.timedOut()) "deadline reached. Stopping…" else "stopping…"),
            .finished => switch (self.build.completion orelse unreachable) {
                .exited => |code| if (code == 0) taskStatus(a, task, "succeeded") else std.fmt.allocPrint(a, "{s} failed (exit {d})", .{ task, code }) catch "Zig task failed",
                .signal => |code| std.fmt.allocPrint(a, "{s} stopped (signal {d})", .{ task, code }) catch "Zig task stopped",
                .cancelled => |forced| taskStatus(a, task, if (forced) "cancelled (forced stop)" else "cancelled (graceful stop)"),
                .timed_out => |forced| taskStatus(a, task, if (forced) "timed out (forced stop)" else "timed out (graceful stop)"),
                .failed => "Could not complete the build process.",
            },
        };
    }
};

fn taskStatus(allocator: std.mem.Allocator, name: []const u8, state: []const u8) []const u8 {
    return std.fmt.allocPrint(allocator, "{s} {s}", .{ name, state }) catch state;
}

pub const Search = struct {
    io: std.Io,
    generation: u64 = 0,
    query_job: ?*SearchJob = null,
    pending_search: ?PendingSearch = null,
    search_operation: u64 = 0,
    shown_search: ?*SearchJob = null,
    last_search_mode: ?loop.SearchMode = null,
    search_failure: ?anyerror = null,

    const PendingSearch = struct { query: [loop.max_query]u8, length: usize, mode: loop.SearchMode };

    fn deinit(self: *Search) void {
        self.reset(self.generation);
        if (self.query_job) |job| job.destroy();
    }

    pub fn reset(self: *Search, generation: u64) void {
        self.generation = generation;
        self.cancelSearch();
        if (self.shown_search) |result| result.destroy();
        self.shown_search = null;
        self.last_search_mode = null;
        self.search_failure = null;
    }

    pub fn search(self: *Search, root: []const u8, query: []const u8, mode: loop.SearchMode) void {
        self.search_failure = null;
        self.last_search_mode = mode;
        self.cancelSearch();
        if (!loop.validQuery(query)) {
            self.search_failure = error.InvalidQuery;
            return;
        }
        if (self.query_job != null) {
            var pending: PendingSearch = .{ .query = undefined, .length = query.len, .mode = mode };
            @memcpy(pending.query[0..query.len], query);
            self.pending_search = pending;
            return;
        }
        self.startSearch(root, query, mode);
    }

    fn startSearch(self: *Search, root: []const u8, query: []const u8, mode: loop.SearchMode) void {
        self.search_operation +%= 1;
        self.query_job = SearchJob.spawn(self.io, self.generation, self.search_operation, root, query, mode) catch |err| {
            self.search_failure = err;
            return;
        };
    }

    pub fn cancelSearch(self: *Search) void {
        self.pending_search = null;
        if (self.query_job) |job| _ = job.cancel.cancel();
    }

    pub fn invalidateSearch(self: *Search) void {
        if (self.query_job == null and self.shown_search == null) return;
        self.cancelSearch();
        if (self.shown_search) |result| result.destroy();
        self.shown_search = null;
        self.search_failure = error.WorkspaceChanged;
    }

    fn tick(self: *Search, root: ?[]const u8) void {
        if (self.query_job) |job| {
            if (job.done.load(.acquire)) {
                self.query_job = null;
                if (job.generation != self.generation or job.operation != self.search_operation or self.pending_search != null) {
                    job.destroy();
                } else if (job.cancel.token().isCancelled()) {
                    if (self.search_failure == null) self.search_failure = error.Cancelled;
                    job.destroy();
                } else if (job.result) |_| {
                    if (self.shown_search) |previous| previous.destroy();
                    self.shown_search = job;
                } else |err| {
                    self.search_failure = err;
                    job.destroy();
                }
            }
        }
        if (self.query_job == null) {
            if (self.pending_search) |pending| {
                self.pending_search = null;
                if (root) |folder| self.startSearch(folder, pending.query[0..pending.length], pending.mode);
            }
        }
    }

    pub fn searchResults(self: *const Search, arena: std.mem.Allocator) []const loop.Location {
        if (self.search_failure != null) return &.{};
        if (self.query_job) |job| {
            if (job.operation != self.search_operation or job.generation != self.generation or job.cancel.token().isCancelled()) return &.{};
            return job.snapshot(arena);
        }
        return if (self.shown_search) |job| if (job.result) |result| result.locations else |_| &.{} else &.{};
    }

    pub fn searchStatus(self: *const Search) []const u8 {
        if (self.query_job) |job| return if (job.mode == .filenames) "Searching filenames…" else "Searching saved files…";
        if (self.search_failure) |err| return switch (err) {
            error.Cancelled => "Search cancelled",
            error.WorkspaceChanged => "Workspace changed. Run the search again.",
            error.InvalidQuery => "Enter a nonempty UTF-8 search on one line.",
            error.InvalidSearchExclusions => "Check .zigide-search-ignore for valid workspace-relative paths.",
            else => "Unable to search the workspace.",
        };
        const job = self.shown_search orelse return "Search saved workspace files.";
        const result = job.result catch unreachable;
        if (result.incomplete) return "Partial results. Some entries were skipped or a limit was reached.";
        return if (result.locations.len == 0) "No matches" else "Search complete";
    }
};

const SearchJob = struct {
    arena: std.heap.ArenaAllocator,
    io: std.Io,
    root: []const u8,
    query: []const u8,
    mode: loop.SearchMode,
    generation: u64,
    operation: u64,
    cancel: foundation.cancellation.Source = .{},
    done: std.atomic.Value(bool) = .init(false),
    result: anyerror!loop.SearchResult = error.SearchNotStarted,
    thread: std.Thread,
    progress_lock: std.Io.Mutex = .init,
    progress: [loop.max_results]loop.Location = undefined,
    progress_len: usize = 0,

    fn spawn(io: std.Io, generation: u64, operation: u64, root: []const u8, query: []const u8, mode: loop.SearchMode) !*SearchJob {
        if (!loop.validQuery(query)) return error.InvalidQuery;
        const allocator = std.heap.page_allocator;
        const self = try allocator.create(SearchJob);
        errdefer allocator.destroy(self);
        self.* = .{ .arena = .init(allocator), .io = io, .generation = generation, .operation = operation, .root = undefined, .query = undefined, .mode = mode, .thread = undefined };
        errdefer self.arena.deinit();
        self.root = try self.arena.allocator().dupe(u8, root);
        self.query = try self.arena.allocator().dupe(u8, query);
        self.thread = try std.Thread.spawn(.{}, run, .{self});
        return self;
    }

    fn run(self: *SearchJob) void {
        self.result = self.runSearch();
        self.done.store(true, .release);
    }

    fn runSearch(self: *SearchJob) !loop.SearchResult {
        var files: adapters.LocalFiles = .{ .io = self.io, .max_bytes = 256 * 1024 };
        var tree: adapters.LocalTree = .{ .io = self.io, .files = &files };
        const port = tree.port();
        const scratch = std.heap.page_allocator;
        const rules = if (port.read(port.context, scratch, self.root, ".zigide-search-ignore")) |data| data else |err| invalid: {
            if (err != error.FileNotFound) return error.InvalidSearchExclusions;
            break :invalid null;
        };
        defer if (rules) |data| scratch.free(data.bytes);
        return loop.searchWithOptions(self.arena.allocator(), port, self.root, self.query, self.mode, self.cancel.token(), .{
            .exclusions = if (rules) |data| data.bytes else "",
            .progress = .{ .context = self, .publish = publish },
        });
    }

    fn publish(raw: *anyopaque, entries: []const loop.Location) void {
        const self: *SearchJob = @ptrCast(@alignCast(raw));
        self.progress_lock.lockUncancelable(self.io);
        defer self.progress_lock.unlock(self.io);
        @memcpy(self.progress[0..entries.len], entries);
        self.progress_len = entries.len;
    }

    fn snapshot(self: *SearchJob, arena: std.mem.Allocator) []const loop.Location {
        if (!self.progress_lock.tryLock()) return &.{};
        const results = arena.dupe(loop.Location, self.progress[0..self.progress_len]) catch {
            self.progress_lock.unlock(self.io);
            return &.{};
        };
        self.progress_lock.unlock(self.io);
        loop.sortLocations(results);
        return results;
    }

    fn destroy(self: *SearchJob) void {
        _ = self.cancel.cancel();
        self.thread.join();
        self.arena.deinit();
        std.heap.page_allocator.destroy(self);
    }
};
