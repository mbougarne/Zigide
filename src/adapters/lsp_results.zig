const std = @import("std");
const wire = @import("lsp_wire.zig");
const Value = std.json.Value;
const field = wire.field;

pub const Edit = struct { start: usize, end: usize, inserted: []const u8 };
pub const Span = struct { start: usize, end: usize };
pub const Location = struct { path: []const u8, range: wire.Range };
pub const Item = struct {
    label: []const u8,
    kind: []const u8 = "",
    location: ?Location = null,
    edits: []const Edit = &.{},
};
pub const Result = union(enum) {
    items: struct { entries: []const Item, limited: bool = false, excluded: usize = 0 },
    hover: struct { text: []const u8, span: Span },
    formatting: []const Edit,
    empty,
};
pub const max_items = 100;
const max_edit_bytes = 128 * 1024;
const max_edits = 128;
const invalid = error.InvalidLanguageResult;

pub const Context = struct {
    root: []const u8,
    path: []const u8,
    bytes: []const u8,
    caret: usize,
    encoding: wire.Encoding,
};

pub fn read(a: std.mem.Allocator, feature: wire.Feature, value: Value, ctx: Context) !Result {
    if (value == .null) return .empty;
    switch (feature) {
        .hover => {
            const range = if (field(value, "range")) |raw| try span(ctx.bytes, ctx.encoding, try wire.range(raw)) else Span{ .start = ctx.caret, .end = ctx.caret };
            if (ctx.caret < range.start or ctx.caret > range.end) return invalid;
            var message: std.ArrayList(u8) = .empty;
            const contents = field(value, "contents") orelse return invalid;
            if (contents == .array) {
                for (contents.array.items) |part| {
                    if (message.items.len != 0 and message.items.len < 4096) try message.append(a, '\n');
                    try appendHover(a, &message, part);
                    if (message.items.len >= 4096) break;
                }
            } else try appendHover(a, &message, contents);
            if (message.items.len == 0) return .empty;
            return .{ .hover = .{ .text = message.items, .span = range } };
        },
        .formatting => {
            if (value != .array) return invalid;
            return .{ .formatting = try editList(a, value.array.items, ctx, null) };
        },
        else => {},
    }

    var builder: Items = .{ .a = a, .ctx = ctx };
    if (feature == .definition and value == .object) {
        try builder.add(feature, value, 0);
    } else {
        const list = if (feature == .completion and value == .object) field(value, "items") orelse return invalid else value;
        if (list != .array) return invalid;
        for (list.array.items) |entry| {
            if (builder.visited == max_items) {
                builder.limited = true;
                break;
            }
            try builder.add(feature, entry, 0);
        }
    }
    return .{ .items = .{ .entries = builder.entries.items, .limited = builder.limited, .excluded = builder.excluded } };
}

const Items = struct {
    a: std.mem.Allocator,
    ctx: Context,
    entries: std.ArrayList(Item) = .empty,
    limited: bool = false,
    excluded: usize = 0,
    visited: usize = 0,

    fn add(self: *Items, feature: wire.Feature, value: Value, depth: usize) !void {
        if (self.visited == max_items or depth == 24) {
            self.limited = true;
            return;
        }
        self.visited += 1;
        const item: Item = switch (feature) {
            .completion => completion(self.a, value, self.ctx) catch |err| switch (err) {
                error.UnsupportedCompletion => {
                    self.excluded += 1;
                    return;
                },
                else => return err,
            },
            .definition, .references => .{ .label = "", .location = try location(self.a, value, self.ctx.root) },
            .document_symbols, .workspace_symbols => try symbol(self.a, feature, value, self.ctx),
            else => unreachable,
        };
        if (item.location == null and feature != .completion) {
            self.excluded += 1;
            return;
        }
        try self.entries.append(self.a, item);
        if (feature == .document_symbols) if (field(value, "children")) |children| {
            if (children != .array) return invalid;
            for (children.array.items) |child| {
                if (self.visited == max_items) {
                    self.limited = true;
                    break;
                }
                try self.add(feature, child, depth + 1);
            }
        };
    }
};

