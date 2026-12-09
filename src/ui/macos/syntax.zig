//! Convert source tokens to palette colors and viewport-relative byte ranges.
const std = @import("std");
const dvui = @import("dvui");
const roles = @import("ui").zig_highlight;
const c_highlight = @import("ui").c_highlight;
const rust_highlight = @import("ui").rust_highlight;
const go_highlight = @import("ui").go_highlight;
const theme = @import("theme.zig");

pub const Span = struct {
    start: usize,
    end: usize,
    color: dvui.Color,
    bold: bool = false,
    italic: bool = false,
};

pub const Language = enum {
    text,
    zig,
    zon,
    c,
    cpp,
    rust,
    go,
    json,
    markdown,
    yaml,
    sql,

    pub fn fromPath(path: []const u8) Language {
        if (c_highlight.Dialect.fromPath(path)) |dialect| return if (dialect == .c) .c else .cpp;
        if (rust_highlight.isSource(path)) return .rust;
        if (go_highlight.isSource(path)) return .go;
        const ext = std.fs.path.extension(path);
        const extensions = .{
            .{ ".zig", .zig },           .{ ".zon", .zon },  .{ ".json", .json }, .{ ".md", .markdown },
            .{ ".markdown", .markdown }, .{ ".yml", .yaml }, .{ ".yaml", .yaml }, .{ ".sql", .sql },
        };
        inline for (extensions) |entry| {
            if (std.ascii.eqlIgnoreCase(ext, entry[0])) return entry[1];
        }
        return .text;
    }

    pub fn usesZls(self: Language) bool {
        return self == .zig or self == .zon;
    }

    pub fn hasLanguageServer(self: Language) bool {
        return switch (self) {
            .zig, .zon, .c, .cpp, .rust, .go, .sql => true,
            else => false,
        };
    }

    pub fn cDialect(self: Language) ?c_highlight.Dialect {
        return switch (self) {
            .c => .c,
            .cpp => .cpp,
            else => null,
        };
    }

    pub fn name(self: Language) ?[]const u8 {
        return switch (self) {
            .text => null,
            .zig => "Zig",
            .zon => "ZON",
            .c => "C",
            .cpp => "C++",
            .rust => "Rust",
            .go => "Go",
            .json => "JSON",
            .markdown => "Markdown",
            .yaml => "YAML",
            .sql => "SQL",
        };
    }
};

pub fn spans(a: std.mem.Allocator, language: Language, bytes: []const u8) ![]Span {
    return switch (language) {
        .text => &.{},
        .zig, .zon => zigSpans(a, bytes),
        .markdown => markdownSpans(a, bytes),
        .json, .yaml, .sql => {
            const input = try literalRoles(a, language, bytes);
            defer a.free(input);
            return row(a, input, 0, bytes.len);
        },
        .c, .cpp => cStyledRow(a, language.cDialect().?, null, &.{}, 0, bytes),
        .rust, .go => {
            const input = if (language == .rust) try rust_highlight.lexical(a, bytes) else try go_highlight.lexical(a, bytes);
            defer a.free(input);
            return row(a, input, 0, bytes.len);
        },
    };
}

pub const Hover = struct {
    text: []const u8,
    highlights: []const Span = &.{},
};

