//! FSEvents is an invalidation hint, never an authority for file identity.
//! The dispatch callback coalesces flags; all reconciliation runs in Zigide's frame.
const std = @import("std");

const Ref = *const anyopaque;
const Stream = *opaque {};
const Queue = *opaque {};
const Context = extern struct {
    version: c_long = 0,
    info: ?*anyopaque,
    retain: ?*const anyopaque = null,
    release: ?*const anyopaque = null,
    description: ?*const anyopaque = null,
};
const Callback = *const fn (*const anyopaque, ?*anyopaque, usize, *const anyopaque, [*]const u32, [*]const u64) callconv(.c) void;

extern fn CFStringCreateWithBytes(?Ref, [*]const u8, c_long, u32, u8) ?Ref;
extern fn CFArrayCreate(?Ref, [*]const Ref, c_long, ?Ref) ?Ref;
// Borrowed by address as the Core Foundation callback table.
extern var kCFTypeArrayCallBacks: u8;
extern fn CFRelease(Ref) void;
extern fn FSEventStreamCreate(?Ref, Callback, *Context, Ref, u64, f64, u32) ?Stream;
extern fn FSEventStreamSetDispatchQueue(Stream, Queue) void;
extern fn FSEventStreamStart(Stream) u8;
extern fn FSEventStreamStop(Stream) void;
extern fn FSEventStreamInvalidate(Stream) void;
extern fn FSEventStreamRelease(Stream) void;
extern fn dispatch_queue_create([*:0]const u8, ?*const anyopaque) ?Queue;
extern fn dispatch_sync_f(Queue, ?*anyopaque, *const fn (?*anyopaque) callconv(.c) void) void;
extern fn dispatch_release(Queue) void;

const watch_root = 0x00000004;
const file_events = 0x00000010;
const loss_mask = 0x0000000f; // MustScanSubDirs, dropped events, or event ID wrap
const root_mask = 0x00000020 | 0x00000080; // RootChanged or Unmount
const tree_mask = 0x00000100 | 0x00000200 | 0x00000800; // Create, remove, rename
const content_mask = 0x00000400 | 0x00001000 | 0x00002000 | 0x00004000 | 0x00008000;
const max_batch = 1024;

pub const Changes = packed struct(u8) {
    tree: bool = false,
    contents: bool = false,
    rescan: bool = false,
    root_changed: bool = false,
    padding: u4 = 0,

    pub fn empty(self: Changes) bool {
        return @as(u8, @bitCast(self)) == 0;
    }
};

pub const Watch = struct {
    allocator: std.mem.Allocator,
    root: []const u8 = "",
    stream: ?Stream = null,
    queue: ?Queue = null,
    pending: std.atomic.Value(u8) = .init(0),

    /// Keep at a stable address for the lifetime of the stream.
    pub fn start(self: *Watch, root: []const u8) !void {
        self.stop();
        if (!std.fs.path.isAbsolute(root) or !std.unicode.utf8ValidateSlice(root)) return error.InvalidWatchRoot;
        const owned = try self.allocator.dupe(u8, root);
        errdefer self.allocator.free(owned);
        const path = CFStringCreateWithBytes(null, root.ptr, @intCast(root.len), 0x08000100, 0) orelse return error.WatchPathUnavailable;
        defer CFRelease(path);
        const paths = CFArrayCreate(null, &.{path}, 1, &kCFTypeArrayCallBacks) orelse return error.WatchPathUnavailable;
        defer CFRelease(paths);
        const queue = dispatch_queue_create("org.zigide.workspace-watch", null) orelse return error.WatchQueueUnavailable;
        errdefer dispatch_release(queue);
        var context: Context = .{ .info = self };
        const stream = FSEventStreamCreate(null, received, &context, paths, std.math.maxInt(u64), 0.12, watch_root | file_events) orelse return error.WatchStreamUnavailable;
        errdefer {
            FSEventStreamInvalidate(stream);
            dispatch_sync_f(queue, null, drained);
            FSEventStreamRelease(stream);
            self.root = "";
        }
        self.root = owned;
        FSEventStreamSetDispatchQueue(stream, queue);
        if (FSEventStreamStart(stream) == 0) return error.WatchStartFailed;
        self.stream = stream;
        self.queue = queue;
    }

    pub fn stop(self: *Watch) void {
        if (self.stream) |stream| {
            const queue = self.queue.?;
            FSEventStreamStop(stream);
            FSEventStreamInvalidate(stream);
            dispatch_sync_f(queue, null, drained);
            FSEventStreamRelease(stream);
            dispatch_release(queue);
            self.allocator.free(self.root);
        }
        self.root = "";
        self.stream = null;
        self.queue = null;
        self.pending.store(0, .release);
    }

    pub fn take(self: *Watch) Changes {
        return @bitCast(self.pending.swap(0, .acq_rel));
    }

    fn drained(_: ?*anyopaque) callconv(.c) void {}

    fn received(_: *const anyopaque, raw: ?*anyopaque, count: usize, paths_raw: *const anyopaque, flags: [*]const u32, _: [*]const u64) callconv(.c) void {
        const self: *Watch = @ptrCast(@alignCast(raw orelse return));
        const paths: [*]const [*:0]const u8 = @ptrCast(@alignCast(paths_raw));
        var combined: u8 = 0;
        for (0..@min(max_batch, count)) |index| {
            combined |= @bitCast(impact(self.root, std.mem.span(paths[index]), flags[index]));
        }
        if (count > max_batch) combined |= @bitCast(@as(Changes, .{ .tree = true, .contents = true, .rescan = true }));
        if (combined != 0) _ = self.pending.fetchOr(combined, .release);
    }
};

