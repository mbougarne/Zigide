//! Owns native work-loop requests and admits results only for their originating
//! workspace. Search runs off-thread and the host polls the build process.
const std = @import("std");
const foundation = @import("foundation");
const application = @import("application");
const adapters = @import("adapters");

const loop = application.work_loop;

pub const Workbench = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    environment: *const std.process.Environ.Map,
    generation: u64 = 0,
    query_job: ?*SearchJob = null,
    shown_search: ?*SearchJob = null,
    last_search_mode: ?loop.SearchMode = null,
    search_failure: ?anyerror = null,
    build: adapters.LocalBuild.Build,
    build_generation: ?u64 = null,
    build_started_at: i96 = 0,
    executable: ?[]u8 = null,
    trusted: ?u64 = null,
    approval: bool = false,
    build_failure: ?anyerror = null,
    diagnostics: std.heap.ArenaAllocator,
    problems: []const loop.Location = &.{},

    pub fn init(allocator: std.mem.Allocator, io: std.Io, environment: *const std.process.Environ.Map) Workbench {
        return .{
            .allocator = allocator,
            .io = io,
            .environment = environment,
            .build = .{ .io = io },
            .diagnostics = .init(allocator),
        };
    }

    pub fn deinit(self: *Workbench) void {
        self.reset(self.generation);
        if (self.query_job) |job| job.destroy();
        self.build.deinit();
        if (self.executable) |exe| self.allocator.free(exe);
        self.diagnostics.deinit();
    }

    pub fn reset(self: *Workbench, generation: u64) void {
        self.generation = generation;
        self.cancelSearch();
        if (self.shown_search) |result| result.destroy();
        self.shown_search = null;
        self.last_search_mode = null;
        self.search_failure = null;
        self.build.cancel();
        self.build_generation = null;
        self.build_failure = null;
        self.approval = false;
        self.trusted = null;
        self.problems = &.{};
        _ = self.diagnostics.reset(.free_all);
    }

    pub fn search(self: *Workbench, root: []const u8, query: []const u8, mode: loop.SearchMode) void {
        self.search_failure = null;
        if (self.query_job != null) return;
        self.last_search_mode = mode;
        self.query_job = SearchJob.spawn(self.io, self.generation, root, query, mode) catch |err| {
            self.search_failure = err;
            return;
        };
    }

    pub fn cancelSearch(self: *Workbench) void {
        if (self.query_job) |job| _ = job.cancel.cancel();
    }

    pub fn beginBuild(self: *Workbench, root: []const u8) void {
        self.build_failure = null;
        if (self.build.child != null) return;
        if (self.executable == null) {
            self.executable = adapters.LocalBuild.findZig(self.allocator, self.io, self.environment) catch |err| {
                self.build_failure = err;
                return;
            };
        }
        if (loop.relativePath(root, self.executable.?) != null) {
            self.build_failure = error.ExecutableInsideWorkspace;
            return;
        }
        if (self.trusted == self.generation) self.startBuild(root) else self.approval = true;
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
        self.build_started_at = std.Io.Clock.real.now(self.io).nanoseconds;
        self.build.start(self.allocator, self.executable.?, root, self.environment) catch |err| {
            self.build_failure = err;
            return;
        };
        self.build_generation = self.generation;
    }

    pub fn tick(self: *Workbench, tree: *adapters.LocalTree, root: ?[]const u8) void {
        if (self.query_job) |job| {
            if (job.done.load(.acquire)) {
                self.query_job = null;
                if (job.generation != self.generation) {
                    job.destroy();
                } else if (job.cancel.token().isCancelled()) {
                    self.search_failure = error.Cancelled;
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
        const previous = self.build.state;
        self.build.tick();
        if (self.build_generation == self.generation and previous != .finished and self.build.state == .finished) {
            self.problems = &.{};
            _ = self.diagnostics.reset(.free_all);
            self.problems = self.collect(tree, root orelse return) catch |err| result: {
                self.build_failure = err;
                break :result &.{};
            };
        }
    }

    fn collect(self: *Workbench, tree: *adapters.LocalTree, root: []const u8) ![]const loop.Location {
        const a = self.diagnostics.allocator();
        var problems: std.ArrayList(loop.Location) = .empty;
        for ([_][]const u8{ self.build.stderr.slice(), self.build.stdout.slice() }) |stream| {
            var lines = std.mem.splitScalar(u8, stream, '\n');
            while (lines.next()) |line| {
                if (problems.items.len == loop.max_results) return problems.items;
                var entry = loop.diagnostic(root, line) orelse continue;
                entry.stamp = tree.stamp(root, entry.path) catch null;
                if (entry.stamp) |stamp| {
                    if (stamp.mtime > self.build_started_at or stamp.ctime > self.build_started_at) entry.stamp = null;
                }
                entry.path = try a.dupe(u8, entry.path);
                entry.preview = try a.dupe(u8, entry.preview);
                try problems.append(a, entry);
            }
        }
        return problems.items;
    }

    pub fn searchResults(self: *const Workbench) []const loop.Location {
        if (self.query_job != null or self.search_failure != null) return &.{};
        return if (self.shown_search) |job| if (job.result) |result| result.locations else |_| &.{} else &.{};
    }

    pub fn searchStatus(self: *const Workbench) []const u8 {
        if (self.query_job) |job| return if (job.mode == .filenames) "Searching filenames…" else "Searching saved files…";
        if (self.search_failure) |err| return switch (err) {
            error.Cancelled => "Search cancelled",
            error.InvalidQuery => "Enter a nonempty UTF-8 search on one line.",
            else => "Unable to search the workspace.",
        };
        const job = self.shown_search orelse return "Search saved workspace files.";
        const result = job.result catch unreachable;
        if (result.incomplete) return "Partial results. Some entries were skipped or a limit was reached.";
        return if (result.locations.len == 0) "No matches" else "Search complete";
    }

    pub fn buildStatus(self: *const Workbench, a: std.mem.Allocator) []const u8 {
        if (self.build_failure) |err| return switch (err) {
            error.ZigNotFound => "Zig executable not found.",
            error.ExecutableInsideWorkspace => "Use a Zig executable installed outside the workspace.",
            error.FileNotFound, error.NoBuildFile => "The workspace needs a regular build.zig file.",
            error.AccessDenied, error.PermissionDenied => "Permission denied while starting the Zig build.",
            else => "Unable to start or collect the Zig build.",
        };
        if (self.build_generation != self.generation) return "No build run";
        return switch (self.build.state) {
            .idle => "No build run",
            .running => "Building saved files…",
            .stopping => "Stopping build…",
            .finished => switch (self.build.completion orelse unreachable) {
                .exited => |code| if (code == 0) "Build succeeded" else std.fmt.allocPrint(a, "Build failed (exit {d})", .{code}) catch "Build failed",
                .signal => |code| std.fmt.allocPrint(a, "Build stopped (signal {d})", .{code}) catch "Build stopped",
                .cancelled => "Build cancelled",
                .timed_out => "Build timed out",
                .failed => "Could not complete the build process.",
            },
        };
    }
};

const SearchJob = struct {
    arena: std.heap.ArenaAllocator,
    io: std.Io,
    root: []const u8,
    query: []const u8,
    mode: loop.SearchMode,
    generation: u64,
    cancel: foundation.cancellation.Source = .{},
    done: std.atomic.Value(bool) = .init(false),
    result: anyerror!loop.SearchResult = error.SearchNotStarted,
    thread: std.Thread,

    fn spawn(io: std.Io, generation: u64, root: []const u8, query: []const u8, mode: loop.SearchMode) !*SearchJob {
        if (!loop.validQuery(query)) return error.InvalidQuery;
        const allocator = std.heap.page_allocator;
        const self = try allocator.create(SearchJob);
        errdefer allocator.destroy(self);
        self.* = .{ .arena = .init(allocator), .io = io, .generation = generation, .root = undefined, .query = undefined, .mode = mode, .thread = undefined };
        errdefer self.arena.deinit();
        self.root = try self.arena.allocator().dupe(u8, root);
        self.query = try self.arena.allocator().dupe(u8, query);
        self.thread = try std.Thread.spawn(.{}, run, .{self});
        return self;
    }

    fn run(self: *SearchJob) void {
        var files: adapters.LocalFiles = .{ .io = self.io, .max_bytes = 256 * 1024 };
        var tree: adapters.LocalTree = .{ .io = self.io, .files = &files };
        self.result = loop.search(self.arena.allocator(), tree.port(), self.root, self.query, self.mode, self.cancel.token());
        self.done.store(true, .release);
    }

    fn destroy(self: *SearchJob) void {
        _ = self.cancel.cancel();
        self.thread.join();
        self.arena.deinit();
        std.heap.page_allocator.destroy(self);
    }
};
