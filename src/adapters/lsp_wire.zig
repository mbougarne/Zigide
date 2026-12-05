//! Keep LSP URI, position and capability rules at the protocol boundary.
const std = @import("std");
const Value = std.json.Value;

pub const Position = struct { line: u31 = 0, character: u31 = 0 };
pub const Range = struct { start: Position, end: Position };
pub const Encoding = enum { utf8, utf16 };
pub const Sync = enum { none, full, incremental };
pub const Save = enum { none, notification, text };
pub const Capabilities = struct {
    encoding: Encoding = .utf16,
    open_close: bool = false,
    change: Sync = .none,
    save: Save = .none,
    symbols: bool = false,
};

pub fn field(value: Value, name: []const u8) ?Value {
    return if (value == .object) value.object.get(name) else null;
}

pub fn capabilities(result: Value) !Capabilities {
    const caps = field(result, "capabilities") orelse return error.InvalidInitializeResult;
    if (caps != .object) return error.InvalidInitializeResult;
    var value: Capabilities = .{};
    if (field(caps, "positionEncoding")) |encoding| {
        if (encoding != .string) return error.InvalidInitializeResult;
        if (std.mem.eql(u8, encoding.string, "utf-8")) value.encoding = .utf8 else if (!std.mem.eql(u8, encoding.string, "utf-16")) return error.UnsupportedPositionEncoding;
    }
    if (field(caps, "textDocumentSync")) |sync| switch (sync) {
        .integer => {
            value.change = try syncKind(sync);
            value.open_close = value.change != .none;
        },
        .object => {
            if (field(sync, "openClose")) |enabled| value.open_close = try flag(enabled);
            if (field(sync, "change")) |change| value.change = try syncKind(change);
            if (field(sync, "save")) |save| switch (save) {
                .bool => value.save = if (save.bool) .notification else .none,
                .object => value.save = if (try flag(field(save, "includeText") orelse .{ .bool = false })) .text else .notification,
                else => return error.InvalidInitializeResult,
            };
        },
        else => return error.InvalidInitializeResult,
    };
    if (field(caps, "documentSymbolProvider")) |symbols| value.symbols = switch (symbols) {
        .object => true,
        .bool => symbols.bool,
        else => return error.InvalidInitializeResult,
    };
    return value;
}

fn flag(value: Value) !bool {
    if (value != .bool) return error.InvalidInitializeResult;
    return value.bool;
}

fn syncKind(value: Value) !Sync {
    if (value != .integer or value.integer < 0 or value.integer > 2) return error.InvalidInitializeResult;
    return @enumFromInt(value.integer);
}

pub fn fileUri(a: std.mem.Allocator, path: []const u8) ![]u8 {
    if (!std.fs.path.isAbsolute(path) or path[0] != '/' or std.mem.indexOfScalar(u8, path, 0) != null) return error.InvalidDocumentPath;
    const uri: std.Uri = .{ .scheme = "file", .host = .{ .raw = "" }, .path = .{ .raw = path } };
    return std.fmt.allocPrint(a, "{f}", .{uri});
}

pub fn endPosition(text: []const u8, encoding: Encoding) !Position {
    var result: Position = .{};
    var index: usize = 0;
    while (index < text.len) {
        if (text[index] == '\n' or text[index] == '\r') {
            if (text[index] == '\r' and index + 1 < text.len and text[index + 1] == '\n') index += 1;
            result.line += 1;
            result.character = 0;
            index += 1;
            continue;
        }
        const width = try std.unicode.utf8ByteSequenceLength(text[index]);
        if (index + width > text.len) return error.InvalidUtf8;
        const scalar = try std.unicode.utf8Decode(text[index..][0..width]);
        result.character += if (encoding == .utf8) width else if (scalar > 0xffff) @as(u31, 2) else 1;
        index += width;
    }
    return result;
}

