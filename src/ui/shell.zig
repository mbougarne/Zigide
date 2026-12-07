const std = @import("std");
const ports = @import("ports");
pub const ZigTask = ports.ZigTask;

pub const Region = enum { explorer, editor, panel, inspector, status };
pub const minimum_width = 640;
pub const minimum_height = 400;
pub const inspector_breakpoint = 1180;
const overscan = 3;

pub const VisibleLines = struct {
    first: usize,
    count: usize,
};

pub fn visibleLines(total: usize, scroll_y: f32, height: f32, line_height: f32) VisibleLines {
    if (total == 0 or height <= 0 or line_height <= 0) return .{ .first = 0, .count = 0 };
    const extent = @as(f64, @floatFromInt(total)) * line_height;
    const start = std.math.clamp(@as(f64, scroll_y), 0, @max(0, extent - height));
    const first = @as(usize, @intFromFloat(@floor(start / line_height))) -| overscan;
    const end_float = @ceil((start + height) / line_height);
    const end = if (end_float >= @as(f64, @floatFromInt(total))) total else @as(usize, @intFromFloat(end_float));
    return .{ .first = first, .count = @min(total, end +| overscan) - first };
}

pub const Rect = struct { x: f32 = 0, y: f32 = 0, w: f32, h: f32 };

pub const FindMatch = struct { start: usize, end: usize, number: usize };
pub const FindResults = struct {
    count: usize = 0,
    current: ?FindMatch = null,
    previous: ?FindMatch = null,
    next: ?FindMatch = null,
};

/// Return non-overlapping literal matches in the same byte coordinates as the editor.
pub fn findInDocument(bytes: []const u8, query: []const u8, anchor: usize, caret: usize) FindResults {
    if (query.len == 0) return .{};
    const start = @min(anchor, caret);
    const end = @max(anchor, caret);
    var results: FindResults = .{};
    var first: ?FindMatch = null;
    var last: ?FindMatch = null;
    var offset: usize = 0;
    while (std.mem.indexOfPos(u8, bytes, offset, query)) |position| {
        results.count += 1;
        const match: FindMatch = .{ .start = position, .end = position + query.len, .number = results.count };
        if (first == null) first = match;
        last = match;
        if (match.start == start and match.end == end) results.current = match;
        if (match.end <= start) results.previous = match;
        if (results.next == null and match.start >= end) results.next = match;
        offset = match.end;
    }
    if (results.previous == null) results.previous = last;
    if (results.next == null) results.next = first;
    return results;
}

test "document find returns Arabic byte ranges, recognizes reversed selections, and wraps" {
    const contents = "مرحبا Zig\nمرحبا";
    const query = "مرحبا";
    const start = findInDocument(contents, query, 0, 0);
    const first = start.next.?;
    const last = start.previous.?;
    try std.testing.expectEqual(@as(usize, 2), start.count);
    try std.testing.expectEqualStrings(query, contents[first.start..first.end]);
    try std.testing.expectEqualStrings(query, contents[last.start..last.end]);
    const selected = findInDocument(contents, query, last.end, last.start);
    try std.testing.expectEqual(last, selected.current.?);
    try std.testing.expectEqual(first, selected.next.?);
    try std.testing.expectEqual(first, selected.previous.?);
    try std.testing.expectEqual(FindResults{}, findInDocument(contents, "", 0, 0));
    try std.testing.expectEqual(FindResults{}, findInDocument(contents, "missing", 0, 0));
}

pub const Layout = struct {
    title: Rect,
    rail: Rect,
    explorer: Rect,
    editor: Rect,
    panel: ?Rect,
    inspector: ?Rect,
    status: Rect,

    pub fn compute(width: f32, height: f32, panel_visible: bool) Layout {
        return computeWithPanel(width, height, panel_visible, 146);
    }

    pub fn computeWithPanel(width: f32, height: f32, panel_visible: bool, panel_height: f32) Layout {
        return computeWorkbench(width, height, .{ .panel_visible = panel_visible, .panel_height = panel_height });
    }

    pub const Views = struct {
        explorer_visible: bool = true,
        panel_visible: bool = true,
        panel_height: f32 = 248,
        panel_maximized: bool = false,
        inspector_visible: bool = false,
    };

    pub fn computeWorkbench(width: f32, height: f32, views: Views) Layout {
        const w = @max(0, width);
        const h = @max(0, height);
        const title = @min(h, 44);
        const status = @min(h - title, 26);
        const content = h - title - status;
        const rail = @min(w, 48);
        const sidebar = if (views.explorer_visible) @min(w - rail, std.math.clamp(w * 0.25, 144, 264)) else 0;
        const center = rail + sidebar;
        const inspector_width = if (views.inspector_visible) @min(w, 280) else 0;
        const docked = w >= inspector_breakpoint;
        const editor_width = w - center - if (docked) inspector_width else 0;
        const fraction: f32 = if (views.panel_height > 146) 0.42 else 1.0 / 3.0;
        const output = if (!views.panel_visible) 0 else if (views.panel_maximized)
            @max(0, content - 34)
        else
            @min(content * fraction, views.panel_height);
        return .{
            .title = .{ .w = w, .h = title },
            .rail = .{ .y = title, .w = rail, .h = content },
            .explorer = .{ .x = rail, .y = title, .w = sidebar, .h = content },
            .editor = .{ .x = center, .y = title, .w = editor_width, .h = content - output },
            .panel = if (views.panel_visible) .{ .x = center, .y = title + content - output, .w = editor_width, .h = output } else null,
            .inspector = if (inspector_width > 0) .{ .x = w - inspector_width, .y = title, .w = inspector_width, .h = content } else null,
            .status = .{ .y = title + content, .w = w, .h = status },
        };
    }
};