fn appendHover(a: std.mem.Allocator, out: *std.ArrayList(u8), value: Value) !void {
    const raw = if (value == .string) value else field(value, "value") orelse return invalid;
    if (raw != .string or !std.unicode.utf8ValidateSlice(raw.string)) return invalid;
    var iterator = (std.unicode.Utf8View.initUnchecked(raw.string)).iterator();
    while (iterator.nextCodepointSlice()) |scalar| {
        if (out.items.len + scalar.len > 4096) break;
        if (scalar.len == 1 and std.ascii.isControl(scalar[0]) and scalar[0] != '\n' and scalar[0] != '\t') continue;
        try out.appendSlice(a, scalar);
    }
}

fn string(raw: ?Value, limit: usize) ![]const u8 {
    const value = raw orelse return invalid;
    if (value != .string or value.string.len > limit or !std.unicode.utf8ValidateSlice(value.string) or std.mem.indexOfScalar(u8, value.string, 0) != null) return invalid;
    return value.string;
}

fn label(a: std.mem.Allocator, raw: ?Value) ![]const u8 {
    const value = try string(raw, 512);
    if (value.len == 0) return invalid;
    for (value) |byte| if (std.ascii.isControl(byte)) return invalid;
    return a.dupe(u8, value);
}

fn identifierByte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_';
}

fn completion(a: std.mem.Allocator, value: Value, ctx: Context) !Item {
    const name = try label(a, field(value, "label"));
    if (field(value, "insertTextFormat")) |format| {
        if (format != .integer) return invalid;
        if (format.integer != 1) return error.UnsupportedCompletion;
    }
    const primary: Edit = if (field(value, "textEdit")) |raw| result: {
        const at = try wire.range(field(raw, "range") orelse return invalid);
        if (at.start.line != at.end.line) return invalid;
        const offsets = try span(ctx.bytes, ctx.encoding, at);
        if (ctx.caret < offsets.start or ctx.caret > offsets.end) return invalid;
        break :result .{ .start = offsets.start, .end = offsets.end, .inserted = try string(field(raw, "newText"), max_edit_bytes) };
    } else result: {
        var start = ctx.caret;
        while (start > 0 and identifierByte(ctx.bytes[start - 1])) start -= 1;
        var end = ctx.caret;
        while (end < ctx.bytes.len and identifierByte(ctx.bytes[end])) end += 1;
        break :result .{ .start = start, .end = end, .inserted = if (field(value, "insertText")) |text| try string(text, max_edit_bytes) else name };
    };
    const more: []const Value = if (field(value, "additionalTextEdits")) |extra|
        if (extra == .array) extra.array.items else return invalid
    else
        &.{};
    return .{ .label = name, .edits = try editList(a, more, ctx, primary) };
}

fn editList(a: std.mem.Allocator, values: []const Value, ctx: Context, primary: ?Edit) ![]const Edit {
    if (values.len + @intFromBool(primary != null) > max_edits) return invalid;
    const edits = try a.alloc(Edit, values.len + @intFromBool(primary != null));
    for (values, edits[0..values.len]) |value, *edit| {
        const offsets = try span(ctx.bytes, ctx.encoding, try wire.range(field(value, "range") orelse return invalid));
        edit.* = .{ .start = offsets.start, .end = offsets.end, .inserted = try string(field(value, "newText"), max_edit_bytes) };
    }
    if (primary) |edit| edits[values.len] = edit;
    std.mem.sort(Edit, edits, {}, struct {
        fn less(_: void, left: Edit, right: Edit) bool {
            return left.start < right.start;
        }
    }.less);
    var length: usize = 0;
    for (edits, 0..) |*edit, i| {
        if (i > 0 and (edit.start < edits[i - 1].end or edit.start == edits[i - 1].start)) return invalid;
        length += edit.inserted.len;
        if (length > max_edit_bytes) return invalid;
        edit.inserted = try a.dupe(u8, edit.inserted);
    }
    return edits;
}

