const std = @import("std");
const ports = @import("ports");
const LocalFiles = @import("safe_files.zig").LocalFiles;

pub const LocalTree = struct {
    io: std.Io,
    files: *LocalFiles,

    pub fn port(self: *LocalTree) ports.WorkspaceTree {
        return .{ .context = self, .open = open, .read = read };
    }

    const Scan = struct {
        allocator: std.mem.Allocator,
        io: std.Io,
        iterator: std.Io.Dir.Iterator,

        fn next(raw: *anyopaque) !?ports.DirectoryEntry {
            const self: *Scan = @ptrCast(@alignCast(raw));
            const entry = (try self.iterator.next(self.io)) orelse return null;
            return .{
                .name = entry.name,
                .kind = switch (entry.kind) {
                    .directory => .folder,
                    .file => .file,
                    else => .blocked,
                },
            };
        }

        fn close(raw: *anyopaque) void {
            const self: *Scan = @ptrCast(@alignCast(raw));
            self.iterator.reader.dir.close(self.io);
            self.allocator.destroy(self);
        }
    };

    fn validPart(part: []const u8) bool {
        return part.len != 0 and !std.mem.eql(u8, part, ".") and !std.mem.eql(u8, part, "..") and std.mem.indexOfScalar(u8, part, 0) == null;
    }

    fn folder(self: *LocalTree, root: []const u8, relative: []const u8) !std.Io.Dir {
        var dir = try std.Io.Dir.openDirAbsolute(self.io, root, .{ .iterate = true, .follow_symlinks = false });
        errdefer dir.close(self.io);
        var physical_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const length = try dir.realPath(self.io, &physical_buffer);
        if (!std.mem.eql(u8, root, physical_buffer[0..length])) return error.OutsideWorkspace;
        if (relative.len == 0) return dir;
        var parts = std.mem.splitScalar(u8, relative, '/');
        while (parts.next()) |part| {
            if (!validPart(part)) return error.InvalidPath;
            const child = try dir.openDir(self.io, part, .{ .iterate = true, .follow_symlinks = false });
            dir.close(self.io);
            dir = child;
        }
        return dir;
    }

    fn open(raw: *anyopaque, a: std.mem.Allocator, root: []const u8, relative: []const u8) !ports.Directory {
        const self: *LocalTree = @ptrCast(@alignCast(raw));
        const scan = try a.create(Scan);
        errdefer a.destroy(scan);
        const dir = try self.folder(root, relative);
        scan.* = .{ .allocator = a, .io = self.io, .iterator = dir.iterate() };
        return .{ .context = scan, .next = Scan.next, .close = Scan.close };
    }

    fn read(raw: *anyopaque, a: std.mem.Allocator, root: []const u8, relative: []const u8) !ports.FileData {
        const self: *LocalTree = @ptrCast(@alignCast(raw));
        const parent = try self.fileParent(root, relative);
        defer parent.dir.close(self.io);
        return self.files.readAt(a, parent.dir, parent.leaf);
    }

    pub fn createEmpty(self: *LocalTree, root: []const u8, relative: []const u8) !void {
        if (!std.unicode.utf8ValidateSlice(relative)) return error.InvalidPath;
        const parent = try self.fileParent(root, relative);
        defer parent.dir.close(self.io);
        const file = try parent.dir.createFile(self.io, parent.leaf, .{ .exclusive = true });
        file.close(self.io);
    }

    pub fn stamp(self: *LocalTree, root: []const u8, relative: []const u8) !ports.FileStamp {
        const parent = try self.fileParent(root, relative);
        defer parent.dir.close(self.io);
        const info = try parent.dir.statFile(self.io, parent.leaf, .{ .follow_symlinks = false });
        if (info.kind != .file) return error.NotFile;
        return LocalFiles.stamp(info);
    }

    fn fileParent(self: *LocalTree, root: []const u8, relative: []const u8) !struct { dir: std.Io.Dir, leaf: []const u8 } {
        if (relative.len == 0 or std.fs.path.isAbsolute(relative) or relative[relative.len - 1] == '/') return error.InvalidPath;
        const leaf = std.fs.path.basename(relative);
        if (!validPart(leaf)) return error.InvalidPath;
        const dir = try self.folder(root, std.fs.path.dirname(relative) orelse "");
        return .{ .dir = dir, .leaf = leaf };
    }
};

test "workspace tree reads Arabic paths and rejects traversal and symlink swaps" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "work", .default_dir);
    try tmp.dir.createDir(io, "outside", .default_dir);
    try tmp.dir.writeFile(io, .{ .sub_path = "work/مرحبا.zig", .data = "// السَّلَام ١٢٣\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "outside/secret.zig", .data = "outside" });
    // Windows needs Developer Mode or elevation to create symbolic links.
    tmp.dir.symLink(io, "../outside", "work/escape", .{ .is_directory = true }) catch |err|
        return if (@import("builtin").os.tag == .windows and err == error.PermissionDenied) error.SkipZigTest else err;
    try tmp.dir.symLink(io, "loop", "work/loop", .{ .is_directory = true });
    try tmp.dir.symLink(io, "../outside/secret.zig", "work/escaped.zig", .{});
    const dir = try tmp.dir.openDir(io, "work", .{});
    defer dir.close(io);
    var path: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root = path[0..try dir.realPath(io, &path)];
    var files: LocalFiles = .{ .io = io };
    var tree: LocalTree = .{ .io = io, .files = &files };
    const p = tree.port();
    const listing = try p.open(p.context, a, root, "");
    defer listing.close(listing.context);
    var blocked: usize = 0;
    while (try listing.next(listing.context)) |entry| {
        if (entry.kind == .blocked) blocked += 1;
    }
    try std.testing.expectEqual(@as(usize, 3), blocked);
    try std.testing.expectError(error.InvalidPath, p.read(p.context, a, root, "../outside/secret.zig"));
    try std.testing.expectError(error.InvalidPath, p.read(p.context, a, root, "/secret.zig"));
    for ([_][]const u8{ "escape/secret.zig", "escaped.zig", "loop/secret.zig" }) |attempt| {
        if (p.read(p.context, a, root, attempt)) |file| {
            var unexpected = file;
            unexpected.deinit();
            return error.UnapprovedFileOpened;
        } else |_| {}
    }
    var file = try p.read(p.context, a, root, "مرحبا.zig");
    defer file.deinit();
    try std.testing.expectEqualStrings("// السَّلَام ١٢٣\n", file.bytes);
    try tree.createEmpty(root, "جديد.zig");
    try std.testing.expectError(error.PathAlreadyExists, tree.createEmpty(root, "جديد.zig"));
    try std.testing.expectError(error.InvalidPath, tree.createEmpty(root, "../outside/new.zig"));
    try std.testing.expectError(error.PathAlreadyExists, tree.createEmpty(root, "escaped.zig"));
    if (tree.createEmpty(root, "escape/new.zig")) |_| return error.UnapprovedFileCreated else |_| {}
    var created = try p.read(p.context, a, root, "جديد.zig");
    defer created.deinit();
    try std.testing.expectEqual(@as(usize, 0), created.bytes.len);
}