fn impact(root: []const u8, path: []const u8, flags: u32) Changes {
    if (flags & root_mask != 0) return .{ .root_changed = true, .rescan = true, .tree = true, .contents = true };
    if (flags & loss_mask != 0) return .{ .rescan = true, .tree = true, .contents = true };
    if (!std.mem.startsWith(u8, path, root)) return .{};
    const remaining = path[root.len..];
    if (root.len != 1 and remaining.len != 0 and remaining[0] != '/') return .{};
    var parts = std.mem.tokenizeScalar(u8, remaining, '/');
    while (parts.next()) |part| {
        if (std.mem.eql(u8, part, ".git") or std.mem.eql(u8, part, ".zig-cache") or std.mem.eql(u8, part, "zig-out")) return .{};
    }
    const tree = flags & tree_mask != 0;
    return .{ .tree = tree, .contents = tree or flags & content_mask != 0 };
}

test "flags distinguish structural changes, content, dropped events and root movement" {
    try std.testing.expect(impact("/work", "/work/نص.zig", 0x100).tree);
    try std.testing.expect(impact("/work", "/work/نص.zig", 0x1000).contents);
    try std.testing.expect(!impact("/work", "/work/نص.zig", 0x1000).tree);
    try std.testing.expect(impact("/work", "/work/.zig-cache/scratch", 0x100).empty());
    try std.testing.expect(impact("/work", "/workspace/other", 0x100).empty());
    try std.testing.expect(impact("/work", "/work", 0x2).rescan);
    try std.testing.expect(impact("/work", "/work", 0x20).root_changed);
}

test "the macOS stream delivers actual creation, rename and removal" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root = buffer[0..try tmp.dir.realPath(io, &buffer)];
    var watcher: Watch = .{ .allocator = std.testing.allocator };
    try watcher.start(root);
    defer watcher.stop();
    var started = std.Io.Clock.awake.now(io).nanoseconds;
    try tmp.dir.writeFile(io, .{ .sub_path = "نص.zig", .data = "const number = 1;\n" });
    try waitForTree(&watcher, io);
    previewTiming(io, "watch_create_delivery", started);
    started = std.Io.Clock.awake.now(io).nanoseconds;
    try std.Io.Dir.rename(tmp.dir, "نص.zig", tmp.dir, "مرحبًا.zig", io);
    try waitForTree(&watcher, io);
    previewTiming(io, "watch_rename_delivery", started);
    started = std.Io.Clock.awake.now(io).nanoseconds;
    try tmp.dir.deleteFile(io, "مرحبًا.zig");
    try waitForTree(&watcher, io);
    previewTiming(io, "watch_delete_delivery", started);
    watcher.stop();
    try std.testing.expect(watcher.take().empty());
}

fn previewTiming(io: std.Io, name: []const u8, started: i96) void {
    if (@import("task_test_options").preview_timings)
        std.debug.print("preview,{s},0,{d},0\n", .{ name, std.Io.Clock.awake.now(io).nanoseconds - started });
}

fn waitForTree(watcher: *Watch, io: std.Io) !void {
    const deadline = std.Io.Clock.awake.now(io).nanoseconds + 4 * std.time.ns_per_s;
    while (std.Io.Clock.awake.now(io).nanoseconds < deadline) {
        if (watcher.take().tree) return;
        try std.Io.sleep(io, .fromMilliseconds(30), .awake);
    }
    return error.NoFilesystemEvent;
}