/// Language servers can include code fences and inline code in plain-text hover replies.
/// Normalize the text while recording syntax spans in the displayed byte coordinates.
pub fn hover(a: std.mem.Allocator, language: Language, source: []const u8) !Hover {
    var text: std.ArrayList(u8) = .empty;
    var highlights: std.ArrayList(Span) = .empty;
    errdefer text.deinit(a);
    errdefer highlights.deinit(a);
    var lines = std.mem.splitScalar(u8, source, '\n');
    var fenced = false;
    var first_line = true;
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, std.mem.trimStart(u8, line, " "), "```")) {
            fenced = !fenced;
            continue;
        }
        if (text.items.len != 0) try text.append(a, '\n');
        const signature = (first_line or (language.usesZls() and std.mem.startsWith(u8, line, "(fn "))) and
            std.mem.indexOfScalar(u8, line, '`') == null and std.mem.indexOf(u8, line, "](") == null;
        if (fenced or signature) {
            try appendHoverCode(a, language, &text, &highlights, line, false);
        } else {
            var offset: usize = 0;
            var emphasis_end: ?usize = null;
            while (offset < line.len) {
                const rest = line[offset..];
                if (emphasis_end == offset) {
                    emphasis_end = null;
                    offset += 2;
                    continue;
                }
                if (emphasis_end == null and std.mem.startsWith(u8, rest, "**")) {
                    if (std.mem.indexOfPos(u8, line, offset + 2, "**")) |end| {
                        emphasis_end = end;
                        offset += 2;
                        continue;
                    }
                }
                if (rest[0] == '`') {
                    if (std.mem.indexOfScalarPos(u8, rest, 1, '`')) |end| {
                        try appendHoverCode(a, language, &text, &highlights, rest[1..end], false);
                        offset += end + 1;
                        continue;
                    }
                }
                if (rest[0] == '[' and (offset == 0 or line[offset - 1] != '!')) {
                    if (std.mem.indexOf(u8, rest, "](")) |end| {
                        const url = rest[end + 2 ..];
                        if (std.mem.startsWith(u8, url, "https://") or std.mem.startsWith(u8, url, "http://")) {
                            if (std.mem.indexOfScalar(u8, url, ')')) |close| {
                                const label = std.mem.trim(u8, rest[1..end], "`");
                                try appendHoverCode(a, language, &text, &highlights, label, true);
                                offset += end + 2 + close + 1;
                                continue;
                            }
                        }
                    }
                }
                if (language.usesZls() and rest[0] == '@' and rest.len > 1 and std.ascii.isAlphabetic(rest[1]) and
                    (offset == 0 or (!std.ascii.isAlphanumeric(line[offset - 1]) and line[offset - 1] != '_')))
                {
                    var end: usize = 2;
                    while (end < rest.len and (std.ascii.isAlphanumeric(rest[end]) or rest[end] == '_')) end += 1;
                    try appendHoverCode(a, language, &text, &highlights, rest[0..end], true);
                    offset += end;
                    continue;
                }
                try text.append(a, rest[0]);
                offset += 1;
            }
        }
        if (line.len != 0) first_line = false;
    }
    const displayed = try text.toOwnedSlice(a);
    errdefer a.free(displayed);
    return .{ .text = displayed, .highlights = try highlights.toOwnedSlice(a) };
}

fn appendHoverCode(a: std.mem.Allocator, language: Language, text: *std.ArrayList(u8), highlights: *std.ArrayList(Span), code: []const u8, whole_token: bool) !void {
    const start = text.items.len;
    try text.appendSlice(a, code);
    if (whole_token and std.mem.indexOfAny(u8, code, " \t") != null) return;
    const tokens = try spans(a, language, code);
    defer a.free(tokens);
    for (tokens) |token| {
        if (whole_token and (token.start != 0 or token.end != code.len)) continue;
        var shifted = token;
        shifted.start += start;
        shifted.end += start;
        try highlights.append(a, shifted);
    }
}

/// Keep the @ in front of the built-in name when painting right-to-left prose.
/// The accessible tooltip label still uses the original text.
pub fn isolateHoverBuiltins(a: std.mem.Allocator, line: Hover) !Hover {
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(a);
    const highlights = try a.dupe(Span, line.highlights);
    errdefer a.free(highlights);
    var end: usize = 0;
    for (highlights) |*span| {
        try text.appendSlice(a, line.text[end..span.start]);
        const run = line.text[span.start..span.end];
        const builtin = std.mem.startsWith(u8, run, "@");
        if (builtin) try text.appendSlice(a, "\u{2066}");
        end = span.end;
        span.start = text.items.len;
        try text.appendSlice(a, run);
        span.end = text.items.len;
        if (builtin) try text.appendSlice(a, "\u{2069}");
    }
    try text.appendSlice(a, line.text[end..]);
    return .{ .text = try text.toOwnedSlice(a), .highlights = highlights };
}