pub const Focus = struct {
    region: Region = .editor,
    panel_visible: bool = true,
    explorer_visible: bool = true,
    inspector_visible: bool = false,

    pub fn advance(self: *Focus, backwards: bool) void {
        const count = std.enums.values(Region).len;
        var index: usize = @intFromEnum(self.region);
        const step = if (backwards) count - 1 else 1;
        while (true) {
            index = (index + step) % count;
            const next: Region = @enumFromInt(index);
            if (switch (next) {
                .panel => self.panel_visible,
                .explorer => self.explorer_visible,
                .inspector => self.inspector_visible,
                .editor, .status => true,
            }) {
                self.region = next;
                return;
            }
        }
    }

    pub fn toggleExplorer(self: *Focus) void {
        self.explorer_visible = !self.explorer_visible;
        if (!self.explorer_visible and self.region == .explorer) self.region = .editor;
    }

    pub fn toggleInspector(self: *Focus) void {
        self.inspector_visible = !self.inspector_visible;
        if (self.inspector_visible) self.region = .inspector else if (self.region == .inspector) self.region = .editor;
    }

    pub fn togglePanel(self: *Focus) void {
        self.panel_visible = !self.panel_visible;
        if (!self.panel_visible and self.region == .panel) self.region = .editor;
    }
};

/// FIFO scheduler with bounded admission. Producers borrow task contexts through
/// completion or discard. The application thread owns drain and invalidation.
pub const Queue = struct {
    const capacity = 64;
    const Entry = struct { task: ports.Task, revision: u64 };

    io: std.Io,
    mutex: std.Io.Mutex = .init,
    entries: [capacity]Entry = undefined,
    count: usize = 0,
    revision: u64 = 0,
    closed: bool = false,

    pub fn port(self: *Queue) ports.Scheduler {
        return .{ .context = self, .post = post };
    }

    fn post(raw: *anyopaque, task: ports.Task) ports.Error!void {
        const self: *Queue = @ptrCast(@alignCast(raw));
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        try task.cancellation.check();
        if (self.closed) return error.Unavailable;
        if (self.count == capacity) return error.Busy;
        self.entries[self.count] = .{ .task = task, .revision = self.revision };
        self.count += 1;
    }

    /// A callback may trigger next-frame work or invalidate later callbacks.
    pub fn drain(self: *Queue) void {
        var current: [capacity]Entry = undefined;
        self.mutex.lockUncancelable(self.io);
        const length = self.count;
        @memcpy(current[0..length], self.entries[0..length]);
        self.count = 0;
        self.mutex.unlock(self.io);
        for (current[0..length]) |entry| {
            if (entry.revision != self.revision or self.closed) break;
            if (!entry.task.cancellation.isCancelled()) entry.task.run(entry.task.context);
        }
    }

    pub fn invalidate(self: *Queue) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.revision +%= 1;
        self.count = 0;
    }

    pub fn close(self: *Queue) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.closed = true;
        self.count = 0;
    }
};

test "shell regions partition the viewport at narrow and wide scales" {
    for ([_][2]f32{ .{ 0, 0 }, .{ 640, 400 }, .{ 850, 700 }, .{ 2200, 1520 } }) |size| {
        const layout = Layout.compute(size[0], size[1], true);
        try std.testing.expectEqual(layout.title.h, layout.rail.y);
        try std.testing.expectEqual(layout.title.h, layout.explorer.y);
        try std.testing.expectEqual(layout.title.h, layout.editor.y);
        try std.testing.expectEqual(layout.rail.w, layout.explorer.x);
        try std.testing.expectEqual(layout.explorer.x + layout.explorer.w, layout.editor.x);
        try std.testing.expectEqual(layout.editor.y + layout.editor.h, layout.panel.?.y);
        try std.testing.expectEqual(layout.editor.x, layout.panel.?.x);
        try std.testing.expectEqual(layout.panel.?.y + layout.panel.?.h, layout.status.y);
        try std.testing.expectEqual(size[0], layout.editor.x + layout.editor.w);
        try std.testing.expectEqual(size[1], layout.status.y + layout.status.h);
        const expanded = Layout.compute(size[0], size[1], false);
        try std.testing.expectEqual(layout.explorer, expanded.explorer);
        try std.testing.expectEqual(layout.status, expanded.status);
        try std.testing.expectEqual(layout.status.y, expanded.editor.y + expanded.editor.h);
    }
}

