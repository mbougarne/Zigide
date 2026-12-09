//! Rust lexical styles in original UTF-8 byte coordinates.
const std = @import("std");
const ports = @import("ports");
const Span = ports.SourceHighlight;
pub const isSource = ports.isRustSource;

const keywords = std.StaticStringMap(void).initComptime(.{
    .{"as"},   .{"async"}, .{"await"},  .{"break"},  .{"const"},  .{"continue"}, .{"crate"}, .{"dyn"},
    .{"else"}, .{"enum"},  .{"extern"}, .{"false"},  .{"fn"},     .{"for"},      .{"gen"},   .{"if"},
    .{"impl"}, .{"in"},    .{"let"},    .{"loop"},   .{"match"},  .{"mod"},      .{"move"},  .{"mut"},
    .{"pub"},  .{"ref"},   .{"return"}, .{"self"},   .{"static"}, .{"struct"},   .{"super"}, .{"trait"},
    .{"true"}, .{"type"},  .{"union"},  .{"unsafe"}, .{"use"},    .{"where"},    .{"while"},
});
const primitives = std.StaticStringMap(void).initComptime(.{
    .{"bool"},  .{"char"},  .{"f32"}, .{"f64"}, .{"i8"},  .{"i16"}, .{"i32"}, .{"i64"},
    .{"i128"},  .{"isize"}, .{"str"}, .{"u8"},  .{"u16"}, .{"u32"}, .{"u64"}, .{"u128"},
    .{"usize"}, .{"Self"},
});

pub fn lexical(a: std.mem.Allocator, source: []const u8) ![]Span {
    var spans: std.ArrayList(Span) = .empty;
    errdefer spans.deinit(a);
    var at: usize = 0;
    while (at < source.len) {
        const start = at;
        const byte = source[at];
        at += 1;
        const kind: Span.Kind = kind: {
            const rest = source[start..];
            if (std.mem.startsWith(u8, rest, "//")) {
                at = std.mem.indexOfAnyPos(u8, source, at, "\r\n") orelse source.len;
                break :kind .comment;
            }
            if (std.mem.startsWith(u8, rest, "/*")) {
                at = blockCommentEnd(source, start + 2);
                break :kind .comment;
            }
            if (rawStringEnd(source, start)) |end| {
                at = end;
                break :kind .string;
            }
            if (byte == '"' or std.mem.startsWith(u8, rest, "b\"") or std.mem.startsWith(u8, rest, "c\"")) {
                const quote = if (byte == '"') start else at;
                at = quotedStringEnd(source, quote + 1);
                break :kind .string;
            }
            if (byte == '\'' or std.mem.startsWith(u8, rest, "b'")) {
                const quote = if (byte == '\'') start else at;
                if (characterEnd(source, quote + 1)) |end| {
                    at = end;
                    break :kind .string;
                }
                if (byte == '\'' and at < source.len and identifierStart(source[at])) {
                    at = wordEnd(source, at + 1);
                    break :kind .parameter;
                }
            }
            if (std.ascii.isDigit(byte)) {
                at = numberEnd(source, at);
                break :kind .number;
            }
            if (!identifierStart(byte)) continue;
            if (std.mem.startsWith(u8, rest, "r#") and start + 2 < source.len and identifierStart(source[start + 2])) {
                // Raw identifiers can spell a keyword without being one.
                at = wordEnd(source, start + 3);
                continue;
            }
            at = wordEnd(source, at);
            const word = source[start..at];
            if (keywords.has(word)) break :kind .keyword;
            if (primitives.has(word)) break :kind .type_name;
            if (at < source.len and source[at] == '!' and (at + 1 == source.len or source[at + 1] != '=')) {
                at += 1;
                break :kind .builtin;
            }
            if (at < source.len and source[at] == '(') break :kind .function;
            continue;
        };
        try spans.append(a, .{ .start = start, .end = at, .kind = kind });
    }
    return spans.toOwnedSlice(a);
}

fn identifierStart(byte: u8) bool {
    return std.ascii.isAlphabetic(byte) or byte == '_' or byte >= 0x80;
}

fn wordEnd(source: []const u8, start: usize) usize {
    var at = start;
    while (at < source.len and (identifierStart(source[at]) or std.ascii.isDigit(source[at]))) : (at += 1) {}
    return at;
}

fn blockCommentEnd(source: []const u8, start: usize) usize {
    var depth: usize = 1;
    var at = start;
    while (at + 1 < source.len) {
        if (std.mem.startsWith(u8, source[at..], "/*")) {
            depth += 1;
            at += 2;
        } else if (std.mem.startsWith(u8, source[at..], "*/")) {
            depth -= 1;
            at += 2;
            if (depth == 0) return at;
        } else at += 1;
    }
    return source.len;
}

fn rawStringEnd(source: []const u8, start: usize) ?usize {
    var at = start;
    if (source[at] == 'b' or source[at] == 'c') at += 1;
    if (at == source.len or source[at] != 'r') return null;
    at += 1;
    const delimiter = at;
    while (at < source.len and source[at] == '#') : (at += 1) {}
    if (at == source.len or source[at] != '"') return null;
    const hashes = source[delimiter..at];
    while (std.mem.indexOfScalarPos(u8, source, at + 1, '"')) |quote| {
        if (std.mem.startsWith(u8, source[quote + 1 ..], hashes)) return quote + 1 + hashes.len;
        at = quote;
    }
    return source.len;
}

fn quotedStringEnd(source: []const u8, start: usize) usize {
    var at = start;
    while (at < source.len) : (at += 1) {
        if (source[at] == '"') return at + 1;
        if (source[at] == '\\' and at + 1 < source.len) at += 1;
    }
    return at;
}

fn characterEnd(source: []const u8, start: usize) ?usize {
    if (start >= source.len) return null;
    const byte = source[start];
    const end = if (byte == '\\') end: {
        if (start + 1 >= source.len) return null;
        if (source[start + 1] == 'x') break :end start + 4;
        if (std.mem.startsWith(u8, source[start + 1 ..], "u{")) {
            const close = std.mem.indexOfScalarPos(u8, source, start + 3, '}') orelse return null;
            break :end close + 1;
        }
        break :end start + 2;
    } else start + (std.unicode.utf8ByteSequenceLength(byte) catch return null);
    return if (end < source.len and source[end] == '\'') end + 1 else null;
}

fn numberEnd(source: []const u8, start: usize) usize {
    var at = wordEnd(source, start);
    if (at + 1 < source.len and source[at] == '.' and std.ascii.isDigit(source[at + 1]))
        at = wordEnd(source, at + 2);
    if (at < source.len and (source[at] == '+' or source[at] == '-') and (source[at - 1] == 'e' or source[at - 1] == 'E'))
        at = wordEnd(source, at + 1);
    return at;
}

test "Rust colors keywords, types and macros without styling strings or lifetimes as code" {
    const a = std.testing.allocator;
    const text =
        \\fn value<'a>(s: &'a str) -> u32 {
        \\    /* outside /* nested */ const */ let r#type = br#"println!("#;
        \\    println!("{}", 'ع');
        \\    return 42;
        \\}
    ;
    const expected = [_][]const u8{
        "fn",     "'a",                "'a",       "str",    "u32", "/* outside /* nested */ const */",
        "let",    "br#\"println!(\"#", "println!", "\"{}\"",
        "'ع'",
        "return", "42",
    };
    const tokens = try lexical(a, text);
    defer a.free(tokens);
    try std.testing.expectEqual(expected.len, tokens.len);
    for (tokens, expected) |token, spelling|
        try std.testing.expectEqualStrings(spelling, text[token.start..token.end]);
}
