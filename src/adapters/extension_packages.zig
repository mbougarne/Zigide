//! macOS/POSIX package discovery. Every package and leaf is opened relative
//! to a directory descriptor and with symbolic links disabled.
const std = @import("std");
const builtin = @import("builtin");
const ports = @import("ports");
const Packages = ports.extension_packages;
const Launch = ports.extension_process.Launch;
const Pipe = @import("protocol/live_pipe.zig").Pipe;
const LocalFiles = @import("safe_files.zig").LocalFiles;
const macho = @import("extension_macho.zig");
/// Descriptor-relative, no-follow opens have no Windows port yet (ADR-0006).
pub const unsupported_os = builtin.os.tag == .windows;

pub const LocalExtensionPackages = struct {
    io: std.Io,

    pub fn launch(self: *LocalExtensionPackages, a: std.mem.Allocator, target: Launch) !Pipe {
        if (unsupported_os) return error.UnsupportedPlatform;
        if (self.port().platform != .macos_arm64) return error.UnsupportedPlatform;
        const root = try open(self, a, target.root);
        defer root.close(root.context);
        const package = try root.openPackage(root.context, target.name);
        defer package.close(package.context);
        const opened: *OpenedPackage = @ptrCast(@alignCast(package.context));
        const path = try std.fmt.allocPrint(a, "./{s}", .{target.executable.path});
        defer a.free(path);
        var env: std.process.Environ.Map = .init(a);
        defer env.deinit();
        try env.put("PATH", "/usr/bin:/bin");
        const stamp = try package.inspectExecutable(package.context, target.executable.path);
        if (!stamp.eql(target.executable.stamp)) return error.ExternalChange;
        try package.verify(package.context, target.manifest, target.executable);
        return Pipe.startAt(a, self.io, &.{path}, &env, .{ .dir = opened.dir });
    }

    pub fn port(self: *LocalExtensionPackages) Packages.Source {
        return .{
            .context = self,
            .platform = if (builtin.os.tag == .macos and builtin.cpu.arch == .aarch64) .macos_arm64 else .unsupported,
            .open = open,
        };
    }

    fn open(raw: *anyopaque, a: std.mem.Allocator, path: []const u8) !Packages.Directory {
        if (unsupported_os) return error.UnsupportedPlatform;
        const self: *LocalExtensionPackages = @ptrCast(@alignCast(raw));
        const io = self.io;
        if (!std.fs.path.isAbsolute(path) or path[0] != '/' or std.mem.indexOfScalar(u8, path, 0) != null) return error.InvalidPath;
        const absolute = try std.Io.Dir.openDirAbsolute(io, "/", .{ .follow_symlinks = false });
        defer absolute.close(io);
        const dir = try walk(io, absolute, path[1..], true);
        errdefer dir.close(io);
        const scan = try a.create(Scan);
        scan.* = .{ .a = a, .io = io, .dir = dir, .iterator = dir.iterate() };
        return .{ .context = scan, .next = Scan.next, .openPackage = Scan.openPackage, .close = Scan.close };
    }
};

const Scan = struct {
    a: std.mem.Allocator,
    io: std.Io,
    dir: std.Io.Dir,
    iterator: std.Io.Dir.Iterator,

    fn next(raw: *anyopaque) !?Packages.Entry {
        const self: *Scan = @ptrCast(@alignCast(raw));
        const entry = (try self.iterator.next(self.io)) orelse return null;
        return .{ .name = entry.name, .kind = switch (entry.kind) {
            .directory => .directory,
            .sym_link => .link,
            else => .other,
        } };
    }

    fn openPackage(raw: *anyopaque, name: []const u8) !Packages.Package {
        const self: *Scan = @ptrCast(@alignCast(raw));
        if (!validPart(name)) return error.InvalidPath;
        const dir = try self.dir.openDir(self.io, name, .{ .follow_symlinks = false });
        errdefer dir.close(self.io);
        const package = try self.a.create(OpenedPackage);
        package.* = .{ .a = self.a, .io = self.io, .dir = dir, .parent = self.dir, .name = name };
        return .{ .context = package, .readManifest = OpenedPackage.readManifest, .inspectExecutable = OpenedPackage.inspectExecutable, .verify = OpenedPackage.verify, .close = OpenedPackage.close };
    }

    fn close(raw: *anyopaque) void {
        const self: *Scan = @ptrCast(@alignCast(raw));
        self.dir.close(self.io);
        self.a.destroy(self);
    }
};

