//! Go lexical styles in original UTF-8 byte coordinates.
const std = @import("std");
const ports = @import("ports");
const Span = ports.SourceHighlight;
pub const isSource = ports.isGoSource;

const keywords = std.StaticStringMap(void).initComptime(.{
    .{"break"},  .{"case"},        .{"chan"}, .{"const"},   .{"continue"}, .{"default"}, .{"defer"},
    .{"else"},   .{"fallthrough"}, .{"for"},  .{"func"},    .{"go"},       .{"goto"},    .{"if"},
    .{"import"}, .{"interface"},   .{"map"},  .{"package"}, .{"range"},    .{"return"},  .{"select"},
    .{"struct"}, .{"switch"},      .{"type"}, .{"var"},     .{"true"},     .{"false"},   .{"iota"},
    .{"nil"},
});
const primitive_types = std.StaticStringMap(void).initComptime(.{
    .{"any"},     .{"bool"},    .{"byte"}, .{"comparable"}, .{"complex64"}, .{"complex128"}, .{"error"},
    .{"float32"}, .{"float64"}, .{"int"},  .{"int8"},       .{"int16"},     .{"int32"},      .{"int64"},
    .{"rune"},    .{"string"},  .{"uint"}, .{"uint8"},      .{"uint16"},    .{"uint32"},     .{"uint64"},
    .{"uintptr"},
});
const builtins = std.StaticStringMap(void).initComptime(.{
    .{"append"}, .{"cap"},     .{"clear"}, .{"close"}, .{"complex"}, .{"copy"},  .{"delete"}, .{"imag"},
    .{"len"},    .{"make"},    .{"max"},   .{"min"},   .{"new"},     .{"panic"}, .{"print"},  .{"println"},
    .{"real"},   .{"recover"},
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
                at = std.mem.indexOfAnyPos(u8, source, start + 2, "\r\n") orelse source.len;
                break :kind .comment;
            }
            if (std.mem.startsWith(u8, rest, "/*")) {
                at = if (std.mem.indexOfPos(u8, source, start + 2, "*/")) |end| end + 2 else source.len;
                break :kind .comment;
            }
            if (byte == '`') {
                at = if (std.mem.indexOfScalarPos(u8, source, at, byte)) |end| end + 1 else source.len;
                break :kind .string;
            }
            if (byte == '"' or byte == '\'') {
                at = quoteEnd(source, at, byte);
                break :kind .string;
            }
            if (std.ascii.isDigit(byte) or (byte == '.' and at < source.len and std.ascii.isDigit(source[at]))) {
                at = numberEnd(source, start, at);
                break :kind .number;
            }
            if (!identifierByte(byte)) continue;
            while (at < source.len and identifierByte(source[at])) : (at += 1) {}
            const word = source[start..at];
            if (keywords.has(word)) break :kind .keyword;
            if (primitive_types.has(word)) break :kind .type_name;
            if (builtins.has(word)) break :kind .builtin;
            if (at < source.len and source[at] == '(') break :kind .function;
            continue;
        };
        try spans.append(a, .{ .start = start, .end = at, .kind = kind });
    }
    return spans.toOwnedSlice(a);
}

fn identifierByte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_' or byte >= 0x80;
}

fn quoteEnd(text: []const u8, start: usize, delimiter: u8) usize {
    var at = start;
    while (at < text.len) : (at += 1) switch (text[at]) {
        '\r', '\n' => break,
        '\\' => if (at + 1 < text.len and text[at + 1] != '\n' and text[at + 1] != '\r') {
            at += 1;
        },
        else => |byte| if (byte == delimiter) return at + 1,
    };
    return at;
}

fn numberEnd(text: []const u8, start: usize, after_first: usize) usize {
    var at = after_first;
    var seen_dot = text[start] == '.';
    const hex = std.mem.startsWith(u8, text[start..], "0x") or std.mem.startsWith(u8, text[start..], "0X");
    const exponent = if (hex) "pP" else "eE";
    while (at < text.len) : (at += 1) switch (text[at]) {
        '.' => {
            if (seen_dot or (at + 1 < text.len and text[at + 1] == '.')) break;
            seen_dot = true;
        },
        '+', '-' => if (std.mem.indexOfScalar(u8, exponent, text[at - 1]) == null) break,
        else => |byte| if (!std.ascii.isAlphanumeric(byte) and byte != '_') break,
    };
    return at;
}

test "Go colors built-ins and preserves Arabic and raw-string byte ranges" {
    const a = std.testing.allocator;
    const text =
        \\func value(س string) int {
        \\    _ = `مرحبا //
        \\const raw`
        \\    return len(س) + 0x1.8p+1 // تعليق
        \\}
    ;
    const expected = [_][]const u8{ "func", "value", "string", "int", "`مرحبا //\nconst raw`", "return", "len", "0x1.8p+1", "// تعليق" };
    const tokens = try lexical(a, text);
    defer a.free(tokens);
    try std.testing.expectEqual(expected.len, tokens.len);
    for (tokens, expected) |token, spelling|
        try std.testing.expectEqualStrings(spelling, text[token.start..token.end]);
    try std.testing.expectEqual(Span.Kind.builtin, tokens[6].kind);
}
