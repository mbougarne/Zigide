//! Preserve both endpoints when a formatter replaces whitespace inside a range.
const std = @import("std");
const workspace = @import("workspace");

pub fn selection(before: []const u8, current: workspace.Selection, edits: []const workspace.Edit) @FieldType(workspace.EditTransaction, "after") {
    return .{ .anchor = endpoint(before, edits, current.anchor), .active = endpoint(before, edits, current.active) };
}

fn endpoint(before: []const u8, edits: []const workspace.Edit, at: usize) usize {
    var inserted: usize = 0;
    var removed: usize = 0;
    for (edits) |edit| {
        if (at < edit.start) break;
        if (at <= edit.end) {
            const local = if (at == edit.end) edit.inserted.len else corresponding(before[edit.start..edit.end], edit.inserted, at - edit.start);
            return edit.start - removed + inserted + local;
        }
        inserted += edit.inserted.len;
        removed += edit.end - edit.start;
    }
    return at - removed + inserted;
}

fn corresponding(before: []const u8, after: []const u8, at: usize) usize {
    var old: usize = 0;
    var new: usize = 0;
    while (old <= at) {
        const gap_start = old;
        const new_gap_start = new;
        while (old < before.len and std.ascii.isWhitespace(before[old])) old += 1;
        while (new < after.len and std.ascii.isWhitespace(after[new])) new += 1;
        if (at <= old) {
            if (at == old) return new;
            var mapped = new_gap_start + @min(at - gap_start, new - new_gap_start);
            if (mapped > 0 and mapped < after.len and after[mapped - 1] == '\r' and after[mapped] == '\n') mapped += 1;
            return mapped;
        }
        const width = std.unicode.utf8ByteSequenceLength(before[old]) catch return after.len;
        if (new + width > after.len or !std.mem.eql(u8, before[old..][0..width], after[new..][0..width])) return after.len;
        old += width;
        new += width;
    }
    return after.len;
}

test "formatting keeps a reversed Arabic selection in a full-document edit" {
    const old = "const greeting=\"أهلًا\";\n";
    const new = "const greeting = \"أهلًا\";\n";
    const start = std.mem.indexOf(u8, old, "أ") orelse unreachable;
    const target = std.mem.indexOf(u8, new, "أ") orelse unreachable;
    const value = selection(old, .{ .version = 1, .anchor = start + "أهلًا".len, .active = start }, &.{.{
        .start = 0,
        .end = old.len,
        .inserted = new,
    }}).?;
    try std.testing.expectEqual(target + "أهلًا".len, value.anchor);
    try std.testing.expectEqual(target, value.active);
}
