//! An immutable snapshot of local extension metadata. Discovery has only a
//! read-only filesystem port and cannot activate code.
const std = @import("std");
const packages = @import("ports").extension_packages;
const FileStamp = @import("ports").FileStamp;
const manifest = @import("extension_manifest.zig");

pub const max_directory_entries = 128;
pub const Roots = struct { user: ?[]const u8 = null, development: ?[]const u8 = null };
pub const Origin = enum { development, user };
pub const RootStatus = enum { not_configured, missing, unavailable, too_many_entries, scanned };
pub const Status = enum {
    inactive,
    invalid_package_directory,
    manifest_missing,
    manifest_unreadable,
    manifest_too_large,
    manifest_too_deep,
    malformed_manifest,
    invalid_manifest,
    unsupported_manifest,
    incompatible_protocol,
    unknown_required_permission,
    platform_unavailable,
    invalid_entrypoint_path,
    entrypoint_missing,
    entrypoint_unreadable,
    entrypoint_not_executable,
    entrypoint_wrong_format,
    package_changed,
    duplicate_id,
    shadowed,
};

pub const Entrypoint = packages.Executable;
pub const Entry = struct {
    origin: Origin,
    name: []const u8,
    status: Status = .invalid_package_directory,
    identity: ?manifest.Identity = null,
    manifest: ?manifest.Manifest = null,
    manifest_stamp: ?FileStamp = null,
    entrypoint: ?Entrypoint = null,
};

pub const Catalog = struct {
    arena: std.heap.ArenaAllocator,
    entries: []const Entry,
    roots: std.EnumArray(Origin, RootStatus),
    package_storage: []std.heap.ArenaAllocator,

    pub fn deinit(self: *Catalog) void {
        for (self.package_storage) |*storage| storage.deinit();
        self.arena.deinit();
        self.* = undefined;
    }

    pub const Command = struct {
        owner: *const Entry,
        contribution: manifest.Contribution,
    };

    /// IDs can overlap when one package ID prefixes another. Never pick an
    /// owner by discovery order in that case.
    pub fn command(self: *const Catalog, id: []const u8) error{AmbiguousCommand}!?Command {
        var found: ?Command = null;
        for (self.entries) |*entry| {
            if (entry.status != .inactive) continue;
            for (entry.manifest.?.commands) |contribution| {
                if (!std.mem.eql(u8, contribution.id, id)) continue;
                if (found != null) return error.AmbiguousCommand;
                found = .{ .owner = entry, .contribution = contribution };
            }
        }
        return found;
    }
};

pub fn discover(allocator: std.mem.Allocator, source: packages.Source, roots: Roots) std.mem.Allocator.Error!Catalog {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const a = arena.allocator();
    var entries: std.ArrayList(Entry) = .empty;
    var storage: std.ArrayList(std.heap.ArenaAllocator) = .empty;
    errdefer for (storage.items) |*owned| owned.deinit();
    var statuses: std.EnumArray(Origin, RootStatus) = .initFill(.not_configured);
    for (std.enums.values(Origin)) |origin| {
        const path = switch (origin) {
            .development => roots.development,
            .user => roots.user,
        } orelse continue;
        const status = try scanRoot(a, allocator, source, origin, path, &entries, &storage);
        statuses.set(origin, status);
    }
    try resolveDuplicates(a, entries.items);
    return .{ .arena = arena, .entries = entries.items, .roots = statuses, .package_storage = storage.items };
}

fn scanRoot(a: std.mem.Allocator, allocator: std.mem.Allocator, source: packages.Source, origin: Origin, path: []const u8, entries: *std.ArrayList(Entry), storage: *std.ArrayList(std.heap.ArenaAllocator)) !RootStatus {
    const dir = source.open(source.context, allocator, path) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.FileNotFound => .missing,
        else => .unavailable,
    };
    defer dir.close(dir.context);
    var scratch = std.heap.ArenaAllocator.init(allocator);
    defer scratch.deinit();
    var pending: std.ArrayList(packages.Entry) = .empty;
    var seen: usize = 0;
    while (dir.next(dir.context) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => .unavailable,
    }) |entry| {
        if (seen == max_directory_entries) return .too_many_entries;
        seen += 1;
        if (entry.kind == .other or entry.name.len == 0 or entry.name[0] == '.') continue;
        try pending.append(scratch.allocator(), .{ .name = try scratch.allocator().dupe(u8, entry.name), .kind = entry.kind });
    }
    std.mem.sort(packages.Entry, pending.items, {}, nameLess);
    for (pending.items) |candidate| {
        var entry: Entry = .{ .origin = origin, .name = try a.dupe(u8, candidate.name) };
        if (candidate.kind == .directory) {
            try inspect(a, allocator, source.platform, dir, &entry, storage);
        }
        try entries.append(a, entry);
    }
    return .scanned;
}

