//! Logical locations shared by workspace search, compiler diagnostics, and
//! navigation. Rows and columns are one-based UTF-8 byte coordinates.
const std = @import("std");
const ports = @import("ports");
const foundation = @import("foundation");
const workspace = @import("workspace");
const diagnostics = @import("diagnostics.zig");

pub const TaskRun = struct {
    phase: Phase = .idle,
    status: []const u8 = "No runs yet",
    elapsed_ms: ?u64 = null,
    lines: []const ports.TaskOutput.Line = &.{},
    incomplete: bool = false,
    link_diagnostics: bool = false,

    pub const Phase = enum { idle, running, stopping, passed, failed, cancelled, timed_out };

    pub const Retained = struct {
        storage: std.heap.ArenaAllocator,
        view: TaskRun,

        pub fn copy(a: std.mem.Allocator, run: TaskRun) !Retained {
            var storage = std.heap.ArenaAllocator.init(a);
            errdefer storage.deinit();
            const arena = storage.allocator();
            const lines = try arena.dupe(ports.TaskOutput.Line, run.lines);
            for (lines) |*line| line.bytes = try arena.dupe(u8, line.bytes);
            var view = run;
            view.status = try arena.dupe(u8, run.status);
            view.lines = lines;
            return .{ .storage = storage, .view = view };
        }

        pub fn deinit(self: *Retained) void {
            self.storage.deinit();
        }
    };
};

test "a finished task retains its own status and streamed bytes" {
    var bytes = "أهلًا من Zig".*;
    var status = "Run succeeded".*;
    var history = try TaskRun.Retained.copy(std.testing.allocator, .{
        .phase = .passed,
        .status = &status,
        .elapsed_ms = 42,
        .lines = &.{.{ .stream = .stdout, .bytes = &bytes }},
    });
    defer history.deinit();
    @memset(&bytes, '!');
    @memset(&status, '!');
    try std.testing.expectEqualStrings("أهلًا من Zig", history.view.lines[0].bytes);
    try std.testing.expectEqualStrings("Run succeeded", history.view.status);
    try std.testing.expectEqual(@as(?u64, 42), history.view.elapsed_ms);
}

pub const max_query = 256;
pub const max_results = 100;
pub const SearchMode = enum { text, filenames, all };
const combined_filename_limit = 24;

pub const Location = struct {
    path: []const u8,
    line: usize,
    column: usize,
    preview: []const u8,
    match: []const u8 = "",
    stamp: ?ports.FileStamp = null,
    filename: bool = false,
    rank: u2 = 0,
};

pub const SearchResult = struct {
    locations: []const Location,
    incomplete: bool,
};