test "hover colors signatures and code references while preserving prose and UTF-8 offsets" {
    const a = std.testing.allocator;
    const source =
        \\@ptrCast(value: anytype) anytype
        \\
        \\شرح: return if [null](https://example.invalid/#null) and use @alignCast with `const`.
        \\```zig
        \\const address: usize = 0;
        \\```
    ;
    const expected =
        \\@ptrCast(value: anytype) anytype
        \\
        \\شرح: return if null and use @alignCast with const.
        \\const address: usize = 0;
    ;
    const content = try hover(a, .zig, source);
    defer a.free(content.text);
    defer a.free(content.highlights);
    try std.testing.expectEqualStrings(expected, content.text);
    const words = [_][]const u8{ "@ptrCast", "anytype", "anytype", "null", "@alignCast", "const", "const", "usize", "0" };
    const palette = theme.colors;
    const colors = [_]dvui.Color{ palette.code_builtin, palette.code_type, palette.code_type, palette.code_keyword, palette.code_builtin, palette.code_keyword, palette.code_keyword, palette.code_type, palette.code_number };
    try std.testing.expectEqual(words.len, content.highlights.len);
    for (content.highlights, words, colors) |span, word, expected_color| {
        try std.testing.expectEqualStrings(word, content.text[span.start..span.end]);
        try std.testing.expectEqual(expected_color, span.color);
    }
}

test "isolated Arabic hover code keeps the builtin highlight on the complete name" {
    const a = std.testing.allocator;
    const content = try hover(a, .zig, "يعرض `@ptrCast` هنا");
    defer a.free(content.text);
    defer a.free(content.highlights);
    const display = try isolateHoverBuiltins(a, content);
    defer a.free(display.text);
    defer a.free(display.highlights);
    try std.testing.expectEqualStrings("يعرض \u{2066}@ptrCast\u{2069} هنا", display.text);
    const span = display.highlights[0];
    try std.testing.expectEqualStrings("@ptrCast", display.text[span.start..span.end]);
    try std.testing.expectEqual(theme.colors.code_builtin, span.color);
}

test "Rust hover colors declaration fences after a crate path" {
    const a = std.testing.allocator;
    const content = try hover(a, .rust,
        \\sample::units
        \\
        \\```rust
        \\pub struct Meter {
        \\    pub reading: u32,
        \\}
        \\```
        \\
        \\A struct for a reading.
    );
    defer a.free(content.text);
    defer a.free(content.highlights);
    const expected = [_][]const u8{ "pub", "struct", "pub", "u32" };
    try std.testing.expectEqual(expected.len, content.highlights.len);
    for (content.highlights, expected) |span, token|
        try std.testing.expectEqualStrings(token, content.text[span.start..span.end]);
    try std.testing.expectEqual(theme.colors.code_keyword, content.highlights[0].color);
    try std.testing.expectEqual(theme.colors.code_type, content.highlights[3].color);
}

test "Go hover colors built-ins and types inside gopls code fences" {
    const a = std.testing.allocator;
    const content = try hover(a, .go, "```go\nfunc len(v Type) int\n```\n\nLength of a value.");
    defer a.free(content.text);
    defer a.free(content.highlights);
    try std.testing.expectEqualStrings("func len(v Type) int\n\nLength of a value.", content.text);
    try std.testing.expectEqual(@as(usize, 3), content.highlights.len);
    const builtin = content.highlights[1];
    try std.testing.expectEqualStrings("len", content.text[builtin.start..builtin.end]);
    try std.testing.expectEqual(theme.colors.code_builtin, builtin.color);
    try std.testing.expectEqual(theme.colors.code_type, content.highlights[2].color);
}

/// Lexical C-family tokens own keyword, string, comment and literal colors.
/// Semantic tokens supply colors for names in the remaining source.
pub fn cStyledRow(a: std.mem.Allocator, dialect: c_highlight.Dialect, document: ?[]const roles.Span, semantic: []const roles.Span, start: usize, bytes: []const u8) ![]Span {
    const end = start + bytes.len;
    if (document) |tokens| return styledRow(a, semantic, tokens, start, end);
    const tokens = try c_highlight.lexical(a, dialect, bytes);
    defer a.free(tokens);
    for (tokens) |*token| {
        token.start += start;
        token.end += start;
    }
    return styledRow(a, semantic, tokens, start, end);
}

fn zigSpans(a: std.mem.Allocator, bytes: []const u8) ![]Span {
    if (bytes.len == 0) return &.{};
    const line = try a.dupeZ(u8, bytes);
    defer a.free(line);
    const input = try roles.lexical(a, line);
    defer a.free(input);
    return row(a, input, 0, bytes.len);
}

fn markdownSpans(a: std.mem.Allocator, bytes: []const u8) ![]Span {
    const trimmed = std.mem.trimStart(u8, bytes, " ");
    const start = bytes.len - trimmed.len;
    const marker = std.mem.indexOfScalar(u8, trimmed, ' ') orelse trimmed.len;
    var result: std.ArrayList(Span) = .empty;
    errdefer result.deinit(a);
    if (marker >= 1 and marker <= 6 and marker < trimmed.len and std.mem.allEqual(u8, trimmed[0..marker], '#')) {
        try result.append(a, .{ .start = start, .end = bytes.len, .color = theme.colors.code_keyword, .bold = true });
    } else if (std.mem.startsWith(u8, trimmed, "```") or std.mem.startsWith(u8, trimmed, "~~~")) {
        try result.append(a, .{ .start = start, .end = bytes.len, .color = theme.colors.code_builtin });
    } else {
        var offset = start;
        while (std.mem.indexOfAnyPos(u8, bytes, offset, "[`")) |open| {
            const closing: u8 = if (bytes[open] == '`') '`' else ']';
            const close = std.mem.indexOfScalarPos(u8, bytes, open + 1, closing) orelse break;
            offset = close + 1;
            try result.append(a, .{ .start = open, .end = offset, .color = if (closing == '`') theme.colors.code_builtin else theme.colors.code_string });
        }
    }
    return result.toOwnedSlice(a);
}

pub fn sqlStyledRow(a: std.mem.Allocator, semantic: []const roles.Span, start: usize, bytes: []const u8) ![]Span {
    const lexical = try literalRoles(a, .sql, bytes);
    defer a.free(lexical);
    for (lexical) |*token| {
        token.start += start;
        token.end += start;
    }
    return styledRow(a, semantic, lexical, start, start + bytes.len);
}

fn literalRoles(a: std.mem.Allocator, language: Language, bytes: []const u8) ![]roles.Span {
    var result: std.ArrayList(roles.Span) = .empty;
    errdefer result.deinit(a);
    var cursor: usize = 0;
    while (cursor < bytes.len) {
        const start = cursor;
        const ch = bytes[start];
        cursor += 1;
        const kind: roles.Kind = kind: {
            if ((language == .yaml and ch == '#' and (start == 0 or std.ascii.isWhitespace(bytes[start - 1]))) or
                (language == .sql and std.mem.startsWith(u8, bytes[start..], "--")))
            {
                cursor = bytes.len;
                break :kind .comment;
            }
            if (ch == '"' or (language != .json and ch == '\'')) {
                cursor = quotedEnd(bytes, start, language);
                if ((language == .json or language == .yaml) and followsColon(bytes[cursor..], language)) break :kind .member;
                break :kind .string;
            }
            if (std.ascii.isDigit(ch) or (ch == '-' and cursor < bytes.len and std.ascii.isDigit(bytes[cursor]))) {
                cursor = numberEnd(bytes, cursor);
                break :kind .number;
            }
            if (!wordByte(ch)) continue;
            while (cursor < bytes.len and wordByte(bytes[cursor])) : (cursor += 1) {}
            if (language == .yaml and followsColon(bytes[cursor..], language)) break :kind .member;
            const word = bytes[start..cursor];
            if (std.ascii.eqlIgnoreCase(word, "true") or std.ascii.eqlIgnoreCase(word, "false") or std.ascii.eqlIgnoreCase(word, "null"))
                break :kind .keyword;
            if (language == .sql) {
                const keywords = [_][]const u8{
                    "select", "from",  "where",  "join",   "on",     "and",    "or",      "not",   "as",   "distinct",
                    "insert", "into",  "values", "update", "set",    "delete", "create",  "table", "drop", "alter",
                    "group",  "order", "by",     "limit",  "offset", "having", "union",   "case",  "when", "then",
                    "else",   "end",   "with",   "is",     "in",     "like",   "primary", "key",   "asc",  "desc",
                };
                for (keywords) |keyword| if (std.ascii.eqlIgnoreCase(word, keyword)) break :kind .keyword;
                for (sql_builtins) |builtin| if (std.ascii.eqlIgnoreCase(word, builtin)) break :kind .builtin;
                for (sql_types) |type_name| if (std.ascii.eqlIgnoreCase(word, type_name)) break :kind .type_name;
            }
            continue;
        };
        try result.append(a, .{ .start = start, .end = cursor, .kind = kind });
    }
    return result.toOwnedSlice(a);
}

const sql_builtins = [_][]const u8{
    "abs",   "avg",  "cast",  "coalesce", "concat",  "count", "date",  "length", "lower",
    "ltrim", "max",  "min",   "nullif",   "replace", "round", "rtrim", "substr", "substring",
    "sum",   "trim", "upper",
};

const sql_types = [_][]const u8{
    "bigint",  "blob", "boolean",  "char", "decimal",   "double",  "float", "int", "integer",
    "numeric", "real", "smallint", "text", "timestamp", "varchar",
};

test "SQL Lens hover keeps typed and built-in SQL colors after Markdown normalization" {
    const a = std.testing.allocator;
    const content = try hover(a, .sql, "```\nBIGINT\n```\n\n**`COUNT`** — function\n\n```sql\nCOUNT(*) → BIGINT\n```");
    defer a.free(content.text);
    defer a.free(content.highlights);
    try std.testing.expectEqualStrings("BIGINT\n\nCOUNT — function\n\nCOUNT(*) → BIGINT", content.text);
    const expected = [_]dvui.Color{ theme.colors.code_type, theme.colors.code_builtin, theme.colors.code_builtin, theme.colors.code_type };
    try std.testing.expectEqual(expected.len, content.highlights.len);
    for (content.highlights, expected) |span, expected_color| try std.testing.expectEqual(expected_color, span.color);
}

fn wordByte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_' or byte >= 0x80;
}