fn nameLess(_: void, left: packages.Entry, right: packages.Entry) bool {
    return std.mem.order(u8, left.name, right.name) == .lt;
}

fn inspect(a: std.mem.Allocator, allocator: std.mem.Allocator, platform: packages.Platform, dir: packages.Directory, entry: *Entry, storage: *std.ArrayList(std.heap.ArenaAllocator)) !void {
    const package = dir.openPackage(dir.context, entry.name) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        return;
    };
    defer package.close(package.context);
    var bytes = package.readManifest(package.context, allocator, manifest.max_bytes) catch |err| {
        entry.status = switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.FileNotFound => .manifest_missing,
            error.FileTooLarge => .manifest_too_large,
            error.InvalidUtf8 => .malformed_manifest,
            error.ExternalChange => .package_changed,
            else => .manifest_unreadable,
        };
        return;
    };
    defer bytes.deinit();
    var arena = std.heap.ArenaAllocator.init(allocator);
    var keep = false;
    defer if (!keep) arena.deinit();
    const owned = arena.allocator();
    const raw = manifest.decode(owned, bytes.bytes) catch |err| {
        entry.status = try parseStatus(err);
        return;
    };
    const identity = manifest.identity(raw) orelse {
        entry.status = .invalid_manifest;
        return;
    };
    entry.identity = .{
        .id = try a.dupe(u8, identity.id),
        .version = try a.dupe(u8, identity.version),
        .name = try a.dupe(u8, identity.name),
    };
    const parsed = manifest.parse(owned, raw, identity) catch |err| {
        entry.status = try parseStatus(err);
        return;
    };
    if (parsed.protocol.major != 1) {
        entry.status = .incompatible_protocol;
        return;
    }
    if (!manifest.supportsRequired(parsed.required)) {
        entry.status = .unknown_required_permission;
        return;
    }
    if (parsed.executable_package) {
        if (platform != .macos_arm64 or parsed.native == null) {
            entry.status = .platform_unavailable;
            return;
        }
        const path = parsed.native.?;
        const stamp = package.inspectExecutable(package.context, path) catch |err| {
            entry.status = switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.FileNotFound => .entrypoint_missing,
                error.InvalidPath, error.SymLinkLoop, error.NotDir, error.NotFile => .invalid_entrypoint_path,
                error.NotExecutable => .entrypoint_not_executable,
                error.InvalidExecutable => .entrypoint_wrong_format,
                error.ExternalChange => .package_changed,
                else => .entrypoint_unreadable,
            };
            return;
        };
        entry.entrypoint = .{ .path = path, .stamp = stamp };
    }
    package.verify(package.context, bytes.stamp, entry.entrypoint) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        entry.entrypoint = null;
        entry.status = .package_changed;
        return;
    };
    try storage.append(a, arena);
    keep = true;
    entry.manifest = parsed;
    entry.manifest_stamp = bytes.stamp;
    entry.status = .inactive;
}

fn parseStatus(err: manifest.ParseError) std.mem.Allocator.Error!Status {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.ManifestTooLarge => .manifest_too_large,
        error.ManifestTooDeep => .manifest_too_deep,
        error.MalformedManifest => .malformed_manifest,
        error.InvalidManifest => .invalid_manifest,
        error.InvalidPackagePath => .invalid_entrypoint_path,
        error.UnsupportedManifestVersion => .unsupported_manifest,
    };
}

fn resolveDuplicates(a: std.mem.Allocator, entries: []Entry) !void {
    const Count = struct { development: usize = 0, user: usize = 0 };
    var counts: std.StringHashMap(Count) = .init(a);
    defer counts.deinit();
    for (entries) |entry| {
        if (entry.status != .inactive) continue;
        const count = try counts.getOrPut(entry.identity.?.id);
        if (!count.found_existing) count.value_ptr.* = .{};
        switch (entry.origin) {
            .development => count.value_ptr.development += 1,
            .user => count.value_ptr.user += 1,
        }
    }
    for (entries) |*entry| {
        if (entry.status != .inactive) continue;
        const count = counts.get(entry.identity.?.id).?;
        if (count.development > 1 or (count.development == 0 and count.user > 1)) {
            entry.status = .duplicate_id;
        } else if (count.development == 1 and entry.origin == .user) {
            entry.status = .shadowed;
        }
    }
}