fn symbol(a: std.mem.Allocator, feature: wire.Feature, value: Value, ctx: Context) !Item {
    const name = try label(a, field(value, "name"));
    const kind = field(value, "kind") orelse return invalid;
    const kinds = [_][]const u8{
        "File",        "Module",         "Namespace", "Package",  "Class",    "Method",      "Property", "Field",
        "Constructor", "Enum",           "Interface", "Function", "Variable", "Constant",    "String",   "Number",
        "Boolean",     "Array",          "Object",    "Key",      "Null",     "Enum member", "Struct",   "Event",
        "Operator",    "Type parameter",
    };
    if (kind != .integer or kind.integer < 1 or kind.integer > kinds.len) return invalid;
    var target: ?Location = null;
    if (field(value, "location")) |raw| {
        target = try location(a, raw, ctx.root);
        if (feature == .document_symbols) if (target) |found| {
            if (!std.mem.eql(u8, found.path, ctx.path)) return invalid;
            _ = try span(ctx.bytes, ctx.encoding, found.range);
        };
    } else if (feature == .document_symbols) {
        const whole = try wire.range(field(value, "range") orelse return invalid);
        const selection = try wire.range(field(value, "selectionRange") orelse return invalid);
        if (wire.before(selection.start, whole.start) or wire.before(whole.end, selection.end)) return invalid;
        _ = try span(ctx.bytes, ctx.encoding, whole);
        _ = try span(ctx.bytes, ctx.encoding, selection);
        target = .{ .path = try a.dupe(u8, ctx.path), .range = selection };
    } else return invalid;
    return .{ .label = name, .kind = kinds[@intCast(kind.integer - 1)], .location = target };
}

fn location(a: std.mem.Allocator, value: Value, root: []const u8) !?Location {
    const link = field(value, "targetUri");
    const uri = try string(link orelse field(value, "uri"), 4096);
    const at = try wire.range(field(value, if (link != null) "targetSelectionRange" else "range") orelse return invalid);
    if (!std.mem.startsWith(u8, uri, "file:///")) return null;
    var decoded: std.ArrayList(u8) = .empty;
    var i: usize = "file://".len;
    while (i < uri.len) : (i += 1) {
        const byte = uri[i];
        if (byte == '#' or byte == '?') return invalid;
        if (byte == '%') {
            if (i + 2 >= uri.len) return invalid;
            const high = std.fmt.charToDigit(uri[i + 1], 16) catch return invalid;
            const low = std.fmt.charToDigit(uri[i + 2], 16) catch return invalid;
            const decoded_byte = high * 16 + low;
            if (decoded_byte == '/' or decoded_byte == 0) return invalid;
            try decoded.append(a, decoded_byte);
            i += 2;
        } else try decoded.append(a, byte);
    }
    const path = decoded.items;
    if (!std.unicode.utf8ValidateSlice(path)) return invalid;
    var parts = std.mem.splitScalar(u8, path[1..], '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return invalid;
        for (part) |byte| if (std.ascii.isControl(byte)) return invalid;
    }
    const prefix = if (std.mem.endsWith(u8, root, "/")) root[0 .. root.len - 1] else root;
    if (!std.mem.startsWith(u8, path, prefix) or path.len <= prefix.len + 1 or path[prefix.len] != '/') return null;
    return .{ .path = path, .range = at };
}

pub fn span(bytes: []const u8, encoding: wire.Encoding, value: wire.Range) !Span {
    return .{ .start = try offset(bytes, encoding, value.start), .end = try offset(bytes, encoding, value.end) };
}

fn offset(bytes: []const u8, encoding: wire.Encoding, target: wire.Position) !usize {
    var at: wire.Position = .{};
    var index: usize = 0;
    while (index < bytes.len) {
        if (at.line == target.line and at.character == target.character) return index;
        if (wire.before(target, at)) return invalid;
        if (bytes[index] == '\n' or bytes[index] == '\r') {
            if (at.line == target.line) return invalid;
            if (bytes[index] == '\r' and index + 1 < bytes.len and bytes[index + 1] == '\n') index += 1;
            index += 1;
            at.line += 1;
            at.character = 0;
            continue;
        }
        const width = try std.unicode.utf8ByteSequenceLength(bytes[index]);
        if (index + width > bytes.len) return invalid;
        const scalar = try std.unicode.utf8Decode(bytes[index..][0..width]);
        at.character += if (encoding == .utf8) width else if (scalar > 0xffff) @as(u31, 2) else 1;
        index += width;
    }
    if (at.line == target.line and at.character == target.character) return index;
    return invalid;
}