/// A symbol check exposes a count only. Validate paths and ranges before
/// admitting each entry. No server result is applied to a workspace buffer.
pub fn countSymbols(value: Value, uri: []const u8, last: Position) !usize {
    if (value == .null) return 0;
    if (value != .array or value.array.items.len > 2048) return error.InvalidSymbolResult;
    for (value.array.items) |entry| {
        const name = field(entry, "name") orelse return error.InvalidSymbolResult;
        const kind = field(entry, "kind") orelse return error.InvalidSymbolResult;
        if (name != .string or name.string.len == 0 or kind != .integer or kind.integer < 1 or kind.integer > 26) return error.InvalidSymbolResult;
        if (field(entry, "location")) |location| {
            const resource = field(location, "uri") orelse return error.InvalidSymbolResult;
            if (resource != .string or !std.mem.eql(u8, resource.string, uri)) return error.InvalidSymbolResult;
            _ = try checkedRange(field(location, "range"), last);
        } else {
            const whole = try checkedRange(field(entry, "range"), last);
            const selected = try checkedRange(field(entry, "selectionRange"), last);
            if (before(selected.start, whole.start) or before(whole.end, selected.end)) return error.InvalidSymbolResult;
        }
    }
    return value.array.items.len;
}

fn checkedRange(raw: ?Value, last: Position) !Range {
    const value = raw orelse return error.InvalidSymbolResult;
    const start = try position(field(value, "start"));
    const end = try position(field(value, "end"));
    if (before(end, start) or before(last, end)) return error.InvalidSymbolResult;
    return .{ .start = start, .end = end };
}

fn position(raw: ?Value) !Position {
    const value = raw orelse return error.InvalidSymbolResult;
    return .{
        .line = try coordinate(field(value, "line")),
        .character = try coordinate(field(value, "character")),
    };
}

fn coordinate(raw: ?Value) !u31 {
    const value = raw orelse return error.InvalidSymbolResult;
    if (value != .integer or value.integer < 0 or value.integer > std.math.maxInt(u31)) return error.InvalidSymbolResult;
    return @intCast(value.integer);
}

fn before(first: Position, second: Position) bool {
    return first.line < second.line or (first.line == second.line and first.character < second.character);
}

/// Bound nested JSON values before handing them to the generic decoder.
pub fn withinDepth(bytes: []const u8) bool {
    var depth: usize = 0;
    var in_string = false;
    var escape = false;
    for (bytes) |byte| {
        if (in_string) {
            if (escape) escape = false else if (byte == '\\') {
                escape = true;
            } else if (byte == '"') in_string = false;
            continue;
        }
        switch (byte) {
            '"' => in_string = true,
            '[', '{' => {
                depth += 1;
                if (depth > 64) return false;
            },
            ']', '}' => depth -|= 1,
            else => {},
        }
    }
    return true;
}

test "Arabic UTF-8 and UTF-16 positions account for CRLF and surrogate pairs" {
    try std.testing.expectEqual(Position{ .line = 2, .character = 6 }, try endPosition("a\r\nb\rن😀", .utf8));
    try std.testing.expectEqual(Position{ .line = 2, .character = 3 }, try endPosition("a\r\nb\rن😀", .utf16));
    const a = std.testing.allocator;
    const uri = try fileUri(a, "/work space/نص #.zig");
    defer a.free(uri);
    try std.testing.expectEqualStrings("file:///work%20space/%D9%86%D8%B5%20%23.zig", uri);
}

test "malformed and oversized protocol structures are rejected" {
    try std.testing.expect(!withinDepth(&([_]u8{'['} ** 65)));
    try std.testing.expect(withinDepth("{\"text\":\"[{\\\"\\\\[\"}"));
    const a = std.testing.allocator;
    var parsed = try std.json.parseFromSlice(Value, a, "{\"capabilities\":{\"positionEncoding\":false}}", .{});
    defer parsed.deinit();
    try std.testing.expectError(error.InvalidInitializeResult, capabilities(parsed.value));
    var symbols = try std.json.parseFromSlice(Value, a, "[{\"name\":\"x\",\"kind\":13,\"location\":{\"uri\":\"file:///elsewhere\",\"range\":{}}}]", .{});
    defer symbols.deinit();
    try std.testing.expectError(error.InvalidSymbolResult, countSymbols(symbols.value, "file:///work/x.zig", .{ .line = 1 }));
}
