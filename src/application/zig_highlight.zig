//! Zig syntax roles in UTF-8 byte coordinates. These roles work on unsaved
//! source and do not depend on a running language server.
const std = @import("std");
const Ast = std.zig.Ast;
const Token = std.zig.Token;

pub const max_source_bytes = 128 * 1024;

pub const Kind = enum { keyword, builtin, function, type_name, string, number, comment };
pub const Span = struct { start: usize, end: usize, kind: Kind };
const TypeNames = std.AutoHashMapUnmanaged(usize, void);

pub fn document(a: std.mem.Allocator, source: [:0]const u8) ![]Span {
    if (source.len > max_source_bytes) return error.HighlightSourceTooLarge;
    var tree = try Ast.parse(a, source, .zig);
    defer tree.deinit(a);
    var names: TypeNames = .empty;
    defer names.deinit(a);
    for (tree.nodes.items(.tag), 0..) |tag, index| {
        // A declaration points at a separate prototype node in this array.
        if (tag == .fn_decl) continue;
        var buffer: [1]Ast.Node.Index = undefined;
        const proto = tree.fullFnProto(&buffer, @enumFromInt(index)) orelse continue;
        if (proto.ast.return_type.unwrap()) |node| try returnNames(a, &tree, &names, node, 0);
    }
    return tokenize(a, source, &names);
}

pub fn lexical(a: std.mem.Allocator, source: [:0]const u8) ![]Span {
    return tokenize(a, source, &.{});
}

fn returnNames(a: std.mem.Allocator, ast: *const Ast, names: *TypeNames, node: Ast.Node.Index, depth: usize) !void {
    if (depth >= 32) return;
    const tag = ast.nodeTag(node);
    switch (tag) {
        .identifier => try names.put(a, ast.tokenStart(ast.nodeMainToken(node)), {}),
        .field_access => try names.put(a, ast.tokenStart(ast.nodeData(node).node_and_token[1]), {}),
        .optional_type => try returnNames(a, ast, names, ast.nodeData(node).node, depth + 1),
        .grouped_expression => try returnNames(a, ast, names, ast.nodeData(node).node_and_token[0], depth + 1),
        .error_union => inline for (ast.nodeData(node).node_and_node) |part| {
            try returnNames(a, ast, names, part, depth + 1);
        },
        else => {
            if (ast.fullPtrType(node)) |pointer|
                try returnNames(a, ast, names, pointer.ast.child_type, depth + 1)
            else if (ast.fullArrayType(node)) |array|
                try returnNames(a, ast, names, array.ast.elem_type, depth + 1);
        },
    }
}

fn tokenize(a: std.mem.Allocator, source: [:0]const u8, types: *const TypeNames) ![]Span {
    var lexer = std.zig.Tokenizer.init(source);
    var spans: std.ArrayList(Span) = .empty;
    errdefer spans.deinit(a);
    var token = lexer.next();
    var previous_end: usize = 0;
    while (true) {
        if (token.loc.start >= previous_end)
            try skippedComments(a, &spans, source, previous_end, token.loc.start);
        if (token.tag == .eof) break;
        const next = lexer.next();
        if (token.loc.start >= previous_end and token.loc.start < token.loc.end) {
            if (kindFor(source, token, next.tag, types)) |kind|
                try spans.append(a, .{ .start = token.loc.start, .end = token.loc.end, .kind = kind });
            previous_end = token.loc.end;
        }
        token = next;
    }
    return spans.toOwnedSlice(a);
}

fn skippedComments(a: std.mem.Allocator, spans: *std.ArrayList(Span), source: []const u8, start: usize, end: usize) !void {
    // The standard tokenizer emits doc comments and skips ordinary comments.
    var at = start;
    while (std.mem.indexOf(u8, source[at..end], "//")) |offset| {
        const first = at + offset;
        at = first + (std.mem.indexOfScalar(u8, source[first..end], '\n') orelse end - first);
        const stop = if (source[at - 1] == '\r') at - 1 else at;
        try spans.append(a, .{ .start = first, .end = stop, .kind = .comment });
    }
}

fn kindFor(source: []const u8, token: Token, following: Token.Tag, types: *const TypeNames) ?Kind {
    return switch (token.tag) {
        .string_literal, .char_literal, .multiline_string_literal_line => .string,
        .doc_comment, .container_doc_comment => .comment,
        .number_literal => .number,
        .builtin => .builtin,
        .keyword_anytype, .keyword_anyframe => .type_name,
        .identifier => blk: {
            const name = source[token.loc.start..token.loc.end];
            for ([_][]const u8{ "true", "false", "null", "undefined" }) |literal| {
                if (std.mem.eql(u8, name, literal)) break :blk .keyword;
            }
            if (types.contains(token.loc.start) or std.zig.isPrimitive(name)) break :blk .type_name;
            break :blk if (following == .l_paren) .function else null;
        },
        else => if (std.mem.startsWith(u8, @tagName(token.tag), "keyword_")) .keyword else null,
    };
}

test "Zig function, builtin and return type roles stay distinct across lines" {
    const source =
        \\fn @"تحية"(
        \\    size: usize,
        \\) errors.Failure!?[]const pkg.Message {
        \\    _ = @as(u32, size);
        \\    return pkg.greet("أهلًا"); // تعليق
        \\}
        \\fn partial(
    ;
    const a = std.testing.allocator;
    const spans = try document(a, source);
    defer a.free(spans);
    const expected = .{
        .{ "@\"تحية\"", Kind.function },
        .{ "usize", Kind.type_name },
        .{ "Failure", Kind.type_name },
        .{ "Message", Kind.type_name },
        .{ "@as", Kind.builtin },
        .{ "u32", Kind.type_name },
        .{ "greet", Kind.function },
        .{ "\"أهلًا\"", Kind.string },
        .{ "// تعليق", Kind.comment },
    };
    var at: usize = 0;
    inline for (expected) |entry| {
        while (at < spans.len and !std.mem.eql(u8, source[spans[at].start..spans[at].end], entry[0])) : (at += 1) {}
        try std.testing.expect(at < spans.len);
        try std.testing.expectEqual(entry[1], spans[at].kind);
        at += 1;
    }
}

test "lexical fallback keeps ordinary comments separate from string contents" {
    const source = "// أول\r\nconst greeting = \"// مرحبا\"; // تعليق\nfn second() void {}";
    const a = std.testing.allocator;
    const spans = try lexical(a, source);
    defer a.free(spans);
    try std.testing.expectEqualStrings("// أول", source[spans[0].start..spans[0].end]);
    try std.testing.expectEqual(Kind.comment, spans[0].kind);
    try std.testing.expectEqual(Kind.string, spans[2].kind);
    try std.testing.expectEqualStrings("// تعليق", source[spans[3].start..spans[3].end]);
    try std.testing.expectEqual(Kind.function, spans[5].kind);
    try std.testing.expectEqual(Kind.type_name, spans[6].kind);
}
