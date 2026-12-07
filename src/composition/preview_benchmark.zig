//! Development-only fixture and CSV sampling for the native Metal workbench.
const std = @import("std");

// SDK sys/resource.h, RUSAGE_INFO_V0. The fixed layout avoids pulling Mach
// message descriptors from libproc.h into Zig's C translation.
const ResourceUsage = extern struct {
    uuid: [16]u8,
    user_time: u64,
    system_time: u64,
    idle_wakeups: u64,
    interrupt_wakeups: u64,
    pageins: u64,
    wired_size: u64,
    resident_size: u64,
    footprint: u64,
    started_at: u64,
    exited_at: u64,
};
extern "c" fn proc_pid_rusage(c_int, c_int, *ResourceUsage) c_int;

pub const row = "// Zig ١٢٣ نص عربي é 関数 — preview edit and scroll\n";
pub const long_line_bytes = 16 * 1024;
pub const marker = "علامة نهاية القياس";
pub const fixture_name = "نص-القياس.zig";
pub const search_name = "بحث-القياس.zig";
pub const fixture_bytes = 4 * 1024 * 1024;
pub const last_sample_frame = 66;

pub const Trial = struct {
    root: []const u8,
    launched_at: i96,
    frame: usize = 0,
    started_at: i96 = 0,
    idle_until: ?i96 = null,
    search_started: ?i96 = null,
    quit_started: ?i96 = null,
};

pub fn fixture(io: std.Io, directory: std.Io.Dir, allocator: std.mem.Allocator) !void {
    const bytes = try allocator.alloc(u8, fixture_bytes);
    defer allocator.free(bytes);
    fill(bytes, long_line_bytes + 1, null);
    bytes[0..2].* = "//".*;
    bytes[long_line_bytes] = '\n';
    try directory.writeFile(io, .{ .sub_path = fixture_name, .data = bytes });
    const searchable = bytes[0 .. 256 * 1024];
    fill(searchable, 0, "// " ++ marker);
    try directory.writeFile(io, .{ .sub_path = search_name, .data = searchable });
    try directory.writeFile(io, .{ .sub_path = ".zigide-search-ignore", .data = fixture_name ++ "\n" });
}

fn fill(bytes: []u8, start: usize, final_line: ?[]const u8) void {
    @memset(bytes, ' ');
    const suffix = final_line orelse "// End of generated preview fixture";
    var offset = start;
    while (offset + row.len + suffix.len < bytes.len) : (offset += row.len) {
        @memcpy(bytes[offset..][0..row.len], row);
    }
    @memcpy(bytes[offset..][0..suffix.len], suffix);
    bytes[bytes.len - 1] = '\n';
}

pub fn now(io: std.Io) i96 {
    return std.Io.Clock.awake.now(io).nanoseconds;
}

pub fn rss() !u64 {
    var usage: ResourceUsage = undefined;
    if (proc_pid_rusage(std.c.getpid(), 0, &usage) != 0) return error.PreviewMemoryUnavailable;
    return usage.resident_size;
}

pub fn sample(metric: []const u8, sequence: usize, elapsed_ns: i96, resident_bytes: u64) void {
    std.debug.print("preview,{s},{d},{d},{d}\n", .{ metric, sequence, elapsed_ns, resident_bytes });
}