fn followsColon(bytes: []const u8, language: Language) bool {
    const tail = std.mem.trimStart(u8, bytes, " \t");
    if (!std.mem.startsWith(u8, tail, ":")) return false;
    return language == .json or tail.len == 1 or std.ascii.isWhitespace(tail[1]) or std.mem.indexOfScalar(u8, "[{", tail[1]) != null;
}

fn numberEnd(bytes: []const u8, start: usize) usize {
    var cursor = start;
    while (cursor < bytes.len and std.ascii.isDigit(bytes[cursor])) : (cursor += 1) {}
    if (cursor + 1 < bytes.len and bytes[cursor] == '.' and std.ascii.isDigit(bytes[cursor + 1])) {
        cursor += 1;
        while (cursor < bytes.len and std.ascii.isDigit(bytes[cursor])) : (cursor += 1) {}
    }
    if (cursor + 1 == bytes.len or cursor == bytes.len or (bytes[cursor] != 'e' and bytes[cursor] != 'E')) return cursor;
    var exponent = cursor + 1;
    if (bytes[exponent] == '+' or bytes[exponent] == '-') exponent += 1;
    if (exponent == bytes.len or !std.ascii.isDigit(bytes[exponent])) return cursor;
    while (exponent < bytes.len and std.ascii.isDigit(bytes[exponent])) : (exponent += 1) {}
    return exponent;
}