pub const SearchOptions = struct {
    exclusions: []const u8 = "",
    progress: ?struct {
        context: *anyopaque,
        publish: *const fn (*anyopaque, []const Location) void,
    } = null,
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
    mode: SearchMode,
    cancel: foundation.cancellation.Token,
    results: std.ArrayList(Location) = .empty,
    names: usize = 0,
    entries_left: usize = 4096,
    bytes_left: usize = 32 * 1024 * 1024,
    incomplete: bool = false,
    excludes: []const []const u8 = &.{},
    progress: @FieldType(SearchOptions, "progress") = null,
    changed: usize = 0,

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
        while (self.entries_left != 0 and (self.mode != .text or self.canReadContents())) {
            try self.cancel.check();
            const entry = (dir.next(dir.context) catch {
                self.incomplete = true;
                return;
            }) orelse return;
            self.entries_left -= 1;
            if (!validRelative(entry.name) or std.mem.indexOfScalar(u8, entry.name, '/') != null or hidden(entry.name) or entry.kind == .blocked) continue;
            // Workspace-relative paths always use "/" so exclude rules match on every platform.
            const path = if (relative.len == 0) try scratch.dupe(u8, entry.name) else try std.mem.join(scratch, "/", &.{ relative, entry.name });
            defer scratch.free(path);
            if (self.excluded(path)) continue;
            if (entry.kind == .folder) {
                try self.visit(path, depth + 1);
            } else {
                if (self.mode != .text) try self.matchName(path, entry.name);
                if (self.mode == .filenames) continue;
                if (!self.canReadContents()) {
                    self.incomplete = true;
                    continue;
                }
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
                    self.incomplete = true;
                    continue;
                }
                self.bytes_left -= file.bytes.len;
                try self.matchFile(path, file.bytes, file.stamp);
            }
        }
        self.incomplete = true;
    }

    fn contentLimit(self: *const Walker) usize {
        return if (self.mode == .all) max_results - combined_filename_limit else max_results;
    }

    fn canReadContents(self: *const Walker) bool {
        return self.bytes_left != 0 and self.results.items.len - self.names < self.contentLimit();
    }

    fn excluded(self: *const Walker, path: []const u8) bool {
        for (self.excludes) |rule| {
            if (std.mem.eql(u8, path, rule) or (path.len > rule.len and std.mem.startsWith(u8, path, rule) and path[rule.len] == '/')) return true;
        }
        return false;
    }

    fn publish(self: *Walker) void {
        const progress = self.progress orelse return;
        self.changed += 1;
        if (self.changed == 1 or self.changed % 16 == 0) progress.publish(progress.context, self.results.items);
    }

    fn matchName(self: *Walker, path: []const u8, basename: []const u8) !void {
        const rank: u2 = if (std.ascii.eqlIgnoreCase(basename, self.query))
            0
        else if (std.ascii.startsWithIgnoreCase(basename, self.query))
            1
        else if (std.ascii.indexOfIgnoreCase(basename, self.query) != null)
            2
        else if (std.ascii.indexOfIgnoreCase(path, self.query) != null)
            3
        else
            return;
        var entry: Location = .{ .path = path, .line = 1, .column = 1, .preview = "", .filename = true, .rank = rank };
        const limit: usize = if (self.mode == .all) combined_filename_limit else max_results;
        if (self.names < limit) {
            entry.path = try self.frame.dupe(u8, path);
            try self.results.append(self.frame, entry);
            self.names += 1;
            self.publish();
            return;
        }
        self.incomplete = true;
        var weakest: ?usize = null;
        for (self.results.items, 0..) |candidate, index| {
            if (!candidate.filename) continue;
            if (weakest == null or order({}, self.results.items[weakest.?], candidate)) weakest = index;
        }
        if (order({}, entry, self.results.items[weakest.?])) {
            entry.path = try self.frame.dupe(u8, path);
            // A published batch can still reference the previous path in the
            // job's arena until the application admits a replacement.
            self.results.items[weakest.?] = entry;
            self.publish();
        }
    }

    fn matchFile(self: *Walker, path: []const u8, bytes: []const u8, stamp: ports.FileStamp) !void {
        var owned_path: ?[]const u8 = null;
        var row: usize = 1;
        var offset: usize = 0;
        const limit = self.names + self.contentLimit();
        while (offset < bytes.len and self.results.items.len < limit) : (row += 1) {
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
            while (self.results.items.len < limit) {
                const at = std.mem.indexOfPos(u8, line, start, self.query) orelse break;
                if (owned_path == null) owned_path = try self.frame.dupe(u8, path);
                const preview = line[at .. at + clippedLen(line[at..], 160)];
                try self.results.append(self.frame, .{ .path = owned_path.?, .line = row, .column = at + 1, .preview = try self.frame.dupe(u8, preview), .match = self.query, .stamp = stamp });
                self.publish();
                start = at + self.query.len;
            }
        }
        if (self.results.items.len == limit) self.incomplete = true;
    }
};

/// The result lends the query and owns copies of its paths and previews in a.
pub fn search(a: std.mem.Allocator, tree: ports.WorkspaceTree, root: []const u8, query: []const u8, mode: SearchMode, cancel: foundation.cancellation.Token) !SearchResult {
    return searchWithOptions(a, tree, root, query, mode, cancel, .{});
}