test "completion converts UTF-16 ranges, includes additional edits, and ignores snippets" {
    const a = std.testing.allocator;
    const json =
        \\{"items":[{"label":"message","textEdit":{"newText":"message","range":{"start":{"line":0,"character":3},"end":{"line":0,"character":5}}},
        \\"additionalTextEdits":[{"newText":"// تعليق\n","range":{"start":{"line":1,"character":0},"end":{"line":1,"character":0}}}]},
        \\{"label":"snippet","insertTextFormat":2,"insertText":"${1:value}"}]}
    ;
    const parsed = try std.json.parseFromSlice(Value, a, json, .{});
    defer parsed.deinit();
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const result = try read(arena.allocator(), .completion, parsed.value, .{
        .root = "/work",
        .path = "/work/نص.zig",
        .bytes = "ن😀me\r\n",
        .caret = 8,
        .encoding = .utf16,
    });
    try std.testing.expectEqual(@as(usize, 1), result.items.excluded);
    const edits = result.items.entries[0].edits;
    try std.testing.expectEqual(@as(usize, 2), edits.len);
    try std.testing.expectEqualDeep(Edit{ .start = 6, .end = 8, .inserted = "message" }, edits[0]);
    try std.testing.expectEqualDeep(Edit{ .start = 10, .end = 10, .inserted = "// تعليق\n" }, edits[1]);
}

test "formatting rejects the whole batch when one edit overlaps or splits a scalar" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const ctx: Context = .{ .root = "/work", .path = "/work/a.zig", .bytes = "😀 abc", .caret = 0, .encoding = .utf16 };
    for ([_][]const u8{
        \\[{"newText":"z","range":{"start":{"line":0,"character":1},"end":{"line":0,"character":2}}}]
        ,
        \\[{"newText":"x","range":{"start":{"line":0,"character":2},"end":{"line":0,"character":4}}},
        \\ {"newText":"y","range":{"start":{"line":0,"character":3},"end":{"line":0,"character":4}}}]
        ,
    }) |json| {
        const parsed = try std.json.parseFromSlice(Value, a, json, .{});
        defer parsed.deinit();
        try std.testing.expectError(invalid, read(arena.allocator(), .formatting, parsed.value, ctx));
    }
}

test "references are capped and decoded without admitting outside locations" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const alloc = arena.allocator();
    const ctx: Context = .{ .root = "/work", .path = "/work/نص.zig", .bytes = "abc", .caret = 0, .encoding = .utf8 };
    const outside = try std.json.parseFromSlice(Value, a,
        \\{"uri":"file:///work-other/file.zig","range":{"start":{"line":0,"character":0},"end":{"line":0,"character":3}}}
    , .{});
    defer outside.deinit();
    const inside = try std.json.parseFromSlice(Value, a,
        \\{"uri":"file:///work/%D9%86%D8%B5.zig","range":{"start":{"line":0,"character":0},"end":{"line":0,"character":3}}}
    , .{});
    defer inside.deinit();
    var list = std.array_list.Managed(Value).init(alloc);
    try list.append(outside.value);
    try list.appendNTimes(inside.value, max_items + 1);
    const result = try read(alloc, .references, .{ .array = list }, ctx);
    try std.testing.expect(result.items.limited);
    try std.testing.expectEqual(@as(usize, 1), result.items.excluded);
    try std.testing.expectEqual(@as(usize, max_items - 1), result.items.entries.len);
    try std.testing.expectEqualStrings("/work/نص.zig", result.items.entries[0].location.?.path);

    const bad = try std.json.parseFromSlice(Value, a,
        \\{"uri":"file:///work/%2E%2e/file.zig","range":{"start":{"line":0,"character":0},"end":{"line":0,"character":3}}}
    , .{});
    defer bad.deinit();
    try std.testing.expectError(invalid, read(alloc, .definition, bad.value, ctx));
}

test "hover is bounded literal text, while null and invalid ranges stay distinct" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const ctx: Context = .{ .root = "/work", .path = "/work/نص.zig", .bytes = "أ", .caret = 0, .encoding = .utf8 };
    const parsed = try std.json.parseFromSlice(Value, a,
        \\{"contents":{"kind":"markdown","value":"![image](https://example.invalid/logo)\u0000\nأهلًا"}}
    , .{});
    defer parsed.deinit();
    const result = try read(arena.allocator(), .hover, parsed.value, ctx);
    try std.testing.expectEqualStrings("![image](https://example.invalid/logo)\nأهلًا", result.hover.text);
    try std.testing.expectEqual(Result.empty, try read(arena.allocator(), .hover, .null, ctx));
    const malformed = try std.json.parseFromSlice(Value, a,
        \\{"contents":"text","range":{"start":{"line":0,"character":1},"end":{"line":0,"character":2}}}
    , .{});
    defer malformed.deinit();
    try std.testing.expectError(invalid, read(arena.allocator(), .hover, malformed.value, ctx));
}
