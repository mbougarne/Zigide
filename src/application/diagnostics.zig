//! Workspace-owned diagnostic batches. A producer can replace one resource
//! atomically or clear its own batches without affecting other producers.
const std = @import("std");
const workspace = @import("workspace");
const port = @import("ports").diagnostics;

pub const Severity = port.Severity;
pub const Entry = port.Entry;
pub const Span = port.Span;
pub const Event = port.Event;
pub const Sink = port.Sink;
pub const Owner = enum { build, zls, extension, clangd, rust_analyzer, gopls, sqllens };

pub fn isLanguageServer(owner: Owner) bool {
    return switch (owner) {
        .zls, .clangd, .rust_analyzer, .gopls, .sqllens => true,
        .build, .extension => false,
    };
}

pub const Point = struct { line: usize, column: usize };
pub const Target = union(enum) {
    disk: struct { stamp: workspace.FileStamp, point: Point },
    buffer: struct { id: workspace.DocumentId, version: u64, revision: ?u64 = null, span: Span },
};
pub const Diagnostic = struct {
    path: []const u8 = "",
    entry: Entry,
    target: ?Target = null,
};
pub const Key = struct { owner: Owner, resource: ?u64 = null, extension: ?u64 = null };
pub const Filter = struct {
    owner: ?Owner = null,
    severities: std.EnumSet(Severity) = .initFull(),
    query: []const u8 = "",

    pub fn accepts(self: Filter, owner: Owner, row: Diagnostic) bool {
        if (!self.severities.contains(row.entry.severity)) return false;
        const query = std.mem.trim(u8, self.query, " \t\r\n");
        if (query.len == 0) return true;
        for ([_][]const u8{ row.path, row.entry.message, ownerName(owner), row.entry.source, row.entry.code }) |field| {
            if (std.ascii.indexOfIgnoreCase(field, query) != null) return true;
        }
        return false;
    }
};

test "Problems accepts combined severities and matches source, Arabic text, and path" {
    const note: Diagnostic = .{
        .path = "src/تحية.zig",
        .entry = .{ .severity = .information, .message = "مرحبا", .source = "Example", .code = "Note42" },
    };
    var filter: Filter = .{ .severities = .init(.{ .err = true, .information = true, .hint = true }) };
    for ([_][]const u8{ "", " تحية ", "مرحبا", "example", "NOTE42", "extension" }) |query| {
        filter.query = query;
        try std.testing.expect(filter.accepts(.extension, note));
    }
    filter.query = "not present";
    try std.testing.expect(!filter.accepts(.extension, note));
    filter.query = "";
    filter.severities.remove(.information);
    try std.testing.expect(!filter.accepts(.extension, note));
}

pub fn diskOffset(bytes: []const u8, point: Point) !usize {
    if (point.line == 0 or point.column == 0 or !std.unicode.utf8ValidateSlice(bytes)) return error.InvalidDiagnosticLocation;
    var row: usize = 1;
    var start: usize = 0;
    while (row < point.line) : (row += 1) {
        const end = std.mem.indexOfAnyPos(u8, bytes, start, "\r\n") orelse return error.InvalidDiagnosticLocation;
        start = end + 1;
        if (bytes[end] == '\r' and start < bytes.len and bytes[start] == '\n') start += 1;
    }
    const end = std.mem.indexOfAnyPos(u8, bytes, start, "\r\n") orelse bytes.len;
    if (point.column - 1 > end - start) return error.InvalidDiagnosticLocation;
    const offset = start + point.column - 1;
    if (offset < end and bytes[offset] & 0xc0 == 0x80) return error.InvalidDiagnosticLocation;
    return offset;
}

pub const max_batch = 100;
pub const max_sets = 40;
pub const max_visible = 100;
pub const Batch = struct {
    arena: std.heap.ArenaAllocator,
    key: Key,
    version: ?u64,
    rows: []const Diagnostic,
    limited: bool,
};

