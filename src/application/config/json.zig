const std = @import("std");

pub const max_bytes = 64 * 1024;
pub const max_entries = 256;

pub const Code = enum {
    too_large,
    too_many_entries,
    malformed_json,
    expected_object,
    expected_array,
    unknown_setting,
    duplicate_setting,
    wrong_scope,
    wrong_type,
    out_of_range,
    invalid_setting_value,
    invalid_binding,
    invalid_chord,
    invalid_command_id,
};

pub const Diagnostic = struct {
    code: Code,
    line: u64 = 1,
    column: u64 = 1,
    key: ?[]const u8 = null,
    entry: ?usize = null,
};

/// Tracks locations without building a tree for ignored or ill-typed values.
pub const Document = struct {
    bytes: []const u8,
    scanner: std.json.Scanner,
    location: std.json.Diagnostics = .{},

    pub fn init(allocator: std.mem.Allocator, bytes: []const u8) Document {
        return .{ .bytes = bytes, .scanner = std.json.Scanner.initCompleteInput(allocator, bytes) };
    }

    pub fn diagnostic(self: *const Document, code: Code) Diagnostic {
        return .{ .code = code, .line = self.location.getLine(), .column = self.location.getColumn() };
    }

    /// Call after peekNextTokenType has advanced to the first byte of a value.
    pub fn valueBytes(self: *Document) ![]const u8 {
        switch (try self.scanner.peekNextTokenType()) {
            .object_end, .array_end, .end_of_document => return error.SyntaxError,
            else => {},
        }
        const start: usize = @intCast(self.location.getByteOffset());
        try self.scanner.skipValue();
        return self.bytes[start..@intCast(self.location.getByteOffset())];
    }
};

pub const Diagnostics = struct {
    arena: std.heap.ArenaAllocator,
    items: std.ArrayList(Diagnostic) = .empty,

    pub fn init(allocator: std.mem.Allocator) Diagnostics {
        return .{ .arena = std.heap.ArenaAllocator.init(allocator) };
    }

    pub fn add(self: *Diagnostics, diagnostic: Diagnostic) !void {
        const allocator = self.arena.allocator();
        var owned = diagnostic;
        if (diagnostic.key) |key| owned.key = try allocator.dupe(u8, key);
        try self.items.append(allocator, owned);
    }

    pub fn deinit(self: *Diagnostics) void {
        self.arena.deinit();
        self.* = undefined;
    }
};
