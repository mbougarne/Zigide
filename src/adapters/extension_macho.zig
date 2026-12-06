//! Inspect executable metadata without loading or mapping the binary.
const std = @import("std");
const macho = std.macho;

const max_slices = 64;
const max_commands_bytes = 128 * 1024;
const Slice = struct { offset: u64, size: u64 };

pub fn check(allocator: std.mem.Allocator, io: std.Io, file: std.Io.File, file_size: u64) !void {
    var prefix: [8]u8 = undefined;
    if (try file.readPositionalAll(io, &prefix, 0) != prefix.len) return error.InvalidExecutable;
    const magic = std.mem.readInt(u32, prefix[0..4], .big);
    if (magic != macho.FAT_MAGIC and magic != macho.FAT_MAGIC_64) {
        if (!try nativeSlice(allocator, io, file, .{ .offset = 0, .size = file_size })) return error.InvalidExecutable;
        return;
    }

    const wide = magic == macho.FAT_MAGIC_64;
    const entry_size: u64 = if (wide) 32 else 20;
    const count = std.mem.readInt(u32, prefix[4..8], .big);
    if (count == 0 or count > max_slices) return error.InvalidExecutable;
    const table_end = 8 + entry_size * count;
    if (table_end > file_size) return error.InvalidExecutable;
    var slices: [max_slices]Slice = undefined;
    var matched = false;
    for (0..count) |index| {
        var entry: [32]u8 = undefined;
        const record = entry[0..@intCast(entry_size)];
        if (try file.readPositionalAll(io, record, 8 + index * entry_size) != record.len) return error.InvalidExecutable;
        const cpu = std.mem.readInt(u32, record[0..4], .big);
        const offset = if (wide) std.mem.readInt(u64, record[8..16], .big) else std.mem.readInt(u32, record[8..12], .big);
        const size = if (wide) std.mem.readInt(u64, record[16..24], .big) else std.mem.readInt(u32, record[12..16], .big);
        const alignment = if (wide) std.mem.readInt(u32, record[24..28], .big) else std.mem.readInt(u32, record[16..20], .big);
        if (alignment >= 64 or offset % (@as(u64, 1) << @intCast(alignment)) != 0) return error.InvalidExecutable;
        if (offset < table_end or offset > file_size or size == 0 or size > file_size - offset) return error.InvalidExecutable;
        for (slices[0..index]) |previous| {
            if (offset < previous.offset + previous.size and previous.offset < offset + size) return error.InvalidExecutable;
        }
        const slice: Slice = .{ .offset = offset, .size = size };
        slices[index] = slice;
        if (cpu == macho.CPU_TYPE_ARM64 and !matched) matched = try nativeSlice(allocator, io, file, slice);
    }
    if (!matched) return error.InvalidExecutable;
}

fn nativeSlice(a: std.mem.Allocator, io: std.Io, file: std.Io.File, slice: Slice) !bool {
    var header: [@sizeOf(macho.mach_header_64)]u8 = undefined;
    if (slice.size < header.len or try file.readPositionalAll(io, &header, slice.offset) != header.len) return false;
    if (std.mem.readInt(u32, header[0..4], .little) != macho.MH_MAGIC_64 or
        std.mem.readInt(u32, header[4..8], .little) != macho.CPU_TYPE_ARM64 or
        std.mem.readInt(u32, header[12..16], .little) != macho.MH_EXECUTE) return false;

    const count = std.mem.readInt(u32, header[16..20], .little);
    const size = std.mem.readInt(u32, header[20..24], .little);
    if (count == 0 or count > size / 8 or size > max_commands_bytes or size > slice.size - header.len) return false;
    const commands = try a.alloc(u8, size);
    defer a.free(commands);
    if (try file.readPositionalAll(io, commands, slice.offset + header.len) != size) return false;
    var remaining: []const u8 = commands;
    var platform: ?bool = null;
    var entry = false;
    var segment = false;
    for (0..count) |_| {
        if (remaining.len < 8) return false;
        const kind = std.mem.readInt(u32, remaining[0..4], .little);
        const length = std.mem.readInt(u32, remaining[4..8], .little);
        if (length < 8 or length % 8 != 0 or length > remaining.len) return false;
        switch (kind) {
            @intFromEnum(macho.LC.BUILD_VERSION) => {
                if (length < @sizeOf(macho.build_version_command) or platform != null) return false;
                platform = std.mem.readInt(u32, remaining[8..12], .little) == @intFromEnum(macho.PLATFORM.MACOS);
            },
            @intFromEnum(macho.LC.VERSION_MIN_MACOSX) => {
                if (length < @sizeOf(macho.version_min_command) or platform != null) return false;
                platform = true;
            },
            @intFromEnum(macho.LC.MAIN) => {
                if (length < 24 or std.mem.readInt(u64, remaining[8..16], .little) >= slice.size) return false;
                entry = true;
            },
            @intFromEnum(macho.LC.UNIXTHREAD) => {
                if (length < 16) return false;
                entry = true;
            },
            @intFromEnum(macho.LC.SEGMENT_64) => {
                if (length < @sizeOf(macho.segment_command_64)) return false;
                const offset = std.mem.readInt(u64, remaining[40..48], .little);
                const bytes = std.mem.readInt(u64, remaining[48..56], .little);
                if (offset > slice.size or bytes > slice.size - offset) return false;
                segment = true;
            },
            else => {},
        }
        remaining = remaining[length..];
    }
    return remaining.len == 0 and (platform orelse false) and entry and segment;
}
