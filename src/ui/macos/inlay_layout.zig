//! A paint-only byte projection. Editing continues to use the original row.
const std = @import("std");
const Hint = @import("ui").InlayHint;

pub const Range = struct { start: usize, end: usize };
pub const Insertion = struct { offset: usize, display: Range };

pub const Display = struct {
    bytes: []const u8,
    insertions: []const Insertion,

    pub fn create(a: std.mem.Allocator, source: []const u8, hints: []const Hint, bidi: bool) !Display {
        var text: std.ArrayList(u8) = .empty;
        var inserts: std.ArrayList(Insertion) = .empty;
        errdefer text.deinit(a);
        errdefer inserts.deinit(a);
        var at: usize = 0;
        for (hints) |hint| {
            try text.appendSlice(a, source[at..hint.offset]);
            at = hint.offset;
            const begin = text.items.len;
            // Keep each hint isolated and mark its boundaries LTR. This
            // separates preceding RTL source from following punctuation and
            // numbers, whose direction otherwise depends on that source.
            if (bidi) try text.appendSlice(a, "\u{200e}\u{2068}");
            if (hint.padding_left) try text.append(a, ' ');
            try text.appendSlice(a, hint.label);
            if (hint.padding_right) try text.append(a, ' ');
            if (bidi) try text.appendSlice(a, "\u{2069}\u{200e}");
            try inserts.append(a, .{ .offset = at, .display = .{ .start = begin, .end = text.items.len } });
        }
        try text.appendSlice(a, source[at..]);
        return .{ .bytes = text.items, .insertions = inserts.items };
    }

    pub fn toDisplay(self: Display, offset: usize, after: bool) usize {
        var added: usize = 0;
        for (self.insertions) |insert| {
            if (insert.offset > offset or (!after and insert.offset == offset)) break;
            added += insert.display.end - insert.display.start;
        }
        return offset + added;
    }

    pub fn toSource(self: Display, offset: usize) usize {
        var added: usize = 0;
        for (self.insertions) |insert| {
            if (offset < insert.display.start) break;
            if (offset <= insert.display.end) return insert.offset;
            added += insert.display.end - insert.display.start;
        }
        return offset - added;
    }

    pub fn segments(self: Display, start: usize, end: usize) Segments {
        return .{ .display = self, .at = start, .end = end };
    }
};

/// Yield contiguous parts of the requested source range, excluding hint bytes.
pub const Segments = struct {
    display: Display,
    at: usize,
    end: usize,
    index: usize = 0,

    pub fn next(self: *Segments) ?Range {
        if (self.at >= self.end) return null;
        while (self.index < self.display.insertions.len and self.display.insertions[self.index].offset <= self.at)
            self.index += 1;
        const stop = if (self.index < self.display.insertions.len)
            @min(self.end, self.display.insertions[self.index].offset)
        else
            self.end;
        const part: Range = .{ .start = self.display.toDisplay(self.at, true), .end = self.display.toDisplay(stop, false) };
        self.at = stop;
        return part;
    }
};

test "display-only hints split selections and map every hint byte back to Arabic source" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const source = "const @\"تحية\"=1;";
    const anchor = source.len - 3;
    const projected = try Display.create(arena.allocator(), source, &.{
        .{ .offset = anchor, .label = ": نوع", .padding_left = true },
        .{ .offset = anchor, .label = "x", .padding_right = true },
    }, true);
    try std.testing.expectEqual(anchor, projected.toDisplay(anchor, false));
    const after = projected.toDisplay(anchor, true);
    for (anchor..after + 1) |byte| try std.testing.expectEqual(anchor, projected.toSource(byte));
    try std.testing.expectEqual(source.len, projected.toSource(projected.bytes.len));
    var parts = projected.segments(0, source.len);
    const first = parts.next().?;
    const last = parts.next().?;
    try std.testing.expectEqualStrings(source[0..anchor], projected.bytes[first.start..first.end]);
    try std.testing.expectEqualStrings(source[anchor..], projected.bytes[last.start..last.end]);
    try std.testing.expect(parts.next() == null);
}
