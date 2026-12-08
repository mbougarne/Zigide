//! Validate display-only inlay labels against a synchronized source snapshot.
const std = @import("std");
const wire = @import("lsp_wire.zig");
const InlayHint = @import("ports").InlayHint;
const Value = std.json.Value;

const max_hints = 2048;
const max_label_bytes = 160;

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    hints: []const InlayHint,

    pub fn deinit(self: *Result) void {
        self.arena.deinit();
    }
};

pub fn read(a: std.mem.Allocator, raw: Value, source: []const u8, encoding: wire.Encoding) !Result {
    var arena: std.heap.ArenaAllocator = .init(a);
    errdefer arena.deinit();
    const alloc = arena.allocator();
    if (raw == .null) return .{ .arena = arena, .hints = &.{} };
    if (raw != .array) return error.InvalidInlayHints;

    var pending: std.ArrayList(Pending) = .empty;
    for (raw.array.items[0..@min(raw.array.items.len, max_hints)]) |item| {
        const at = wire.position(wire.field(item, "position")) catch continue;
        const label = wire.field(item, "label") orelse continue;
        var text: std.ArrayList(u8) = .empty;
        if (label == .string) {
            if (!try appendLabel(alloc, &text, label)) continue;
        } else if (label == .array) {
            for (label.array.items) |part| {
                if (!try appendLabel(alloc, &text, wire.field(part, "value") orelse .null)) break;
            } else if (text.items.len != 0) {
                try pending.append(alloc, .{ .at = at, .hint = hint(item, text.items) });
            }
            continue;
        } else continue;
        try pending.append(alloc, .{ .at = at, .hint = hint(item, text.items) });
    }
    std.mem.sort(Pending, pending.items, {}, Pending.before);
    var hints: std.ArrayList(InlayHint) = .empty;
    var cursor: wire.ByteCursor = .{};
    for (pending.items) |entry| {
        var next = cursor;
        var value = entry.hint;
        value.offset = next.advance(source, encoding, entry.at) catch continue;
        cursor = next;
        try hints.append(alloc, value);
    }
    return .{ .arena = arena, .hints = hints.items };
}

const Pending = struct {
    at: wire.Position,
    hint: InlayHint,

    fn before(_: void, left: Pending, right: Pending) bool {
        return wire.before(left.at, right.at);
    }
};

fn hint(item: Value, label: []const u8) InlayHint {
    return .{
        .offset = 0,
        .label = label,
        .padding_left = flag(wire.field(item, "paddingLeft")),
        .padding_right = flag(wire.field(item, "paddingRight")),
    };
}

fn flag(raw: ?Value) bool {
    const value = raw orelse return false;
    return value == .bool and value.bool;
}

fn appendLabel(a: std.mem.Allocator, label: *std.ArrayList(u8), value: Value) !bool {
    if (value != .string or value.string.len == 0 or value.string.len > max_label_bytes - label.items.len) return false;
    const view = std.unicode.Utf8View.init(value.string) catch return false;
    var scalars = view.iterator();
    while (scalars.nextCodepoint()) |point| switch (point) {
        0...31, 127...159, 0x2028...0x202e, 0x2066...0x2069 => return false,
        else => {},
    };
    try label.appendSlice(a, value.string);
    return true;
}

test "decode out-of-order inlay labels and padding across Arabic UTF-16 positions" {
    const a = std.testing.allocator;
    const parsed = try std.json.parseFromSlice(Value, a,
        \\[
        \\ {"position":{"line":1,"character":3},"label":[{"value":": "},{"value":"نوع"}],"paddingRight":true},
        \\ {"position":{"line":0,"character":2},"label":"count:","paddingRight":true},
        \\ {"position":{"line":0,"character":2},"label":"second"},
        \\ {"position":{"line":0,"character":1},"label":"inside emoji"},
        \\ {"position":{"line":0,"character":0},"label":"newline\n"}
        \\]
    , .{});
    defer parsed.deinit();
    const source = "😀ب\r\nعرب";
    var result = try read(a, parsed.value, source, .utf16);
    defer result.deinit();
    try std.testing.expectEqual(@as(usize, 3), result.hints.len);
    try std.testing.expectEqualStrings("count:", result.hints[0].label);
    try std.testing.expectEqualStrings("second", result.hints[1].label);
    try std.testing.expectEqual(@as(usize, "😀".len), result.hints[0].offset);
    try std.testing.expectEqualStrings(": نوع", result.hints[2].label);
    try std.testing.expectEqual(source.len, result.hints[2].offset);
    try std.testing.expect(result.hints[2].padding_right);
}