const OpenedPackage = struct {
    a: std.mem.Allocator,
    io: std.Io,
    dir: std.Io.Dir,
    parent: std.Io.Dir,
    name: []const u8,

    fn readManifest(raw: *anyopaque, a: std.mem.Allocator, max_bytes: usize) !ports.FileData {
        const self: *OpenedPackage = @ptrCast(@alignCast(raw));
        _ = try regularLeaf(self.io, self.dir, "zigide-extension.json");
        var files: LocalFiles = .{ .io = self.io, .max_bytes = max_bytes };
        return files.readAt(a, self.dir, "zigide-extension.json");
    }

    fn inspectExecutable(raw: *anyopaque, path: []const u8) !ports.FileStamp {
        const self: *OpenedPackage = @ptrCast(@alignCast(raw));
        const parent = try fileParent(self.io, self.dir, path);
        defer parent.dir.close(self.io);
        const named = try regularLeaf(self.io, parent.dir, parent.leaf);
        const descriptor = try std.posix.openat(parent.dir.handle, parent.leaf, .{
            .ACCMODE = .RDONLY,
            .NONBLOCK = true,
            .NOFOLLOW = true,
            .CLOEXEC = true,
        }, 0);
        const file: std.Io.File = .{ .handle = descriptor, .flags = .{ .nonblocking = true } };
        defer file.close(self.io);
        const info = try file.stat(self.io);
        const stamp = LocalFiles.stamp(info);
        if (info.kind != .file or !stamp.eql(named)) return error.ExternalChange;
        if (info.permissions.toMode() & 0o111 == 0) return error.NotExecutable;
        parent.dir.access(self.io, parent.leaf, .{ .execute = true, .follow_symlinks = false }) catch return error.NotExecutable;
        try macho.check(self.a, self.io, file, info.size);
        if (!stamp.eql(LocalFiles.stamp(try file.stat(self.io)))) return error.ExternalChange;
        return stamp;
    }

    fn verify(raw: *anyopaque, manifest_stamp: ports.FileStamp, executable: ?Packages.Executable) !void {
        const self: *OpenedPackage = @ptrCast(@alignCast(raw));
        const named = try self.parent.statFile(self.io, self.name, .{ .follow_symlinks = false });
        if (named.kind != .directory or !LocalFiles.stamp(named).eql(LocalFiles.stamp(try self.dir.stat(self.io)))) return error.ExternalChange;
        if (!manifest_stamp.eql(try regularLeaf(self.io, self.dir, "zigide-extension.json"))) return error.ExternalChange;
        if (executable) |entry| {
            const parent = try fileParent(self.io, self.dir, entry.path);
            defer parent.dir.close(self.io);
            if (!entry.stamp.eql(try regularLeaf(self.io, parent.dir, parent.leaf))) return error.ExternalChange;
        }
    }

    fn close(raw: *anyopaque) void {
        const self: *OpenedPackage = @ptrCast(@alignCast(raw));
        self.dir.close(self.io);
        self.a.destroy(self);
    }
};

fn regularLeaf(io: std.Io, dir: std.Io.Dir, leaf: []const u8) !ports.FileStamp {
    const info = try dir.statFile(io, leaf, .{ .follow_symlinks = false });
    if (info.kind != .file) return error.NotFile;
    return LocalFiles.stamp(info);
}

fn validPart(part: []const u8) bool {
    return part.len != 0 and !std.mem.eql(u8, part, ".") and !std.mem.eql(u8, part, "..") and std.mem.indexOfAny(u8, part, "/\x00") == null;
}

fn walk(io: std.Io, root: std.Io.Dir, relative: []const u8, iterate: bool) !std.Io.Dir {
    var dir = try root.openDir(io, ".", .{ .iterate = iterate, .follow_symlinks = false });
    errdefer dir.close(io);
    if (relative.len == 0) return dir;
    var parts = std.mem.splitScalar(u8, relative, '/');
    while (parts.next()) |part| {
        if (!validPart(part)) return error.InvalidPath;
        const child = try dir.openDir(io, part, .{ .iterate = iterate, .follow_symlinks = false });
        dir.close(io);
        dir = child;
    }
    return dir;
}

fn fileParent(io: std.Io, dir: std.Io.Dir, path: []const u8) !struct { dir: std.Io.Dir, leaf: []const u8 } {
    if (path.len == 0 or std.fs.path.isAbsolute(path) or path[path.len - 1] == '/') return error.InvalidPath;
    const separator = std.mem.lastIndexOfScalar(u8, path, '/');
    const leaf = if (separator) |index| path[index + 1 ..] else path;
    if (!validPart(leaf)) return error.InvalidPath;
    return .{ .dir = try walk(io, dir, if (separator) |index| path[0..index] else "", false), .leaf = leaf };
}
