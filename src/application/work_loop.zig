//! Logical locations shared by workspace search, compiler diagnostics, and
//! navigation. Rows and columns are one-based UTF-8 byte coordinates.
const std = @import("std");
const ports = @import("ports");
const foundation = @import("foundation");
const workspace = @import("workspace");

pub const max_query = 256;
pub const max_results = 100;

pub const Location = struct {
    path: []const u8,
    line: usize,
    column: usize,
    preview: []const u8,
    match: []const u8 = "",
    stamp: ?ports.FileStamp = null,
    severity: ?Severity = null,

    pub const Severity = enum { error_level, warning, note };
};

pub const SearchResult = struct {
    locations: []const Location,
    incomplete: bool,
};

pub fn validQuery(query: []const u8) bool {
    return query.len != 0 and query.len <= max_query and std.unicode.utf8ValidateSlice(query) and
        std.mem.indexOfAny(u8, query, "\r\n\x00") == null;
}

fn validRelative(path: []const u8) bool {
    if (!std.unicode.utf8ValidateSlice(path) or std.mem.indexOfAny(u8, path, "\r\n\x00") != null) return false;
    var components = std.mem.splitScalar(u8, path, '/');
    while (components.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return false;
    }
    return true;
}

pub fn relativePath(root: []const u8, path: []const u8) ?[]const u8 {
    if (path.len == 0) return null;
    const relative = if (std.fs.path.isAbsolute(path)) path: {
        if (std.mem.eql(u8, root, "/")) break :path path[1..];
        if (!std.mem.startsWith(u8, path, root) or path.len <= root.len or path[root.len] != '/') return null;
        break :path path[root.len + 1 ..];
    } else path;
    return if (validRelative(relative)) relative else null;
}

fn hidden(name: []const u8) bool {
    return name[0] == '.' or std.mem.eql(u8, name, "zig-out");
}

const Walker = struct {
    frame: std.mem.Allocator,
    tree: ports.WorkspaceTree,
    root: []const u8,
    query: []const u8,
    cancel: foundation.cancellation.Token,
    results: std.ArrayList(Location) = .empty,
    entries_left: usize = 4096,
    bytes_left: usize = 32 * 1024 * 1024,
    incomplete: bool = false,

    fn visit(self: *Walker, relative: []const u8, depth: usize) !void {
        if (depth == 24) {
            self.incomplete = true;
            return;
        }
        const scratch = std.heap.page_allocator;
        const dir = self.tree.open(self.tree.context, scratch, self.root, relative) catch |err| {
            if (depth == 0) return err;
            self.incomplete = true;
            return;
        };
        defer dir.close(dir.context);
        while (self.entries_left != 0 and self.bytes_left != 0 and self.results.items.len < max_results) {
            try self.cancel.check();
            const entry = (dir.next(dir.context) catch {
                self.incomplete = true;
                return;
            }) orelse return;
            self.entries_left -= 1;
            if (!validRelative(entry.name) or std.mem.indexOfScalar(u8, entry.name, '/') != null or hidden(entry.name) or entry.kind == .blocked) continue;
            const path = if (relative.len == 0) try scratch.dupe(u8, entry.name) else try std.fs.path.join(scratch, &.{ relative, entry.name });
            defer scratch.free(path);
            if (entry.kind == .folder) {
                try self.visit(path, depth + 1);
            } else {
                var file = self.tree.read(self.tree.context, scratch, self.root, path) catch |err| switch (err) {
                    error.InvalidUtf8 => continue,
                    else => {
                        self.incomplete = true;
                        continue;
                    },
                };
                defer file.deinit();
                if (std.mem.indexOfScalar(u8, file.bytes, 0) != null) continue;
                if (file.bytes.len > self.bytes_left) {
                    self.bytes_left = 0;
                    break;
                }
                self.bytes_left -= file.bytes.len;
                try self.matchFile(path, file.bytes);
            }
        }
        self.incomplete = true;
    }

    fn matchFile(self: *Walker, path: []const u8, bytes: []const u8) !void {
        var owned_path: ?[]const u8 = null;
        var row: usize = 1;
        var offset: usize = 0;
        while (offset < bytes.len and self.results.items.len < max_results) : (row += 1) {
            try self.cancel.check();
            const rest = bytes[offset..];
            const end = std.mem.indexOfAny(u8, rest, "\n\r") orelse rest.len;
            const line = rest[0..end];
            offset += end;
            if (offset < bytes.len) {
                if (bytes[offset] == '\r' and offset + 1 < bytes.len and bytes[offset + 1] == '\n') offset += 1;
                offset += 1;
            }
            var start: usize = 0;
            while (self.results.items.len < max_results) {
                const at = std.mem.indexOfPos(u8, line, start, self.query) orelse break;
                if (owned_path == null) owned_path = try self.frame.dupe(u8, path);
                const preview = line[at .. at + clippedLen(line[at..], 160)];
                try self.results.append(self.frame, .{ .path = owned_path.?, .line = row, .column = at + 1, .preview = try self.frame.dupe(u8, preview), .match = self.query });
                start = at + self.query.len;
            }
        }
    }
};