fn quotedEnd(bytes: []const u8, start: usize, language: Language) usize {
    const quote = bytes[start];
    var cursor = start + 1;
    while (cursor < bytes.len) {
        const byte = bytes[cursor];
        cursor += 1;
        if (cursor < bytes.len and ((language != .sql and quote == '"' and byte == '\\') or
            (language != .json and byte == quote and bytes[cursor] == quote)))
        {
            cursor += 1;
        } else if (byte == quote) return cursor;
    }
    return cursor;
}

pub fn row(a: std.mem.Allocator, input: []const roles.Span, start: usize, end: usize) ![]Span {
    if (start == end) return &.{};
    const first = std.sort.partitionPoint(roles.Span, input, start, before);
    const count = std.sort.partitionPoint(roles.Span, input[first..], end, startsBefore);
    const clipped = try a.alloc(Span, count);
    for (clipped, input[first..][0..count]) |*out, span| {
        out.* = .{ .start = @max(span.start, start) - start, .end = @min(span.end, end) - start, .color = color(span.kind) };
    }
    return clipped;
}

pub fn styledRow(a: std.mem.Allocator, lexical: []const roles.Span, semantic: []const roles.Span, start: usize, end: usize) ![]Span {
    const base = try row(a, lexical, start, end);
    errdefer a.free(base);
    const overlay = try row(a, semantic, start, end);
    defer a.free(overlay);
    if (overlay.len == 0) return base;

    var merged: std.ArrayList(Span) = .empty;
    errdefer merged.deinit(a);
    var index: usize = 0;
    for (overlay) |resolved| {
        while (index < base.len and base[index].end <= resolved.start) : (index += 1)
            try merged.append(a, base[index]);
        if (index < base.len and base[index].start < resolved.start) {
            try merged.append(a, .{ .start = base[index].start, .end = resolved.start, .color = base[index].color });
        }
        try merged.append(a, resolved);
        while (index < base.len and base[index].end <= resolved.end) : (index += 1) {}
        if (index < base.len) base[index].start = @max(base[index].start, resolved.end);
    }
    try merged.appendSlice(a, base[index..]);
    const result = try merged.toOwnedSlice(a);
    a.free(base);
    return result;
}