test "focus cycles both ways and restores the editor when output is hidden" {
    var focus: Focus = .{};
    focus.advance(false);
    try std.testing.expectEqual(.panel, focus.region);
    focus.togglePanel();
    try std.testing.expectEqual(.editor, focus.region);
    focus.advance(false);
    try std.testing.expectEqual(.status, focus.region);
    focus.advance(true);
    try std.testing.expectEqual(.editor, focus.region);
    focus.advance(true);
    try std.testing.expectEqual(.explorer, focus.region);
    focus.toggleExplorer();
    try std.testing.expectEqual(.editor, focus.region);
    focus.advance(true);
    try std.testing.expectEqual(.status, focus.region);
}

test "maximized tools leave editor tabs and occupy the hidden sidebar's width" {
    const layout = Layout.computeWorkbench(1060, 690, .{ .explorer_visible = false, .panel_maximized = true });
    const panel = layout.panel.?;
    try std.testing.expectEqual(@as(f32, 0), layout.explorer.w);
    try std.testing.expectEqual(layout.rail.w, panel.x);
    try std.testing.expectEqual(@as(f32, 34), layout.editor.h);
    try std.testing.expectEqual(layout.editor.y + layout.editor.h, panel.y);
    try std.testing.expectEqual(layout.status.y, panel.y + panel.h);
}

test "the Inspector docks on wide windows and overlays a compact editor" {
    const docked = Layout.computeWorkbench(1400, 800, .{ .inspector_visible = true });
    const drawer = Layout.computeWorkbench(1060, 690, .{ .inspector_visible = true });
    try std.testing.expectEqual(docked.inspector.?.x, docked.editor.x + docked.editor.w);
    try std.testing.expectEqual(docked.status.y, docked.inspector.?.y + docked.inspector.?.h);
    try std.testing.expectEqual(@as(f32, 1060), drawer.editor.x + drawer.editor.w);
    try std.testing.expectEqual(@as(f32, 1060), drawer.inspector.?.x + drawer.inspector.?.w);
    var focus: Focus = .{ .region = .panel };
    focus.toggleInspector();
    try std.testing.expectEqual(.inspector, focus.region);
    focus.advance(false);
    try std.testing.expectEqual(.status, focus.region);
    focus.advance(true);
    try std.testing.expectEqual(.inspector, focus.region);
    focus.toggleInspector();
    try std.testing.expectEqual(.editor, focus.region);
}

test "viewport window is independent of document size and clamps to either edge" {
    try std.testing.expectEqual(VisibleLines{ .first = 0, .count = 8 }, visibleLines(100_000, -12, 100, 20));
    try std.testing.expectEqual(VisibleLines{ .first = 4997, .count = 12 }, visibleLines(100_000, 100_010, 100, 20));
    try std.testing.expectEqual(VisibleLines{ .first = 99_992, .count = 8 }, visibleLines(100_000, 2_000_000, 100, 20));
    try std.testing.expectEqual(VisibleLines{ .first = 0, .count = 1 }, visibleLines(1, 80, 100, 20));
}

test "workers post to the application thread and closed or invalidated work is skipped" {
    const Probe = struct {
        queue: *Queue,
        calls: usize = 0,
        cancelled: @FieldType(ports.Task, "cancellation"),
        failed: bool = false,

        fn producer(self: *@This()) void {
            const sink = self.queue.port();
            sink.post(sink.context, self.task()) catch {
                self.failed = true;
            };
        }

        fn task(self: *@This()) ports.Task {
            return .{ .context = self, .run = ran, .cancellation = self.cancelled };
        }

        fn ran(raw: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            self.calls += 1;
        }
    };
    var queue: Queue = .{ .io = std.testing.io };
    var cancellation: std.meta.Child(@FieldType(@FieldType(ports.Task, "cancellation"), "source")) = .{};
    var probe: Probe = .{ .queue = &queue, .cancelled = cancellation.token() };
    const thread = try std.Thread.spawn(.{}, Probe.producer, .{&probe});
    thread.join();
    try std.testing.expect(!probe.failed);
    try std.testing.expectEqual(@as(usize, 0), probe.calls);
    queue.drain();
    try std.testing.expectEqual(@as(usize, 1), probe.calls);
    probe.producer();
    queue.invalidate();
    queue.drain();
    try std.testing.expectEqual(@as(usize, 1), probe.calls);
    probe.producer();
    _ = cancellation.cancel();
    queue.drain();
    try std.testing.expectEqual(@as(usize, 1), probe.calls);
    queue.close();
}