pub fn searchWithOptions(a: std.mem.Allocator, tree: ports.WorkspaceTree, root: []const u8, query: []const u8, mode: SearchMode, cancel: foundation.cancellation.Token, options: SearchOptions) !SearchResult {
    if (!validQuery(query)) return error.InvalidQuery;
    if (options.exclusions.len > 8192) return error.InvalidSearchExclusions;
    var rules: [64][]const u8 = undefined;
    var count: usize = 0;
    var lines = std.mem.splitScalar(u8, options.exclusions, '\n');
    while (lines.next()) |line| {
        const rule = std.mem.trim(u8, line, " \t\r");
        if (rule.len == 0 or rule[0] == '#') continue;
        if (!validRelative(rule) or count == rules.len) return error.InvalidSearchExclusions;
        rules[count] = rule;
        count += 1;
    }
    var walker: Walker = .{ .frame = a, .tree = tree, .root = root, .query = query, .mode = mode, .cancel = cancel, .excludes = rules[0..count], .progress = options.progress };
    try walker.visit("", 0);
    std.mem.sort(Location, walker.results.items, {}, order);
    return .{ .locations = walker.results.items, .incomplete = walker.incomplete };
}

fn order(_: void, lhs: Location, rhs: Location) bool {
    if (lhs.filename != rhs.filename) return lhs.filename;
    if (lhs.rank != rhs.rank) return lhs.rank < rhs.rank;
    const path = std.mem.order(u8, lhs.path, rhs.path);
    if (path != .eq) return path == .lt;
    if (lhs.line != rhs.line) return lhs.line < rhs.line;
    return lhs.column < rhs.column;
}

pub fn sortLocations(locations: []Location) void {
    std.mem.sort(Location, locations, {}, order);
}

fn clippedLen(text: []const u8, limit: usize) usize {
    var end = @min(text.len, limit);
    while (end < text.len and end != 0 and text[end] & 0xc0 == 0x80) : (end -= 1) {}
    return end;
}

pub fn diagnostic(root: []const u8, raw: []const u8) ?diagnostics.Diagnostic {
    const line = std.mem.trimEnd(u8, raw, "\r");
    if (!std.unicode.utf8ValidateSlice(line) or std.mem.indexOfAny(u8, line, "\x00\x1b") != null) return null;
    for ([_]struct { []const u8, diagnostics.Severity }{
        .{ "error: ", .err }, .{ "warning: ", .warning }, .{ "note: ", .information },
    }) |kind| {
        const marker = std.mem.indexOf(u8, line, kind[0]) orelse continue;
        if (marker != 0 and (marker < 2 or !std.mem.eql(u8, line[marker - 2 .. marker], ": "))) continue;
        const message = line[marker + kind[0].len ..];
        if (marker == 0 and (std.mem.startsWith(u8, message, "the following build command failed") or
            (std.mem.endsWith(u8, message, " compilation errors") and message.len != 0 and std.ascii.isDigit(message[0])))) return null;
        var result: diagnostics.Diagnostic = .{ .entry = .{
            .severity = kind[1],
            .message = message[0..clippedLen(message, 600)],
            .source = "zig",
        } };
        if (marker == 0) return result;
        const location = line[0 .. marker - 2];
        const col_sep = std.mem.lastIndexOfScalar(u8, location, ':') orelse return result;
        const line_sep = std.mem.lastIndexOfScalar(u8, location[0..col_sep], ':') orelse return result;
        const row = std.fmt.parseUnsigned(usize, location[line_sep + 1 .. col_sep], 10) catch return result;
        const column = std.fmt.parseUnsigned(usize, location[col_sep + 1 ..], 10) catch return result;
        result.path = relativePath(root, location[0..line_sep]) orelse return result;
        if (row == 0 or column == 0) return result;
        result.entry.line = row;
        result.entry.column = column;
        return result;
    }
    return null;
}

