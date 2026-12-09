//! Keep LSP URI, position and capability rules at the protocol boundary.
const std = @import("std");
const Value = std.json.Value;
const HighlightKind = @import("ports").SourceHighlight.Kind;

pub const Position = struct { line: u31 = 0, character: u31 = 0 };
pub const Range = struct { start: Position, end: Position };
pub const Encoding = enum { utf8, utf16 };
pub const Sync = enum { none, full, incremental };
pub const Save = enum { none, notification, text };
pub const Feature = enum {
    completion,
    hover,
    definition,
    references,
    formatting,
    document_symbols,
    workspace_symbols,

    pub fn method(self: Feature) []const u8 {
        return switch (self) {
            .completion => "textDocument/completion",
            .hover => "textDocument/hover",
            .definition => "textDocument/definition",
            .references => "textDocument/references",
            .formatting => "textDocument/formatting",
            .document_symbols => "textDocument/documentSymbol",
            .workspace_symbols => "workspace/symbol",
        };
    }

    fn provider(self: Feature) []const u8 {
        return switch (self) {
            .completion => "completionProvider",
            .hover => "hoverProvider",
            .definition => "definitionProvider",
            .references => "referencesProvider",
            .formatting => "documentFormattingProvider",
            .document_symbols => "documentSymbolProvider",
            .workspace_symbols => "workspaceSymbolProvider",
        };
    }
};

pub const SemanticProvider = struct {
    mode: enum { full, range },
    legend: [64]?HighlightKind = @splat(null),
    length: usize = 0,

    fn read(provider: Value) ?SemanticProvider {
        const legend = field(provider, "legend") orelse return null;
        const names = field(legend, "tokenTypes") orelse return null;
        if (names != .array or names.array.items.len == 0 or names.array.items.len > 64) return null;
        var result: SemanticProvider = .{
            .mode = if (option(provider, "full")) .full else if (option(provider, "range")) .range else return null,
            .length = names.array.items.len,
        };
        for (names.array.items, 0..) |name, index| {
            if (name != .string) return null;
            result.legend[index] = roles.get(name.string);
        }
        return result;
    }

    fn option(provider: Value, name: []const u8) bool {
        const value = field(provider, name) orelse return false;
        return value == .object or (value == .bool and value.bool);
    }

    const roles = std.StaticStringMap(HighlightKind).initComptime(.{
        .{ "namespace", .type_name },   .{ "type", .type_name },      .{ "class", .type_name },
        .{ "struct", .type_name },      .{ "enum", .type_name },      .{ "typeParameter", .type_name },
        .{ "errorTag", .type_name },    .{ "parameter", .parameter }, .{ "enumMember", .member },
        .{ "function", .function },     .{ "method", .function },     .{ "builtin", .builtin },
        .{ "builtinType", .type_name }, .{ "interface", .type_name }, .{ "macro", .builtin },
        .{ "property", .member },
    });
};

pub const Capabilities = struct {
    encoding: Encoding = .utf16,
    open_close: bool = false,
    change: Sync = .none,
    save: Save = .none,
    features: std.EnumSet(Feature) = .{},
    semantic: ?SemanticProvider = null,
    inlay_hints: bool = false,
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
    inline for (std.meta.fields(Feature)) |feature| {
        const key: Feature = @enumFromInt(feature.value);
        if (field(caps, key.provider())) |provider| switch (provider) {
            .object => value.features.insert(key),
            .bool => if (provider.bool) value.features.insert(key),
            else => return error.InvalidInitializeResult,
        };
    }
    if (field(caps, "semanticTokensProvider")) |provider| value.semantic = SemanticProvider.read(provider);
    if (field(caps, "inlayHintProvider")) |provider| value.inlay_hints = provider == .object or (provider == .bool and provider.bool);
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

/// Move through UTF-8 source in wire order without rescanning earlier lines.
pub const ByteCursor = struct {
    position: Position = .{},
    index: usize = 0,

    pub fn advance(self: *ByteCursor, bytes: []const u8, encoding: Encoding, target: Position) !usize {
        while (true) {
            if (self.position.line == target.line and self.position.character == target.character) return self.index;
            if (self.index == bytes.len or before(target, self.position)) return error.InvalidLanguageRange;
            const byte = bytes[self.index];
            if (byte == '\n' or byte == '\r') {
                if (self.position.line == target.line) return error.InvalidLanguageRange;
                if (byte == '\r' and self.index + 1 < bytes.len and bytes[self.index + 1] == '\n') self.index += 1;
                self.index += 1;
                self.position.line += 1;
                self.position.character = 0;
                continue;
            }
            const width = try std.unicode.utf8ByteSequenceLength(byte);
            if (self.index + width > bytes.len) return error.InvalidLanguageRange;
            const scalar = try std.unicode.utf8Decode(bytes[self.index..][0..width]);
            self.position.character += if (encoding == .utf8) width else if (scalar > 0xffff) @as(u31, 2) else 1;
            self.index += width;
        }
    }
};

pub fn position(raw: ?Value) !Position {
    const value = raw orelse return error.InvalidLanguageRange;
    return .{
        .line = try coordinate(field(value, "line")),
        .character = try coordinate(field(value, "character")),
    };
}

fn coordinate(raw: ?Value) !u31 {
    const value = raw orelse return error.InvalidLanguageRange;
    if (value != .integer or value.integer < 0 or value.integer > std.math.maxInt(u31)) return error.InvalidLanguageRange;
    return @intCast(value.integer);
}

pub fn range(value: Value) !Range {
    const start = try position(field(value, "start"));
    const end = try position(field(value, "end"));
    if (before(end, start)) return error.InvalidLanguageRange;
    return .{ .start = start, .end = end };
}

pub fn before(first: Position, second: Position) bool {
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
}

test "explicitly unsupported and absent providers remain disabled" {
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator,
        \\{"capabilities":{"hoverProvider":{},"definitionProvider":false,"documentSymbolProvider":true}}
    , .{});
    defer parsed.deinit();
    const result = try capabilities(parsed.value);
    try std.testing.expect(result.features.contains(.hover));
    try std.testing.expect(result.features.contains(.document_symbols));
    try std.testing.expect(!result.features.contains(.definition));
    try std.testing.expect(!result.features.contains(.workspace_symbols));
}
