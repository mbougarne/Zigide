const std = @import("std");
const application = @import("application");
const adapters = @import("adapters");
const config = application.configuration;
const config_commands = application.configuration_commands;

pub fn run(init: std.process.Init, context: *application.Context, args: []const [:0]const u8) !void {
    const action = for (std.enums.values(config_commands.Action)) |action| {
        if (std.mem.eql(u8, action.id(), args[0])) break action;
    } else return error.UnknownCommand;
    if (args.len > 2) return error.ExpectedOptionalWorkspaceDirectory;

    const allocator = init.arena.allocator();
    const home = init.environ_map.get("HOME") orelse return error.MissingHomeDirectory;
    if (!std.fs.path.isAbsolute(home)) return error.InvalidHomeDirectory;
    const user_base = try std.fs.path.join(allocator, &.{ home, "Library", "Application Support", "Zigide" });
    const user = try std.fs.path.join(allocator, &.{ user_base, "settings.json" });
    const bindings = try std.fs.path.join(allocator, &.{ user_base, "keybindings.json" });
    const workspace = if (args.len == 2) try workspaceSettingsPath(allocator, init.io, args[1]) else null;

    var local_files: adapters.LocalFiles = .{ .io = init.io, .max_bytes = config.json.max_bytes };
    var configuration = config.Configuration.init(init.gpa, .init(.{
        .user_settings = user,
        .workspace_settings = workspace,
        .user_keybindings = bindings,
    }), local_files.port());
    defer configuration.deinit();
    try configuration.poll(context.external.clock.monotonic());

    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buffer);
    var owner: config_commands.Owner = .{
        .configuration = &configuration,
        .sink = .{ .context = &stdout.interface, .receive = print },
    };
    try owner.register(&context.commands);
    defer owner.dispose() catch unreachable;
    var cancellation: @import("foundation").cancellation.Source = .{};
    try context.commands.dispatch(action.id(), .none, cancellation.token());
    try stdout.interface.flush();
}

fn workspaceSettingsPath(allocator: std.mem.Allocator, io: std.Io, path: []const u8) ![]const u8 {
    const dir = try std.Io.Dir.cwd().openDir(io, path, .{});
    defer dir.close(io);
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const length = try dir.realPath(io, &buffer);
    return std.fs.path.join(allocator, &.{ buffer[0..length], ".zigide-settings.json" });
}

fn print(raw: *anyopaque, action: config_commands.Action, configuration: *const config.Configuration) !void {
    const writer: *std.Io.Writer = @ptrCast(@alignCast(raw));
    if (action.resource()) |resource| return printFile(writer, resource, configuration.file(resource));

    switch (action) {
        .inspect_settings => {
            for (std.enums.values(config.settings.Key)) |key| {
                const descriptor = config.settings.descriptors.get(key);
                const effective = configuration.settings.get(key);
                try writer.print("{s} = ", .{descriptor.name});
                switch (effective.value) {
                    .integer => |value| try writer.print("{d}", .{value}),
                    .boolean => |value| try writer.print("{s}", .{if (value) "true" else "false"}),
                }
                try writer.print(" ({s})\n", .{@tagName(effective.source)});
            }
            try printFile(writer, .user_settings, configuration.file(.user_settings));
            try printFile(writer, .workspace_settings, configuration.file(.workspace_settings));
        },
        .inspect_keybindings => {
            const candidates = configuration.candidates();
            var index: usize = 0;
            while (candidates.at(index)) |candidate| : (index += 1) {
                const binding = candidate.binding;
                try printStroke(writer, binding.chord.first);
                if (binding.chord.second) |second| {
                    try writer.writeByte(' ');
                    try printStroke(writer, second);
                }
                try writer.print(" = {s} ({s} entry {d})", .{ binding.command, @tagName(candidate.source), binding.entry });
                for (0..index) |higher| {
                    const previous = candidates.at(higher).?;
                    if (candidate.conflict(previous)) |conflict| {
                        try writer.print(" [{s} with {s} entry {d}]", .{ @tagName(conflict), @tagName(previous.source), previous.binding.entry });
                        break;
                    }
                }
                try writer.writeByte('\n');
            }
            try printFile(writer, .user_keybindings, configuration.file(.user_keybindings));
        },
        else => unreachable,
    }
}

fn printStroke(writer: *std.Io.Writer, stroke: config.keybindings.Stroke) !void {
    var modifiers = stroke.modifiers.iterator();
    while (modifiers.next()) |modifier| try writer.print("{s}+", .{@tagName(modifier)});
    try writer.writeAll(@tagName(stroke.key));
}

fn printFile(writer: *std.Io.Writer, resource: config.Resource, file: config.FileView) !void {
    if (file.path) |path| try writer.print("{s} {f}\n", .{ @tagName(resource), std.zig.fmtString(path) });
    if (file.read_error) |err| try writer.print("  {s}\n", .{@errorName(err)});
    for (file.diagnostics) |diagnostic| {
        try writer.print("  {d}:{d} {s}", .{ diagnostic.line, diagnostic.column, @tagName(diagnostic.code) });
        if (diagnostic.key) |key| try writer.print(" {f}", .{std.zig.fmtString(key)});
        if (diagnostic.entry) |entry| try writer.print(" entry {d}", .{entry});
        try writer.writeByte('\n');
    }
}
