//! Lexical styling for bounded Zig editor rows. Offsets address the rendered UTF-8.
const std = @import("std");
const dvui = @import("dvui");
const theme = @import("theme.zig");

pub const Span = struct { start: usize, end: usize, color: dvui.Color };

pub fn spans(a: std.mem.Allocator, bytes: []const u8) ![]const Span {
    if (bytes.len == 0) return &.{};
    const line = try a.dupeZ(u8, bytes);
    var lexer = std.zig.Tokenizer.init(line);
    var rendered: std.ArrayList(Span) = .empty;
    var previous_end: usize = 0;
    while (true) {
        const token = lexer.next();
        // Zig's tokenizer skips regular comments. A viewport row contains no
        // newline, so the skipped suffix runs to the same row's end.
        if (token.loc.start >= previous_end) {
            if (std.mem.indexOf(u8, line[previous_end..token.loc.start], "//")) |start| {
                try rendered.append(a, .{ .start = previous_end + start, .end = bytes.len, .color = theme.colors.code_comment });
                break;
            }
        }
        if (token.tag == .eof) break;
        if (token.loc.start < previous_end or token.loc.start >= token.loc.end) continue;
        previous_end = token.loc.end;
        if (tokenColor(token.tag)) |color| {
            try rendered.append(a, .{ .start = token.loc.start, .end = token.loc.end, .color = color });
        }
    }
    return rendered.items;
}

fn tokenColor(tag: std.zig.Token.Tag) ?dvui.Color {
    return switch (tag) {
        .string_literal, .char_literal, .multiline_string_literal_line => theme.colors.code_string,
        .doc_comment, .container_doc_comment => theme.colors.code_comment,
        .number_literal => theme.colors.code_number,
        .builtin => theme.colors.code_builtin,
        else => if (std.mem.startsWith(u8, @tagName(tag), "keyword_")) theme.colors.code_keyword else null,
    };
}

test "Zig syntax preserves the bounds of a mixed-direction string and trailing comment" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const line = "const greeting = \"مرحبا بك\"; // تعليق";
    const styled = try spans(arena.allocator(), line);
    try std.testing.expectEqual(@as(usize, 3), styled.len);
    try std.testing.expectEqualStrings("const", line[styled[0].start..styled[0].end]);
    try std.testing.expectEqualStrings("\"مرحبا بك\"", line[styled[1].start..styled[1].end]);
    try std.testing.expectEqualStrings("// تعليق", line[styled[2].start..styled[2].end]);
}
