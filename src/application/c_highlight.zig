//! C and C++ lexical styles in original UTF-8 byte coordinates.
const std = @import("std");
const ports = @import("ports");
pub const Dialect = ports.CFamily;
const Span = ports.SourceHighlight;

const common = std.StaticStringMap(void).initComptime(.{
    .{"alignas"},   .{"alignof"},  .{"auto"},         .{"bool"},  .{"break"},   .{"case"},   .{"char"},     .{"const"},
    .{"constexpr"}, .{"continue"}, .{"default"},      .{"do"},    .{"double"},  .{"else"},   .{"enum"},     .{"extern"},
    .{"false"},     .{"float"},    .{"for"},          .{"goto"},  .{"if"},      .{"inline"}, .{"int"},      .{"long"},
    .{"nullptr"},   .{"register"}, .{"return"},       .{"short"}, .{"signed"},  .{"sizeof"}, .{"static"},   .{"static_assert"},
    .{"struct"},    .{"switch"},   .{"thread_local"}, .{"true"},  .{"typedef"}, .{"union"},  .{"unsigned"}, .{"void"},
    .{"volatile"},  .{"while"},
});

const c_keywords = std.StaticStringMap(void).initComptime(.{
    .{"restrict"}, .{"typeof"},     .{"typeof_unqual"}, .{"_Alignas"},       .{"_Alignof"},      .{"_Atomic"},
    .{"_BitInt"},  .{"_Bool"},      .{"_Complex"},      .{"_Decimal32"},     .{"_Decimal64"},    .{"_Decimal128"},
    .{"_Generic"}, .{"_Imaginary"}, .{"_Noreturn"},     .{"_Static_assert"}, .{"_Thread_local"},
});

const cpp_keywords = std.StaticStringMap(void).initComptime(.{
    .{"and"},       .{"and_eq"},     .{"asm"},       .{"bitand"},    .{"bitor"},            .{"catch"},    .{"char8_t"},     .{"char16_t"},
    .{"char32_t"},  .{"class"},      .{"co_await"},  .{"co_return"}, .{"co_yield"},         .{"compl"},    .{"concept"},     .{"consteval"},
    .{"constinit"}, .{"const_cast"}, .{"decltype"},  .{"delete"},    .{"dynamic_cast"},     .{"explicit"}, .{"export"},      .{"friend"},
    .{"mutable"},   .{"namespace"},  .{"new"},       .{"noexcept"},  .{"not"},              .{"not_eq"},   .{"operator"},    .{"or"},
    .{"or_eq"},     .{"private"},    .{"protected"}, .{"public"},    .{"reinterpret_cast"}, .{"requires"}, .{"static_cast"}, .{"template"},
    .{"this"},      .{"throw"},      .{"try"},       .{"typeid"},    .{"typename"},         .{"using"},    .{"virtual"},     .{"wchar_t"},
    .{"xor"},       .{"xor_eq"},
});

pub fn lexical(a: std.mem.Allocator, dialect: Dialect, source: []const u8) ![]Span {
    var spans: std.ArrayList(Span) = .empty;
    errdefer spans.deinit(a);
    var cursor: usize = 0;
    while (cursor < source.len) {
        const start = cursor;
        const byte = source[cursor];
        cursor += 1;
        const kind: Span.Kind = kind: {
            if (std.mem.startsWith(u8, source[start..], "//")) {
                cursor = lineCommentEnd(source, start + 2);
                break :kind .comment;
            }
            if (std.mem.startsWith(u8, source[start..], "/*")) {
                cursor = if (std.mem.indexOfPos(u8, source, start + 2, "*/")) |close| close + 2 else source.len;
                break :kind .comment;
            }
            if (byte == '"' or byte == '\'') {
                cursor = quotedEnd(source, start);
                break :kind .string;
            }
            if (std.ascii.isDigit(byte) or (byte == '.' and cursor < source.len and std.ascii.isDigit(source[cursor]))) {
                cursor = numberEnd(source, cursor);
                break :kind .number;
            }
            if (byte == '#') {
                if (includeHeader(source, cursor)) |header| {
                    try spans.append(a, .{ .start = start, .end = header.directive_end, .kind = .builtin });
                    try spans.append(a, .{ .start = header.start, .end = header.end, .kind = .string });
                    cursor = header.end;
                }
                continue;
            }
            if (!identifierByte(byte)) continue;
            while (cursor < source.len and identifierByte(source[cursor])) : (cursor += 1) {}
            const word = source[start..cursor];
            if (cursor < source.len and source[cursor] == '"' and dialect == .cpp and
                (std.mem.eql(u8, word, "R") or (word.len >= 2 and word[word.len - 1] == 'R' and stringPrefix(word[0 .. word.len - 1]))))
            {
                cursor = rawStringEnd(source, cursor) orelse quotedEnd(source, cursor);
                break :kind .string;
            }
            if (cursor < source.len and (source[cursor] == '"' or source[cursor] == '\'') and stringPrefix(word)) {
                cursor = quotedEnd(source, cursor);
                break :kind .string;
            }
            if (common.has(word) or (if (dialect == .c) c_keywords.has(word) else cpp_keywords.has(word))) break :kind .keyword;
            continue;
        };
        try spans.append(a, .{ .start = start, .end = cursor, .kind = kind });
    }
    return spans.toOwnedSlice(a);
}

