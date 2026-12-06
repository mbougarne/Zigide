const std = @import("std");
const sdk = @import("zigide_extension_sdk");

const id = "example.arabic-diagnostics";
const word = "نص";

pub fn main(init: std.process.Init) !void {
    try sdk.serve(init, .{
        .identity = .{ .id = id, .version = "0.1.0" },
        .declared = &.{ "commands:execute", "documents:read", "diagnostics:publish", "output:write" },
        .required = &.{ "commands:execute", "documents:read", "diagnostics:publish" },
        .commands = &.{.{ .id = id ++ ".inspect", .run = inspect }},
    });
}

fn inspect(context: *sdk.Context, document: ?sdk.Document) !void {
    const current = document orelse return error.ResourceUnavailable;
    const source = try context.readDocument(current, context.allocator);
    const start = std.mem.indexOf(u8, source, word) orelse return context.publishDiagnostics(current, &.{});
    try context.publishDiagnostics(current, &.{.{
        .severity = .warning,
        .message = "تم العثور على نص عربي",
        .code = "example.arabic",
        .range = .{ .startByte = @intCast(start), .endByte = @intCast(start + @as(u32, word.len)) },
    }});
    if (context.has(.@"output:write")) try context.output("نشر مثال Zig تشخيصًا عربيًا.");
}
