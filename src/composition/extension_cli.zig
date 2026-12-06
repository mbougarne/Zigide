const std = @import("std");
const adapters = @import("adapters");
const discovery = @import("application").extension_discovery;
const Label = std.fmt.Alt([]const u8, literalLabel);

pub fn list(init: std.process.Init, development: ?[]const u8) !void {
    const home = init.environ_map.get("HOME");
    const user = if (home) |path| try std.fs.path.join(init.arena.allocator(), &.{ path, "Library", "Application Support", "Zigide", "Extensions" }) else null;
    var files: adapters.LocalExtensionPackages = .{ .io = init.io };
    var catalogue = try discovery.discover(init.gpa, files.port(), .{ .user = user, .development = development });
    defer catalogue.deinit();
    var bytes: [4096]u8 = undefined;
    var output = std.Io.File.stdout().writer(init.io, &bytes);
    for (std.enums.values(discovery.Origin)) |origin| {
        const status = catalogue.roots.get(origin);
        if (status != .not_configured) try output.interface.print("{s} extensions: {s}\n", .{ @tagName(origin), rootLabel(status) });
    }
    for (catalogue.entries) |entry| {
        try output.interface.print("  [{s}] \"{f}\"", .{ @tagName(entry.origin), Label{ .data = entry.name } });
        if (entry.identity) |identity| {
            try output.interface.print(" {s} {s}", .{ identity.id, identity.version });
        }
        try output.interface.print(" — {s}\n", .{entryLabel(entry.status)});
        if (entry.status != .inactive) continue;
        const manifest = entry.manifest.?;
        for (manifest.commands) |command| try output.interface.print("    Command {s} — {f}\n", .{ command.id, Label{ .data = command.title } });
        for (manifest.languages) |language| try output.interface.print("    Language {s} — {f}\n", .{ language.id, Label{ .data = language.name } });
        for (manifest.task_providers) |provider| try output.interface.print("    Task provider {s} — {f}\n", .{ provider.id, Label{ .data = provider.title } });
    }
    try output.interface.flush();
}

fn literalLabel(label: []const u8, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    const view = std.unicode.Utf8View.init(label) catch {
        return writer.print("{f}", .{std.zig.fmtString(label)});
    };
    var scalars = view.iterator();
    while (scalars.nextCodepointSlice()) |bytes| {
        const scalar = std.unicode.utf8Decode(bytes) catch unreachable;
        switch (scalar) {
            '"', '\\' => try writer.print("\\{s}", .{bytes}),
            0...0x1f, 0x7f...0x9f, 0x61c, 0x200e...0x200f, 0x2028...0x202e, 0x2066...0x2069 => try writer.print("\\u{{{x}}}", .{scalar}),
            else => try writer.writeAll(bytes),
        }
    }
}

fn rootLabel(status: discovery.RootStatus) []const u8 {
    return switch (status) {
        .not_configured => "not configured",
        .missing => "directory missing",
        .unavailable => "directory unavailable",
        .too_many_entries => "directory entry limit exceeded",
        .scanned => "scanned",
    };
}

fn entryLabel(status: discovery.Status) []const u8 {
    return switch (status) {
        .inactive => "valid, inactive",
        .invalid_package_directory => "unsafe package directory",
        .manifest_missing => "manifest missing",
        .manifest_unreadable => "manifest unavailable or unsafe",
        .manifest_too_large => "manifest exceeds 64 KiB",
        .manifest_too_deep => "manifest exceeds nesting limit",
        .malformed_manifest => "malformed manifest",
        .invalid_manifest => "manifest violates the v1 contract",
        .unsupported_manifest => "unsupported manifest generation",
        .incompatible_protocol => "incompatible protocol major",
        .unknown_required_permission => "unsupported required permission",
        .platform_unavailable => "no entrypoint for this platform",
        .invalid_entrypoint_path => "unsafe entrypoint path",
        .entrypoint_missing => "entrypoint missing",
        .entrypoint_unreadable => "entrypoint unavailable",
        .entrypoint_not_executable => "entrypoint lacks execute access",
        .entrypoint_wrong_format => "entrypoint requires a macOS arm64 executable",
        .package_changed => "package changed while validating",
        .duplicate_id => "duplicate package ID",
        .shadowed => "development package takes precedence",
    };
}