fn before(offset: usize, span: roles.Span) bool {
    return span.end <= offset;
}

fn startsBefore(offset: usize, span: roles.Span) bool {
    return span.start < offset;
}

fn color(kind: roles.Kind) dvui.Color {
    return switch (kind) {
        .keyword => theme.colors.code_keyword,
        .builtin => theme.colors.code_builtin,
        .function => theme.colors.code_function,
        .type_name => theme.colors.code_type,
        .number => theme.colors.code_number,
        .string => theme.colors.code_string,
        .comment => theme.colors.code_comment,
        .parameter => theme.colors.code_parameter,
        .member => theme.colors.code_member,
    };
}

test "clipped source keeps the original color spans after a Unicode prefix" {
    const source = "const msg = \"مرحبا\"; // تعليق";
    const a = std.testing.allocator;
    const input = try roles.lexical(a, source);
    defer a.free(input);
    const start = std.mem.indexOf(u8, source, "حبا").?;
    const visible = try row(a, input, start, source.len);
    defer a.free(visible);
    try std.testing.expectEqual(@as(usize, 2), visible.len);
    try std.testing.expectEqual(@as(usize, 0), visible[0].start);
    try std.testing.expectEqualStrings("حبا\"", source[start..][0..visible[0].end]);
    try std.testing.expectEqual(theme.colors.code_string, visible[0].color);
    try std.testing.expectEqualStrings("// تعليق", source[start..][visible[1].start..visible[1].end]);
}

