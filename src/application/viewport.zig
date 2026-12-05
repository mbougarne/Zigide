const std = @import("std");
const workspace = @import("workspace");

pub const max_lines = 1024;
pub const max_line_bytes = 2048;

pub const Line = struct {
    text: []const u8,
    clipped: bool,
    start: usize,
    end: usize,
};

/// A frame-owned view of a single document version. The supplied arena owns
/// the row array and copied text, which remain valid after later edits.
pub const Snapshot = struct {
    version: u64,
    first: usize,
    lines: []const Line,
};

pub fn capture(arena: std.mem.Allocator, view: workspace.lifecycle.View, first_line: usize, count: usize) !Snapshot {
    return captureColumns(arena, view, first_line, count, 0);
}

pub fn captureColumns(arena: std.mem.Allocator, view: workspace.lifecycle.View, first_line: usize, count: usize, column: usize) !Snapshot {
    const model = view.model;
    const first = @min(first_line, model.lineCount());
    const length = @min(count, max_lines, model.lineCount() - first);
    const lines = try arena.alloc(Line, length);
    for (lines, first..) |*line, index| {
        const range = try model.lineRange(index);
        const start = model.scalarBoundary(@min(range.end, range.start +| column), false);
        const end = model.scalarBoundary(@min(range.end, start + max_line_bytes), false);
        const bytes = try arena.alloc(u8, end - start);
        try model.read(.{ .start = start, .end = end }, bytes);
        line.* = .{ .text = bytes, .clipped = end != range.end, .start = start, .end = end };
    }
    return .{ .version = model.version, .first = first, .lines = lines };
}

test "viewport captures only requested rows from a large document" {
    const a = std.testing.allocator;
    var session = workspace.Session.init(a);
    defer session.deinit();
    var root = try workspace.Resource.initCanonical(a, "/viewport");
    defer root.deinit();
    try session.openWorkspace(root, null);
    defer session.closeWorkspace(.workspace_close, .{ .context = &session, .decide = discard }) catch unreachable;
    var file = try workspace.Resource.initCanonical(a, "/viewport/large.zig");
    defer file.deinit();
    const document = try a.alloc(u8, 600_000);
    defer a.free(document);
    for (0..100_000) |i| @memcpy(document[i * 6 ..][0..6], "abcde\n");
    const id = try session.openDocument(file, document);

    var memory: [4096]u8 = undefined;
    var frame = std.heap.FixedBufferAllocator.init(&memory);
    const snapshot = try capture(frame.allocator(), try session.view(id), 99_980, 32);
    try std.testing.expectEqual(@as(usize, 21), snapshot.lines.len);
    try std.testing.expectEqualStrings("abcde", snapshot.lines[0].text);
    try std.testing.expectEqualStrings("", snapshot.lines[20].text);
    try std.testing.expect(!snapshot.lines[0].clipped);
    try session.edit(id, &.{.{ .start = 99_980 * 6, .end = 99_980 * 6 + 5, .inserted = "other" }});
    frame.reset();
    const edited = try capture(frame.allocator(), try session.view(id), 99_980, 1);
    try std.testing.expectEqual(snapshot.version + 1, edited.version);
    try std.testing.expectEqualStrings("other", edited.lines[0].text);
}

test "viewport handles empty documents, mixed endings and a UTF-8 clipping edge" {
    const a = std.testing.allocator;
    var session = workspace.Session.init(a);
    defer session.deinit();
    var root = try workspace.Resource.initCanonical(a, "/viewport");
    defer root.deinit();
    try session.openWorkspace(root, null);
    defer session.closeWorkspace(.workspace_close, .{ .context = &session, .decide = discard }) catch unreachable;
    var file = try workspace.Resource.initCanonical(a, "/viewport/doc");
    defer file.deinit();
    const id = try session.openDocument(file, "");
    var frame = std.heap.ArenaAllocator.init(a);
    defer frame.deinit();
    const empty = try capture(frame.allocator(), try session.view(id), 0, 10);
    try std.testing.expectEqual(@as(usize, 1), empty.lines.len);
    try std.testing.expectEqualStrings("", empty.lines[0].text);
    const contents = "a" ** (max_line_bytes - 2) ++ "😀\r\nbé\r日本\n";
    try session.edit(id, &.{.{ .start = 0, .end = 0, .inserted = contents }});
    const visible = try capture(frame.allocator(), try session.view(id), 0, 8);
    try std.testing.expectEqual(@as(usize, 4), visible.lines.len);
    try std.testing.expect(visible.lines[0].clipped);
    try std.testing.expectEqual(@as(usize, max_line_bytes - 2), visible.lines[0].text.len);
    try std.testing.expect(std.unicode.utf8ValidateSlice(visible.lines[0].text));
    try std.testing.expectEqualStrings("bé", visible.lines[1].text);
    try std.testing.expectEqualStrings("日本", visible.lines[2].text);
    try std.testing.expectEqualStrings("", empty.lines[0].text);

    const tail = try captureColumns(frame.allocator(), try session.view(id), 0, 1, max_line_bytes);
    try std.testing.expectEqualStrings("😀", tail.lines[0].text);
    try std.testing.expectEqual(@as(usize, max_line_bytes - 2), tail.lines[0].start);
    try std.testing.expectEqual(@as(usize, max_line_bytes + 2), tail.lines[0].end);
    try std.testing.expect(!tail.lines[0].clipped);

    const beyond = try captureColumns(frame.allocator(), try session.view(id), 0, 1, std.math.maxInt(usize));
    try std.testing.expectEqualStrings("", beyond.lines[0].text);
    try std.testing.expectEqual(tail.lines[0].end, beyond.lines[0].start);
}

fn discard(_: *anyopaque, _: workspace.lifecycle.Prompt) !workspace.lifecycle.Decision {
    return .discard;
}