fn identifierByte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_' or byte == '$' or byte >= 0x80;
}

fn stringPrefix(word: []const u8) bool {
    return (word.len == 1 and (word[0] == 'u' or word[0] == 'U' or word[0] == 'L')) or std.mem.eql(u8, word, "u8");
}

fn lineCommentEnd(source: []const u8, start: usize) usize {
    var cursor = start;
    while (std.mem.indexOfAnyPos(u8, source, cursor, "\r\n")) |newline| {
        if (newline == cursor or source[newline - 1] != '\\') return newline;
        cursor = afterNewline(source, newline);
    }
    return source.len;
}

fn afterNewline(source: []const u8, at: usize) usize {
    return at + 1 + @as(usize, @intFromBool(source[at] == '\r' and at + 1 < source.len and source[at + 1] == '\n'));
}

fn quotedEnd(source: []const u8, start: usize) usize {
    var cursor = start + 1;
    while (cursor < source.len) {
        const byte = source[cursor];
        if (byte == source[start]) return cursor + 1;
        if (byte == '\r' or byte == '\n') break;
        cursor += 1;
        if (byte == '\\' and cursor < source.len) {
            cursor = if (source[cursor] == '\r' or source[cursor] == '\n') afterNewline(source, cursor) else cursor + 1;
        }
    }
    return cursor;
}

fn rawStringEnd(source: []const u8, quote: usize) ?usize {
    const tail = source[quote + 1 ..];
    const split = std.mem.indexOfScalar(u8, tail[0..@min(tail.len, 17)], '(') orelse return null;
    const delimiter = tail[0..split];
    if (std.mem.indexOfAny(u8, delimiter, " \t\r\n\x0b\x0c\\)") != null) return null;
    var closing: [18]u8 = undefined;
    closing[0] = ')';
    @memcpy(closing[1..][0..split], delimiter);
    closing[split + 1] = '"';
    const marker = closing[0 .. split + 2];
    const close = std.mem.indexOfPos(u8, tail, split + 1, marker) orelse return source.len;
    return quote + 1 + close + marker.len;
}

fn numberEnd(source: []const u8, start: usize) usize {
    var cursor = start;
    while (cursor < source.len) : (cursor += 1) {
        const byte = source[cursor];
        if (identifierByte(byte) or byte == '.') continue;
        if ((byte == '+' or byte == '-') and std.mem.indexOfScalar(u8, "eEpP", source[cursor - 1]) != null) continue;
        if (byte == '\'' and cursor + 1 < source.len and identifierByte(source[cursor + 1])) continue;
        break;
    }
    return cursor;
}

const Header = struct { directive_end: usize, start: usize, end: usize };

fn includeHeader(source: []const u8, after_hash: usize) ?Header {
    const directive = std.mem.trimStart(u8, source[after_hash..], " \t");
    const name = "include";
    if (!std.mem.startsWith(u8, directive, name)) return null;
    const directive_end = source.len - directive.len + name.len;
    const rest = std.mem.trimStart(u8, source[directive_end..], " \t");
    if (rest.len == 0 or (rest[0] != '<' and rest[0] != '"')) return null;
    const delimiter: u8 = if (rest[0] == '<') '>' else '"';
    const line = rest[0 .. std.mem.indexOfAny(u8, rest, "\r\n") orelse rest.len];
    const length = if (std.mem.indexOfScalarPos(u8, line, 1, delimiter)) |end| end + 1 else line.len;
    const start = source.len - rest.len;
    return .{ .directive_end = directive_end, .start = start, .end = start + length };
}

test "highlight C keywords and keep Arabic comments, headers and strings intact" {
    const a = std.testing.allocator;
    const source = "#include <return.h>\r\nstruct نوع { int value; }; /* int\n return */\nreturn _Generic(0, int: u8\"نص struct\"); // int\\\n return";
    const result = try lexical(a, .c, source);
    defer a.free(result);
    var count: usize = 0;
    const expected = [_][]const u8{ "struct", "int", "return", "_Generic", "int" };
    for (result) |span| {
        if (span.kind != .keyword) continue;
        try std.testing.expect(count < expected.len);
        try std.testing.expectEqualStrings(expected[count], source[span.start..span.end]);
        count += 1;
    }
    try std.testing.expectEqual(expected.len, count);
    try std.testing.expectEqualStrings("<return.h>", source[result[1].start..result[1].end]);
}

test "C++ raw strings and numeric separators leave following keywords visible" {
    const a = std.testing.allocator;
    const source = "namespace n { const auto s = u8R\"(int \"quoted\"\\nstruct)\"; return 1'234; }\nint override;";
    const result = try lexical(a, .cpp, source);
    defer a.free(result);
    const expected = [_][]const u8{ "namespace", "const", "auto", "return", "int" };
    var count: usize = 0;
    for (result) |span| {
        if (span.kind != .keyword) continue;
        try std.testing.expect(count < expected.len);
        try std.testing.expectEqualStrings(expected[count], source[span.start..span.end]);
        count += 1;
    }
    try std.testing.expectEqual(expected.len, count);
}
