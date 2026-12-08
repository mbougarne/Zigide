const std = @import("std");
const Process = @import("ports").extension_process;
const LocalPackages = @import("extension_packages.zig").LocalExtensionPackages;
const Pipe = @import("protocol/live_pipe.zig").Pipe;

pub const LocalExtensionProcess = struct {
    io: std.Io,

    pub fn factory(self: *LocalExtensionProcess) Process.Factory {
        return .{ .context = self, .start = start };
    }

    fn start(raw: *anyopaque, a: std.mem.Allocator, target: Process.Launch) !Process.Session {
        if (@import("extension_packages.zig").unsupported_os) return error.UnsupportedPlatform;
        const self: *LocalExtensionProcess = @ptrCast(@alignCast(raw));
        const pipe = try a.create(Pipe);
        errdefer a.destroy(pipe);
        var packages: LocalPackages = .{ .io = self.io };
        pipe.* = try packages.launch(a, target);
        return .{ .context = pipe, .send = send, .receive = receive, .advance = advance, .closeInput = closeInput, .exited = exited, .reap = reap, .kill = kill, .close = close };
    }
};

fn get(raw: *anyopaque) *Pipe {
    return @ptrCast(@alignCast(raw));
}

fn send(raw: *anyopaque, message: []const u8) !void {
    try get(raw).send(message);
}

fn receive(raw: *anyopaque, budget: *usize) !?[]u8 {
    return get(raw).receive(budget);
}

fn advance(raw: *anyopaque) !usize {
    const pipe = get(raw);
    const before = pipe.stderr_bytes;
    try pipe.advance();
    return pipe.stderr_bytes - before;
}

fn closeInput(raw: *anyopaque) void {
    get(raw).close_input = true;
}

fn exited(raw: *anyopaque) !bool {
    const pipe = get(raw);
    return try pipe.leaderExited() or pipe.child.stdout == null;
}

fn reap(raw: *anyopaque) !?u8 {
    return get(raw).reap();
}

fn kill(raw: *anyopaque) !void {
    try get(raw).killGroup();
}

fn close(raw: *anyopaque) void {
    const pipe = get(raw);
    const a = pipe.a;
    pipe.deinit();
    a.destroy(pipe);
}