pub fn navigate(session: *workspace.Session, id: workspace.DocumentId, location: Location) !void {
    const view = try session.view(id);
    if (location.stamp) |stamp| {
        const saved = (try session.baseStamp(id)) orelse return error.StaleLocation;
        if (!stamp.eql(saved)) return error.StaleLocation;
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
pub fn displayBuildLine(a: std.mem.Allocator, input: []const u8) ![]const u8 {
    const raw = input[0..clippedLen(input, 400)];
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(a);
    var index: usize = 0;
    while (index < raw.len) {
        const byte = raw[index];
        if ((byte < 0x20 and byte != '\n' and byte != '\t') or byte == 0x7f) {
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
    if (input.len > raw.len) try output.appendSlice(a, " …");
    return output.toOwnedSlice(a);
}

test "build log clips long lines on a UTF-8 boundary and visibly replaces invalid bytes" {
    const a = std.testing.allocator;
    const raw = [_]u8{'x'} ** 399 ++ "نص";
    const long = try displayBuildLine(a, raw);
    defer a.free(long);
    try std.testing.expectEqualStrings([_]u8{'x'} ** 399 ++ " …", long);
    const invalid = try displayBuildLine(a, "م\xff\x00\x1b\x7f");
    defer a.free(invalid);
    try std.testing.expectEqualStrings("م�", invalid);
}

test "compiler locations preserve Arabic paths and colons and reject paths outside the root" {
    const d = diagnostic("/work", "/work/src/نص:اختبار.zig:5:17: error: رسالة") orelse return error.MissingDiagnostic;
    try std.testing.expectEqualStrings("src/نص:اختبار.zig", d.path);
    try std.testing.expectEqual(@as(usize, 5), d.entry.line.?);
    try std.testing.expectEqual(@as(usize, 17), d.entry.column.?);
    try std.testing.expectEqual(diagnostics.Severity.err, d.entry.severity);
    try std.testing.expectEqualStrings("رسالة", d.entry.message);
    try std.testing.expectEqualStrings("", diagnostic("/work", "/workspace/other.zig:1:1: error: outside").?.path);
    try std.testing.expectEqualStrings("", diagnostic("/work", "../outside.zig:1:1: error: outside").?.path);
    try std.testing.expect(diagnostic("/work", "src/main.zig:0:1: error: invalid").?.entry.line == null);
    try std.testing.expect(diagnostic("/work", "error: 1 compilation errors") == null);
    try std.testing.expect(diagnostic("/work", "error: the following build command failed with exit code 1:") == null);
    try std.testing.expectEqualStrings("project setup failed", diagnostic("/work", "error: project setup failed").?.entry.message);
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
            return .{ .allocator = a, .bytes = try a.dupe(u8, "first\r\nα أهلًا\r// أهلًا نص\n"), .stamp = .{ .inode = 1, .size = 0, .mtime = 0, .ctime = 0, .mode = 0 } };
        }
    };
    var scope: foundation.cancellation.Source = .{};
    var fixture: Fixture = .{};
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const tree: ports.WorkspaceTree = .{ .context = &fixture, .open = Fixture.open, .read = Fixture.read };
    const result = try search(arena.allocator(), tree, "/work", "أهلًا", .text, scope.token());
    try std.testing.expectEqual(@as(usize, 2), result.locations.len);
    try std.testing.expectEqual(@as(usize, 2), result.locations[0].line);
    try std.testing.expectEqual(@as(usize, 4), result.locations[0].column);
    try std.testing.expectEqual(@as(usize, 3), result.locations[1].line);
    try std.testing.expect(!result.incomplete);
    fixture = .{};
    const combined = try search(arena.allocator(), tree, "/work", "نص", .all, scope.token());
    try std.testing.expectEqual(@as(usize, 2), combined.locations.len);
    try std.testing.expect(combined.locations[0].filename);
    try std.testing.expectEqualStrings("نص.zig", combined.locations[0].path);
    try std.testing.expect(!combined.locations[1].filename);
    try std.testing.expectEqual(@as(usize, 3), combined.locations[1].line);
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

test "filename search ranks Arabic names and relative paths without reading content" {
    const Fixture = struct {
        root_reads: usize = 0,
        child_reads: usize = 0,
        content_reads: usize = 0,

        fn open(raw: *anyopaque, _: std.mem.Allocator, _: []const u8, path: []const u8) !ports.Directory {
            return .{ .context = raw, .next = if (path.len == 0) nextRoot else nextChild, .close = close };
        }
        fn nextRoot(raw: *anyopaque) !?ports.DirectoryEntry {
            const self: *@This() = @ptrCast(@alignCast(raw));
            defer self.root_reads += 1;
            return switch (self.root_reads) {
                0 => .{ .name = "عينة-نص.zig", .kind = .file },
                1 => .{ .name = "نص-zig", .kind = .file },
                2 => .{ .name = "نص", .kind = .file },
                3 => .{ .name = "src", .kind = .folder },
                4 => .{ .name = "نص-link", .kind = .blocked },
                else => null,
            };
        }
        fn nextChild(raw: *anyopaque) !?ports.DirectoryEntry {
            const self: *@This() = @ptrCast(@alignCast(raw));
            defer self.child_reads += 1;
            return if (self.child_reads == 0) .{ .name = "نص.zig", .kind = .file } else null;
        }
        fn close(_: *anyopaque) void {}
        fn read(raw: *anyopaque, _: std.mem.Allocator, _: []const u8, _: []const u8) !ports.FileData {
            const self: *@This() = @ptrCast(@alignCast(raw));
            self.content_reads += 1;
            return error.UnexpectedRead;
        }
    };
    var fake: Fixture = .{};
    const tree: ports.WorkspaceTree = .{ .context = &fake, .open = Fixture.open, .read = Fixture.read };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var cancellation: foundation.cancellation.Source = .{};
    const names = try search(arena.allocator(), tree, "/work", "نص", .filenames, cancellation.token());
    try std.testing.expectEqual(@as(usize, 4), names.locations.len);
    try std.testing.expectEqualStrings("نص", names.locations[0].path);
    try std.testing.expectEqualStrings("src/نص.zig", names.locations[1].path);
    try std.testing.expectEqualStrings("عينة-نص.zig", names.locations[3].path);
    fake = .{};
    const path = try search(arena.allocator(), tree, "/work", "SRC/نص.ZIG", .filenames, cancellation.token());
    try std.testing.expectEqual(@as(usize, 1), path.locations.len);
    try std.testing.expectEqualStrings("src/نص.zig", path.locations[0].path);
    try std.testing.expectEqual(@as(usize, 0), fake.content_reads);
    fake = .{};
    const observed = struct {
        fn publish(raw: *anyopaque, locations: []const Location) void {
            const count: *usize = @ptrCast(@alignCast(raw));
            count.* += locations.len;
        }
    };
    var partial: usize = 0;
    const filtered = try searchWithOptions(arena.allocator(), tree, "/work", "نص", .filenames, cancellation.token(), .{
        .exclusions = "# ignored paths\nsrc\n",
        .progress = .{ .context = &partial, .publish = observed.publish },
    });
    try std.testing.expectEqual(@as(usize, 3), filtered.locations.len);
    try std.testing.expectEqual(@as(usize, 1), partial);
    try std.testing.expectError(error.InvalidSearchExclusions, searchWithOptions(arena.allocator(), tree, "/work", "نص", .filenames, cancellation.token(), .{ .exclusions = "../outside" }));
    _ = cancellation.cancel();
    try std.testing.expectError(error.Cancelled, search(arena.allocator(), tree, "/work", "نص", .filenames, cancellation.token()));
}

test "a late exact filename wins over weaker matches at the result limit" {
    const Fixture = struct {
        index: usize = 0,
        buffer: [24]u8 = undefined,

        fn open(raw: *anyopaque, _: std.mem.Allocator, _: []const u8, _: []const u8) !ports.Directory {
            return .{ .context = raw, .next = next, .close = close };
        }
        fn next(raw: *anyopaque) !?ports.DirectoryEntry {
            const self: *@This() = @ptrCast(@alignCast(raw));
            defer self.index += 1;
            if (self.index == max_results) return .{ .name = "نص", .kind = .file };
            if (self.index > max_results) return null;
            return .{ .name = try std.fmt.bufPrint(&self.buffer, "نص-{d}.zig", .{self.index}), .kind = .file };
        }
        fn close(_: *anyopaque) void {}
        fn read(_: *anyopaque, _: std.mem.Allocator, _: []const u8, _: []const u8) !ports.FileData {
            return error.UnexpectedRead;
        }
    };
    var fixture: Fixture = .{};
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var scope: foundation.cancellation.Source = .{};
    const result = try search(arena.allocator(), .{ .context = &fixture, .open = Fixture.open, .read = Fixture.read }, "/work", "نص", .filenames, scope.token());
    try std.testing.expectEqual(@as(usize, max_results), result.locations.len);
    try std.testing.expect(result.incomplete);
    try std.testing.expectEqualStrings("نص", result.locations[0].path);
}