/// The result lends the query and owns copies of its paths and previews in a.
pub fn search(a: std.mem.Allocator, tree: ports.WorkspaceTree, root: []const u8, query: []const u8, cancel: foundation.cancellation.Token) !SearchResult {
    if (!validQuery(query)) return error.InvalidQuery;
    var walker: Walker = .{ .frame = a, .tree = tree, .root = root, .query = query, .cancel = cancel };
    try walker.visit("", 0);
    std.mem.sort(Location, walker.results.items, {}, order);
    return .{ .locations = walker.results.items, .incomplete = walker.incomplete };
}

fn order(_: void, lhs: Location, rhs: Location) bool {
    const path = std.mem.order(u8, lhs.path, rhs.path);
    if (path != .eq) return path == .lt;
    if (lhs.line != rhs.line) return lhs.line < rhs.line;
    return lhs.column < rhs.column;
}

fn clippedLen(text: []const u8, limit: usize) usize {
    var end = @min(text.len, limit);
    while (end < text.len and end != 0 and text[end] & 0xc0 == 0x80) : (end -= 1) {}
    return end;
}

pub fn diagnostic(root: []const u8, raw: []const u8) ?Location {
    const line = std.mem.trimEnd(u8, raw, "\r");
    if (!std.unicode.utf8ValidateSlice(line) or std.mem.indexOfAny(u8, line, "\x00\x1b") != null) return null;
    for ([_]struct { []const u8, Location.Severity }{
        .{ ": error: ", .error_level }, .{ ": warning: ", .warning }, .{ ": note: ", .note },
    }) |kind| {
        const marker = std.mem.indexOf(u8, line, kind[0]) orelse continue;
        const location = line[0..marker];
        const col_sep = std.mem.lastIndexOfScalar(u8, location, ':') orelse return null;
        const line_sep = std.mem.lastIndexOfScalar(u8, location[0..col_sep], ':') orelse return null;
        const row = std.fmt.parseUnsigned(usize, location[line_sep + 1 .. col_sep], 10) catch return null;
        const column = std.fmt.parseUnsigned(usize, location[col_sep + 1 ..], 10) catch return null;
        if (row == 0 or column == 0) return null;
        const path = relativePath(root, location[0..line_sep]) orelse return null;
        const preview = line[marker + kind[0].len ..];
        return .{ .path = path, .line = row, .column = column, .severity = kind[1], .preview = preview[0..clippedLen(preview, 240)] };
    }
    return null;
}

pub fn navigate(session: *workspace.Session, id: workspace.DocumentId, location: Location) !void {
    const view = try session.view(id);
    if (location.stamp) |stamp| {
        const saved = (try session.baseStamp(id)) orelse return error.StaleLocation;
        if (view.dirty or !stamp.eql(saved)) return error.StaleLocation;
    }
    if (location.line == 0 or location.column == 0) return error.InvalidLocation;
    const row = try view.model.lineRange(location.line - 1);
    const start = try std.math.add(usize, row.start, location.column - 1);
    const end = try std.math.add(usize, start, location.match.len);
    if (end > row.end or view.model.scalarBoundary(start, false) != start or view.model.scalarBoundary(end, false) != end) return error.StaleLocation;
    if (location.match.len != 0) {
        var actual: [max_query]u8 = undefined;
        if (location.match.len > actual.len) return error.InvalidLocation;
        try view.model.read(.{ .start = start, .end = end }, actual[0..location.match.len]);
        if (!std.mem.eql(u8, actual[0..location.match.len], location.match)) return error.StaleLocation;
    }
    try session.select(id, .{ .version = view.model.version, .anchor = start, .active = end });
}

