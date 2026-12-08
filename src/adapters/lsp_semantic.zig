//! Translate LSP's relative semantic token stream to checked source ranges.
const std = @import("std");
const wire = @import("lsp_wire.zig");
const Highlight = @import("ports").SourceHighlight;

const max_tokens = 24 * 1024;

pub fn read(a: std.mem.Allocator, raw: std.json.Value, provider: wire.SemanticProvider, source: []const u8, encoding: wire.Encoding) ![]Highlight {
    if (raw == .null) return &.{};
    const data = wire.field(raw, "data") orelse return error.InvalidSemanticTokens;
    if (data != .array or data.array.items.len % 5 != 0 or data.array.items.len / 5 > max_tokens) return error.InvalidSemanticTokens;
    var result: std.ArrayList(Highlight) = .empty;
    errdefer result.deinit(a);
    var position: wire.Position = .{};
    var cursor: wire.ByteCursor = .{};
    var index: usize = 0;
    while (index < data.array.items.len) : (index += 5) {
        const fields = data.array.items[index..][0..5];
        const lines = try number(fields[0]);
        const column = try number(fields[1]);
        const length = try number(fields[2]);
        const kind = try number(fields[3]);
        _ = try number(fields[4]);
        if (kind >= provider.length or length == 0) return error.InvalidSemanticTokens;
        position.line = try std.math.add(u31, position.line, lines);
        position.character = if (lines == 0) try std.math.add(u31, position.character, column) else column;
        const end: wire.Position = .{ .line = position.line, .character = try std.math.add(u31, position.character, length) };
        const first = try cursor.advance(source, encoding, position);
        const last = try cursor.advance(source, encoding, end);
        if (provider.legend[kind]) |role|
            try result.append(a, .{ .start = first, .end = last, .kind = role });
    }
    return result.toOwnedSlice(a);
}

fn number(raw: std.json.Value) !u31 {
    if (raw != .integer or raw.integer < 0 or raw.integer > std.math.maxInt(u31)) return error.InvalidSemanticTokens;
    return @intCast(raw.integer);
}

test "semantic tokens follow the negotiated legend and UTF-16 offsets on Arabic Zig" {
    const a = std.testing.allocator;
    const initialized = try std.json.parseFromSlice(std.json.Value, a,
        \\{"capabilities":{"semanticTokensProvider":{"full":false,"range":true,"legend":{"tokenTypes":["keyword","parameter","type","errorTag"]}}}}
    , .{});
    defer initialized.deinit();
    const provider = (try wire.capabilities(initialized.value)).semantic.?;
    try std.testing.expect(provider.mode == .range);
    const parsed = try std.json.parseFromSlice(std.json.Value, a,
        \\{"data":[0,0,2,0,0,0,9,1,1,1,1,0,4,3,0]}
    , .{});
    defer parsed.deinit();
    const source = "fn 😀عرب(x)\r\nخطأا";
    const result = try read(a, parsed.value, provider, source, .utf16);
    defer a.free(result);
    try std.testing.expectEqual(@as(usize, 2), result.len);
    try std.testing.expectEqualStrings("x", source[result[0].start..result[0].end]);
    try std.testing.expectEqual(Highlight.Kind.parameter, result[0].kind);
    try std.testing.expectEqualStrings("خطأا", source[result[1].start..result[1].end]);
    try std.testing.expectEqual(Highlight.Kind.type_name, result[1].kind);
}

test "semantic tokens cannot split a Unicode scalar or overlap earlier ranges" {
    const a = std.testing.allocator;
    const provider: wire.SemanticProvider = .{ .mode = .full, .length = 1 };
    const split = try std.json.parseFromSlice(std.json.Value, a, "{\"data\":[0,1,1,0,0]}", .{});
    defer split.deinit();
    try std.testing.expectError(error.InvalidLanguageRange, read(a, split.value, provider, "😀", .utf16));
    const overlap = try std.json.parseFromSlice(std.json.Value, a, "{\"data\":[0,0,2,0,0,0,1,1,0,0]}", .{});
    defer overlap.deinit();
    try std.testing.expectError(error.InvalidLanguageRange, read(a, overlap.value, provider, "سلام", .utf16));
}
