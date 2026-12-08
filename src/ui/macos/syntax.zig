//! Convert Zig source roles to palette colors and viewport-relative byte ranges.
const std = @import("std");
const dvui = @import("dvui");
const roles = @import("ui").zig_highlight;
const theme = @import("theme.zig");

pub const Span = struct { start: usize, end: usize, color: dvui.Color };

pub fn spans(a: std.mem.Allocator, bytes: []const u8) ![]Span {
    if (bytes.len == 0) return &.{};
    const line = try a.dupeZ(u8, bytes);
    defer a.free(line);
    const input = try roles.lexical(a, line);
    defer a.free(input);
    return row(a, input, 0, bytes.len);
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
