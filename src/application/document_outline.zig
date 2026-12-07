//! Displayable declarations from a Zig buffer, independent of the language server.
const std = @import("std");
const Ast = std.zig.Ast;

pub const max_bytes = 256 * 1024;
pub const max_symbols = 100;
const max_depth = 12;

pub const Kind = enum { function, structure, enumeration, union_type, field, member, constant, variable, @"test" };

pub const Symbol = struct {
    name: []const u8,
    kind: Kind,
    depth: usize,
    name_start: usize,
    name_end: usize,
    decl_start: usize,
    decl_end: usize,
};

pub const Result = struct {
    symbols: []const Symbol = &.{},
    limited: bool = false,
};

/// Symbol names borrow the source. The caller owns the returned symbol array.
pub fn read(a: std.mem.Allocator, source: [:0]const u8) !Result {
    if (source.len > max_bytes) return .{ .limited = true };
    var ast = try Ast.parse(a, source, .zig);
    defer ast.deinit(a);
    var reader: Reader = .{ .a = a, .ast = &ast };
    errdefer reader.symbols.deinit(a);
    try reader.walk(ast.rootDecls(), 0, null);
    return .{ .symbols = try reader.symbols.toOwnedSlice(a), .limited = reader.limited };
}

const Reader = struct {
    a: std.mem.Allocator,
    ast: *const Ast,
    symbols: std.ArrayList(Symbol) = .empty,
    limited: bool = false,

    fn walk(self: *Reader, nodes: []const Ast.Node.Index, depth: usize, parent: ?Kind) !void {
        if (nodes.len == 0) return;
        if (depth >= max_depth) {
            self.limited = true;
            return;
        }
        const ast = self.ast;
        for (nodes) |node| {
            if (self.symbols.items.len == max_symbols) {
                self.limited = true;
                return;
            }
            var proto_buffer: [1]Ast.Node.Index = undefined;
            if (ast.fullFnProto(&proto_buffer, node)) |proto| {
                if (proto.name_token) |name| try self.add(node, name, .function, depth);
            } else if (ast.fullVarDecl(node)) |decl| {
                const name = decl.ast.mut_token + 1;
                if (ast.tokenTag(name) != .identifier) continue;
                var container_buffer: [2]Ast.Node.Index = undefined;
                if (decl.ast.init_node.unwrap()) |value| {
                    if (ast.fullContainerDecl(&container_buffer, value)) |container| {
                        const kind: Kind = switch (ast.tokenTag(container.ast.main_token)) {
                            .keyword_struct => .structure,
                            .keyword_enum => .enumeration,
                            .keyword_union => .union_type,
                            else => .constant,
                        };
                        try self.add(node, name, kind, depth);
                        try self.walk(container.ast.members, depth + 1, kind);
                        continue;
                    }
                }
                try self.add(node, name, if (ast.tokenTag(decl.ast.mut_token) == .keyword_var) .variable else .constant, depth);
            } else if (ast.nodeTag(node) == .test_decl) {
                try self.add(node, ast.nodeData(node).opt_token_and_node[0].unwrap() orelse ast.nodeMainToken(node), .@"test", depth);
            } else if (ast.fullContainerField(node)) |field| {
                if (ast.tokenTag(field.ast.main_token) == .identifier)
                    try self.add(node, field.ast.main_token, if (parent == .enumeration) .member else .field, depth);
            }
        }
    }

    fn add(self: *Reader, node: Ast.Node.Index, token: Ast.TokenIndex, kind: Kind, depth: usize) !void {
        const ast = self.ast;
        const raw = ast.tokenSlice(token);
        const start = ast.tokenStart(token);
        const last = ast.lastToken(node);
        const name = if (ast.tokenTag(token) == .string_literal and raw.len >= 2) raw[1 .. raw.len - 1] else raw;
        try self.symbols.append(self.a, .{
            .name = name,
            .kind = kind,
            .depth = depth,
            .name_start = start,
            .name_end = start + raw.len,
            .decl_start = ast.tokenStart(ast.firstToken(node)),
            .decl_end = ast.tokenStart(last) + ast.tokenSlice(last).len,
        });
    }
};

test "outline retains Zig declaration structure and Arabic name selections" {
    const source =
        \\const Color = enum { red, blue };
        \\pub const Item = struct {
        \\    value: u32,
        \\    pub fn @"تحية"() void {}
        \\};
        \\test "اختبار" {}
        \\const unfinished =
    ;
    const a = std.testing.allocator;
    const result = try read(a, source);
    defer a.free(result.symbols);
    try std.testing.expect(!result.limited);
    try std.testing.expectEqual(@as(usize, 7), result.symbols.len);
    try std.testing.expectEqual(Kind.member, result.symbols[1].kind);
    try std.testing.expectEqual(Kind.structure, result.symbols[3].kind);
    const member = result.symbols[5];
    try std.testing.expectEqual(Kind.function, member.kind);
    try std.testing.expectEqual(@as(usize, 1), member.depth);
    try std.testing.expectEqualStrings("@\"تحية\"", source[member.name_start..member.name_end]);
    try std.testing.expectEqualStrings("اختبار", result.symbols[6].name);
}