test "common file highlights preserve Arabic byte ranges and quoted content" {
    const allocator = std.testing.allocator;
    const Case = struct { path: []const u8, text: []const u8, expected: []const []const u8 };
    const cases = [_]Case{
        .{ .path = "data.JSON", .text = "{\"عنوان\":\"أهلًا\",\"count\":42}", .expected = &.{ "\"عنوان\"", "\"أهلًا\"", "\"count\"", "42" } },
        .{ .path = "notes.markdown", .text = "## عنوان", .expected = &.{"## عنوان"} },
        .{ .path = "config.yml", .text = "عنوان: \"أهلًا # النص\" # تعليق", .expected = &.{ "عنوان", "\"أهلًا # النص\"", "# تعليق" } },
        .{ .path = "query.sql", .text = "SELECT 'أهلًا ''نص''' -- تعليق", .expected = &.{ "SELECT", "'أهلًا ''نص'''", "-- تعليق" } },
    };
    for (cases) |example| {
        const language = Language.fromPath(example.path);
        const result = try spans(allocator, language, example.text);
        defer allocator.free(result);
        try std.testing.expectEqual(example.expected.len, result.len);
        for (result, example.expected) |span, expected| {
            try std.testing.expectEqualStrings(expected, example.text[span.start..span.end]);
        }
    }
    try std.testing.expectEqual(Language.zon, Language.fromPath("build.zig.zon"));
}

test "semantic roles replace only the covered bytes of a visible source row" {
    const a = std.testing.allocator;
    const lexical: []const roles.Span = &.{
        .{ .start = 0, .end = 9, .kind = .function },
        .{ .start = 11, .end = 13, .kind = .keyword },
    };
    const semantic: []const roles.Span = &.{
        .{ .start = 2, .end = 4, .kind = .type_name },
        .{ .start = 6, .end = 12, .kind = .parameter },
    };
    const rendered = try styledRow(a, lexical, semantic, 1, 13);
    defer a.free(rendered);
    try std.testing.expectEqualSlices(Span, &.{
        .{ .start = 0, .end = 1, .color = theme.colors.code_function },
        .{ .start = 1, .end = 3, .color = theme.colors.code_type },
        .{ .start = 3, .end = 5, .color = theme.colors.code_function },
        .{ .start = 5, .end = 11, .color = theme.colors.code_parameter },
        .{ .start = 11, .end = 12, .color = theme.colors.code_keyword },
    }, rendered);
}

test "C keyword colors remain visible alongside clangd names" {
    const a = std.testing.allocator;
    const source = "struct Meter { int reading; };";
    const semantic: []const roles.Span = &.{
        .{ .start = 7, .end = 12, .kind = .type_name },
        .{ .start = 15, .end = 18, .kind = .type_name },
        .{ .start = 19, .end = 26, .kind = .member },
    };
    const tokens = try c_highlight.lexical(a, .cpp, source);
    defer a.free(tokens);
    const result = try cStyledRow(a, .cpp, tokens, semantic, 0, source);
    defer a.free(result);
    try std.testing.expectEqualSlices(Span, &.{
        .{ .start = 0, .end = 6, .color = theme.colors.code_keyword },
        .{ .start = 7, .end = 12, .color = theme.colors.code_type },
        .{ .start = 15, .end = 18, .color = theme.colors.code_keyword },
        .{ .start = 19, .end = 26, .color = theme.colors.code_member },
    }, result);
}
