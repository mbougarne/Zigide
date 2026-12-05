const std = @import("std");
const posix = std.posix;

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(a);
    const mode = if (args.len > 1) args[1] else blk: {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, "task-mode", a, .limited(64));
        break :blk std.mem.trim(u8, bytes, " \t\r\n");
    };
    const stdout = std.Io.File.stdout();
    const stderr = std.Io.File.stderr();
    if (std.mem.eql(u8, mode, "stream")) {
        try stdout.writeStreamingAll(io, "stdout أولًا\n");
        try std.Io.sleep(io, .fromSeconds(5), .awake);
        try stderr.writeStreamingAll(io, "stderr ثانيًا\n");
        try std.Io.sleep(io, .fromSeconds(5), .awake);
        try stdout.writeStreamingAll(io, "stdout أخيرًا\n");
    } else if (std.mem.eql(u8, mode, "flood")) {
        var child = try spawn(io, args[0], "flood-stdout");
        defer child.kill(io);
        try flood(io, stderr);
        if ((try child.wait(io)).exited != 0) return error.FloodChildFailed;
    } else if (std.mem.eql(u8, mode, "flood-stdout")) {
        try flood(io, stdout);
    } else if (std.mem.eql(u8, mode, "descendant")) {
        _ = try spawn(io, args[0], "ignore-term");
    } else if (std.mem.eql(u8, mode, "ignore-term")) {
        posix.sigaction(.TERM, &.{ .handler = .{ .handler = ignore }, .mask = posix.sigemptyset(), .flags = 0 }, null);
        var buffer: [64]u8 = undefined;
        const ready = try std.fmt.bufPrint(&buffer, "descendant ready {d}\n", .{std.c.getpid()});
        try stdout.writeStreamingAll(io, ready);
        stdout.close(io);
        stderr.close(io);
        try std.Io.sleep(io, .fromSeconds(25), .awake);
    } else if (std.mem.eql(u8, mode, "hold")) {
        try stdout.writeStreamingAll(io, "task ready\n");
        try std.Io.sleep(io, .fromSeconds(25), .awake);
    } else if (std.mem.eql(u8, mode, "signal")) {
        try posix.kill(std.c.getpid(), .TERM);
    } else if (std.mem.eql(u8, mode, "exit")) {
        std.process.exit(7);
    } else return error.UnknownTaskFixtureMode;
}

fn spawn(io: std.Io, executable: []const u8, mode: []const u8) !std.process.Child {
    return std.process.spawn(io, .{
        .argv = &.{ executable, mode },
        .stdin = .ignore,
        .stdout = .inherit,
        .stderr = .inherit,
    });
}

fn flood(io: std.Io, file: std.Io.File) !void {
    const bytes: [4096]u8 = @splat('x');
    for (0..64) |_| try file.writeStreamingAll(io, &bytes);
    try file.writeStreamingAll(io, "\n");
}

fn ignore(_: posix.SIG) callconv(.c) void {}
