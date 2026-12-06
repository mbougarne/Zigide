const std = @import("std");
const wire = @import("lsp_wire.zig");
const results = @import("lsp_results.zig");
const diagnostic = @import("ports").diagnostics;
const Value = std.json.Value;
const field = wire.field;

pub const max_entries = 32;
pub const Report = struct { entries: []const diagnostic.Entry, limited: bool };

/// An absent version is a server hint, with no trustworthy buffer snapshot.
pub fn version(raw: ?Value) !?u31 {
    const value = raw orelse return null;
    if (value != .integer or value.integer < 0 or value.integer > std.math.maxInt(u31)) return error.InvalidDiagnosticVersion;
    return @intCast(value.integer);
}

pub fn read(a: std.mem.Allocator, raw: Value, snapshot: ?[]const u8, encoding: wire.Encoding) !Report {
    if (raw != .array) return error.InvalidDiagnostics;
    const entries = try a.alloc(diagnostic.Entry, @min(raw.array.items.len, max_entries));
    var count: usize = 0;
    for (raw.array.items[0..entries.len]) |item| {
        const message = field(item, "message") orelse continue;
        if (message != .string) continue;
        const level = if (field(item, "severity")) |value|
            if (value == .integer) value.integer else 0
        else
            0;
        var entry: diagnostic.Entry = .{
            .message = try display(a, message.string, 600),
            .severity = switch (level) {
                1 => .err,
                2 => .warning,
                4 => .hint,
                else => .information,
            },
            .source = if (field(item, "source")) |value| if (value == .string) try display(a, value.string, 64) else "" else "",
        };
        if (entry.message.len == 0) continue;
        if (field(item, "code")) |code| entry.code = switch (code) {
            .integer => try std.fmt.allocPrint(a, "{d}", .{code.integer}),
            .string => try display(a, code.string, 64),
            else => "",
        };
        if (field(item, "range")) |value| if (wire.range(value)) |range| {
            entry.line = @as(usize, range.start.line) + 1;
            entry.column = @as(usize, range.start.character) + 1;
            if (snapshot) |bytes| if (results.span(bytes, encoding, range)) |span| {
                entry.span = .{ .start = span.start, .end = span.end };
            } else |_| {};
        } else |_| {};
        entries[count] = entry;
        count += 1;
    }
    if (count == 0 and raw.array.items.len != 0) return error.InvalidDiagnostics;
    return .{ .entries = entries[0..count], .limited = count < raw.array.items.len };
}

fn display(a: std.mem.Allocator, text: []const u8, limit: usize) ![]const u8 {
    if (!std.unicode.utf8ValidateSlice(text)) return "";
    var len = @min(limit, std.mem.indexOfAny(u8, text, "\r\n") orelse text.len);
    while (len < text.len and text[len] & 0xc0 == 0x80) len -= 1;
    const output = try a.alloc(u8, len);
    for (output, text[0..len]) |*to, from| to.* = if (std.ascii.isControl(from)) ' ' else from;
    return std.mem.trim(u8, output, " ");
}

test "diagnostics preserve Arabic, retain invalid positions as messages, and omit supplemental payloads" {
    const a = std.testing.allocator;
    const value = try std.json.parseFromSlice(Value, a,
        \\[{"severity":1,"code":17,"message":"رسالة\nsource excerpt","range":{"start":{"line":0,"character":2},"end":{"line":0,"character":3}}},
        \\ {"severity":2,"message":"invalid","range":{"start":{"line":0,"character":1},"end":{"line":0,"character":2}}}]
    , .{});
    defer value.deinit();
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const report = try read(arena.allocator(), value.value, "😀ن", .utf16);
    try std.testing.expectEqualStrings("رسالة", report.entries[0].message);
    try std.testing.expectEqualStrings("17", report.entries[0].code);
    try std.testing.expectEqualDeep(diagnostic.Span{ .start = 4, .end = 6 }, report.entries[0].span.?);
    try std.testing.expect(report.entries[1].span == null);
    const unversioned = try read(arena.allocator(), value.value, null, .utf16);
    try std.testing.expect(unversioned.entries[0].span == null);
    try std.testing.expectError(error.InvalidDiagnosticVersion, version(.{ .integer = -1 }));
}