pub const Store = struct {
    a: std.mem.Allocator,
    sets: [max_sets]?Batch = @splat(null),
    limited: std.EnumSet(Owner) = .{},

    pub fn reset(self: *Store) void {
        inline for (std.enums.values(Owner)) |owner| self.clearOwner(owner);
    }

    pub fn clearOwner(self: *Store, owner: Owner) void {
        for (&self.sets) |*slot| {
            if (slot.*) |*set| {
                if (set.key.owner != owner) continue;
                set.arena.deinit();
                slot.* = null;
            }
        }
        self.limited.remove(owner);
    }

    pub fn forget(self: *Store, key: Key) void {
        for (&self.sets) |*slot| {
            if (slot.*) |*set| {
                if (!std.meta.eql(key, set.key)) continue;
                set.arena.deinit();
                slot.* = null;
                return;
            }
        }
    }

    pub fn clearExtension(self: *Store, owner: u64) void {
        for (&self.sets) |*slot| {
            if (slot.*) |*batch| {
                if (batch.key.owner != .extension or batch.key.extension != owner) continue;
                batch.arena.deinit();
                slot.* = null;
            }
        }
    }

    pub fn pruneExtensions(self: *Store, session: *const workspace.Session) void {
        for (&self.sets) |*slot| {
            if (slot.*) |*batch| {
                if (batch.key.owner != .extension) continue;
                const id: workspace.DocumentId = @enumFromInt(batch.key.resource orelse continue);
                if (session.view(id)) |view| {
                    if (view.revision == batch.version and !view.external_changed) continue;
                } else |_| {}
                batch.arena.deinit();
                slot.* = null;
            }
        }
    }

    /// Keep empty versioned batches as ordering watermarks until the document
    /// closes, so a late report cannot resurrect cleared diagnostics.
    pub fn replace(self: *Store, key: Key, version: ?u64, rows: []const Diagnostic, limited: bool) !bool {
        var vacant: ?*?Batch = null;
        for (&self.sets) |*slot| {
            if (slot.*) |set| {
                if (!std.meta.eql(key, set.key)) continue;
                if (set.version) |current| {
                    if (version == null or version.? < current) return false;
                }
                vacant = slot;
                break;
            } else if (vacant == null) vacant = slot;
        }
        const slot = vacant orelse {
            self.limited.insert(key.owner);
            return error.DiagnosticCapacity;
        };
        var arena: std.heap.ArenaAllocator = .init(self.a);
        errdefer arena.deinit();
        const a = arena.allocator();
        const copied = try a.alloc(Diagnostic, @min(rows.len, max_batch));
        for (rows[0..copied.len], copied) |row, *out| {
            out.* = row;
            out.path = try copy(a, row.path, 4096);
            out.entry.message = try copy(a, row.entry.message, 600);
            out.entry.source = try copy(a, row.entry.source, 64);
            out.entry.code = try copy(a, row.entry.code, 64);
        }
        if (slot.*) |*previous| previous.arena.deinit();
        slot.* = .{ .arena = arena, .key = key, .version = version, .rows = copied, .limited = limited or rows.len > copied.len };
        return true;
    }
};

fn copy(a: std.mem.Allocator, text: []const u8, limit: usize) ![]const u8 {
    if (!std.unicode.utf8ValidateSlice(text)) return a.dupe(u8, "Invalid text");
    var end = @min(text.len, limit);
    while (end < text.len and text[end] & 0xc0 == 0x80) end -= 1;
    return a.dupe(u8, text[0..end]);
}

pub fn ownerName(owner: Owner) []const u8 {
    return switch (owner) {
        .build => "Zig Build",
        .zls => "ZLS",
        .clangd => "clangd",
        .rust_analyzer => "rust-analyzer",
        .gopls => "gopls",
        .sqllens => "SQLLens",
        .extension => "Extension",
    };
}

pub fn severityName(severity: Severity) []const u8 {
    return switch (severity) {
        .err => "Error",
        .warning => "Warning",
        .information => "Information",
        .hint => "Hint",
    };
}

test "an empty versioned set blocks old or unversioned replacement, and owner cleanup is isolated" {
    var store: Store = .{ .a = std.testing.allocator };
    defer store.reset();
    const live: Key = .{ .owner = .zls, .resource = 9 };
    const rows: []const Diagnostic = &.{.{ .path = "src/نص.zig", .entry = .{ .severity = .err, .message = "خطأ" } }};
    try std.testing.expect(try store.replace(live, 4, rows, false));
    try std.testing.expect(try store.replace(.{ .owner = .build }, null, rows, false));
    try std.testing.expect(try store.replace(live, 5, &.{}, false));
    try std.testing.expect(!try store.replace(live, 4, rows, false));
    try std.testing.expect(!try store.replace(live, null, rows, false));
    try std.testing.expectEqual(@as(usize, 0), store.sets[0].?.rows.len);
    store.clearOwner(.zls);
    try std.testing.expect(store.sets[0] == null);
    try std.testing.expectEqualStrings("خطأ", store.sets[1].?.rows[0].entry.message);
}

test "diagnostic floods are bounded before ownership is transferred" {
    var store: Store = .{ .a = std.testing.allocator };
    defer store.reset();
    const many = [_]Diagnostic{.{ .entry = .{ .message = "row", .severity = .hint } }} ** (max_batch + 3);
    try std.testing.expect(try store.replace(.{ .owner = .build }, null, &many, false));
    try std.testing.expect(store.sets[0].?.limited);
    try std.testing.expectEqual(@as(usize, max_batch), store.sets[0].?.rows.len);
}

test "disk diagnostics reject columns inside an Arabic scalar and honor CRLF" {
    try std.testing.expectEqual(@as(usize, 7), try diskOffset("a\r\nنص!", .{ .line = 2, .column = 5 }));
    try std.testing.expectError(error.InvalidDiagnosticLocation, diskOffset("a\r\nنص!", .{ .line = 2, .column = 4 }));
    try std.testing.expectError(error.InvalidDiagnosticLocation, diskOffset("a\r\nنص!", .{ .line = 3, .column = 1 }));
}