/// Terminal control sequences are data to the build log, never rendered as
/// instructions. Keep logical UTF-8 text, tabs and line separators.
pub fn displayOutput(a: std.mem.Allocator, raw: []const u8) ![]const u8 {
    var output: std.ArrayList(u8) = .empty;
    var index: usize = 0;
    while (index < raw.len) {
        const byte = raw[index];
        if (byte < 0x20 and byte != '\n' and byte != '\t') {
            index += 1;
            continue;
        }
        const count = std.unicode.utf8ByteSequenceLength(byte) catch 0;
        if (count == 0 or count > raw.len - index or !std.unicode.utf8ValidateSlice(raw[index..][0..count])) {
            try output.appendSlice(a, "\u{fffd}");
            index += 1;
        } else {
            try output.appendSlice(a, raw[index..][0..count]);
            index += count;
        }
    }
    return output.items;
}

test "compiler locations preserve Arabic paths and colons and reject paths outside the root" {
    const d = diagnostic("/work", "/work/src/نص:اختبار.zig:5:17: error: رسالة") orelse return error.MissingDiagnostic;
    try std.testing.expectEqualStrings("src/نص:اختبار.zig", d.path);
    try std.testing.expectEqual(@as(usize, 5), d.line);
    try std.testing.expectEqual(@as(usize, 17), d.column);
    try std.testing.expectEqualStrings("رسالة", d.preview);
    try std.testing.expect(diagnostic("/work", "/workspace/other.zig:1:1: error: outside") == null);
    try std.testing.expect(diagnostic("/work", "../outside.zig:1:1: error: outside") == null);
    try std.testing.expect(diagnostic("/work", "src/main.zig:0:1: error: invalid") == null);
}

test "literal Arabic matches preserve byte columns across mixed line endings" {
    const Fixture = struct {
        count: usize = 0,
        fn open(raw: *anyopaque, _: std.mem.Allocator, _: []const u8, _: []const u8) !ports.Directory {
            return .{ .context = raw, .next = next, .close = close };
        }
        fn next(raw: *anyopaque) !?ports.DirectoryEntry {
            const self: *@This() = @ptrCast(@alignCast(raw));
            self.count += 1;
            return switch (self.count) {
                1 => .{ .name = "نص.zig", .kind = .file },
                2 => .{ .name = "unapproved", .kind = .blocked },
                else => null,
            };
        }
        fn close(_: *anyopaque) void {}
        fn read(_: *anyopaque, a: std.mem.Allocator, _: []const u8, path: []const u8) !ports.FileData {
            if (!std.mem.eql(u8, path, "نص.zig")) return error.UnexpectedFile;
            return .{ .allocator = a, .bytes = try a.dupe(u8, "first\r\nα أهلًا\r// أهلًا\n"), .stamp = undefined };
        }
    };
    var scope: foundation.cancellation.Source = .{};
    var fixture: Fixture = .{};
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const result = try search(arena.allocator(), .{ .context = &fixture, .open = Fixture.open, .read = Fixture.read }, "/work", "أهلًا", scope.token());
    try std.testing.expectEqual(@as(usize, 2), result.locations.len);
    try std.testing.expectEqual(@as(usize, 2), result.locations[0].line);
    try std.testing.expectEqual(@as(usize, 4), result.locations[0].column);
    try std.testing.expectEqual(@as(usize, 3), result.locations[1].line);
    try std.testing.expect(!result.incomplete);
}

test "Arabic navigation selects the exact UTF-8 range and refuses stale matches" {
    const allocator = std.testing.allocator;
    var session = workspace.Session.init(allocator);
    defer session.deinit();
    var root = try workspace.Resource.initCanonical(allocator, "/sample");
    defer root.deinit();
    var source = try workspace.Resource.initCanonical(allocator, "/sample/نص.zig");
    defer source.deinit();
    try session.openWorkspace(root, null);
    const id = try session.openDocument(source, "first\n// أهلًا\n");
    const hit: Location = .{ .path = "نص.zig", .line = 2, .column = 4, .preview = "أهلًا", .match = "أهلًا" };
    try navigate(&session, id, hit);
    const selected = (try session.view(id)).selection;
    try std.testing.expectEqual(@as(usize, 9), selected.anchor);
    try std.testing.expectEqual(@as(usize, 9 + "أهلًا".len), selected.active);
    try session.edit(id, &.{.{ .start = selected.anchor, .end = selected.active, .inserted = "نص" }});
    try std.testing.expectError(error.StaleLocation, navigate(&session, id, hit));
    var middle = hit;
    middle.column += 1;
    middle.match = "";
    try std.testing.expectError(error.StaleLocation, navigate(&session, id, middle));
    _ = try session.undo(id);
    try session.closeWorkspace(.workspace_close, null);
}
