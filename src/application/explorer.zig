//! Application-thread tree cache. One directory at a time, in bounded batches.
const std = @import("std");
const ports = @import("ports");

pub const Kind = @FieldType(ports.DirectoryEntry, "kind");
pub const State = enum { idle, loading, ready, failed, limited };
pub const Row = struct {
    id: usize,
    depth: u8,
    name: []const u8,
    kind: Kind,
    expanded: bool,
    state: State,
    empty: bool,
};

pub const Explorer = struct {
    arena: std.heap.ArenaAllocator,
    port: ports.WorkspaceTree,
    root: []const u8 = "",
    nodes: std.ArrayList(Node) = .empty,
    scan: ?Scan = null,

    pub const batch_size = 64;
    pub const max_nodes = 2048;
    const max_depth = 32;
    const Scan = struct { node: usize, dir: ports.Directory };
    const Node = struct {
        name: []const u8 = "",
        relative: []const u8 = "",
        kind: Kind = .folder,
        depth: u8 = 0,
        expanded: bool = false,
        state: State = .idle,
        children: std.ArrayList(usize) = .empty,
    };

    pub fn init(a: std.mem.Allocator, port: ports.WorkspaceTree) Explorer {
        return .{ .arena = .init(a), .port = port };
    }

    pub fn deinit(self: *Explorer) void {
        self.stop();
        self.arena.deinit();
    }

    pub fn reset(self: *Explorer, path: ?[]const u8) !void {
        self.stop();
        _ = self.arena.reset(.free_all);
        self.nodes = .empty;
        self.root = "";
        const root = path orelse return;
        const a = self.arena.allocator();
        const owned = try a.dupe(u8, root);
        try self.nodes.append(a, .{ .expanded = true, .state = .loading });
        self.root = owned;
    }

    pub fn toggle(self: *Explorer, id: usize) void {
        if (id >= self.nodes.items.len) return;
        const node = &self.nodes.items[id];
        if (node.kind != .folder) return;
        node.expanded = !node.expanded;
        if (node.expanded and (node.state == .idle or (node.state == .failed and node.children.items.len == 0))) node.state = .loading;
    }

    pub fn relativeFile(self: *Explorer, id: usize) ?[]const u8 {
        if (id >= self.nodes.items.len or self.nodes.items[id].kind != .file) return null;
        return self.nodes.items[id].relative;
    }

    pub fn tick(self: *Explorer) void {
        if (self.scan == null) {
            const id = self.nextFolder(0) orelse return;
            const node = &self.nodes.items[id];
            const dir = self.port.open(self.port.context, self.arena.child_allocator, self.root, node.relative) catch {
                node.state = .failed;
                return;
            };
            self.scan = .{ .node = id, .dir = dir };
        }
        const scan = self.scan.?;
        for (0..batch_size) |_| {
            const entry = (scan.dir.next(scan.dir.context) catch return self.finish(.failed)) orelse return self.finish(.ready);
            if (self.nodes.items.len >= max_nodes) return self.finish(.limited);
            self.append(scan.node, entry) catch return self.finish(.limited);
        }
    }

    fn append(self: *Explorer, parent: usize, entry: ports.DirectoryEntry) !void {
        if (entry.name.len == 0 or std.mem.indexOfAny(u8, entry.name, "/\x00") != null or
            std.mem.eql(u8, entry.name, ".") or std.mem.eql(u8, entry.name, "..")) return;
        const a = self.arena.allocator();
        const node = self.nodes.items[parent];
        const relative = if (node.relative.len == 0) try a.dupe(u8, entry.name) else try std.fs.path.join(a, &.{ node.relative, entry.name });
        const name = if (std.unicode.utf8ValidateSlice(entry.name)) std.fs.path.basename(relative) else "(invalid UTF-8 name)";
        const depth = if (parent == 0) 0 else node.depth + 1;
        const kind: Kind = if (depth == max_depth or !std.unicode.utf8ValidateSlice(entry.name)) .blocked else entry.kind;
        try self.nodes.ensureUnusedCapacity(a, 1);
        try self.nodes.items[parent].children.append(a, self.nodes.items.len);
        self.nodes.appendAssumeCapacity(.{ .name = name, .relative = relative, .kind = kind, .depth = depth });
    }

    fn finish(self: *Explorer, state: State) void {
        const id = self.scan.?.node;
        self.stop();
        self.nodes.items[id].state = state;
        std.mem.sort(usize, self.nodes.items[id].children.items, self.nodes.items, less);
    }

    fn less(nodes: []const Node, lhs: usize, rhs: usize) bool {
        const a = nodes[lhs];
        const b = nodes[rhs];
        if ((a.kind == .folder) != (b.kind == .folder)) return a.kind == .folder;
        return std.mem.order(u8, a.name, b.name) == .lt;
    }

    fn stop(self: *Explorer) void {
        if (self.scan) |scan| scan.dir.close(scan.dir.context);
        self.scan = null;
    }

    fn nextFolder(self: *Explorer, id: usize) ?usize {
        if (id >= self.nodes.items.len) return null;
        const node = self.nodes.items[id];
        if (!node.expanded) return null;
        if (node.state == .loading) return id;
        for (node.children.items) |child| if (self.nextFolder(child)) |next| return next;
        return null;
    }

    pub fn rows(self: *Explorer, a: std.mem.Allocator) ![]const Row {
        if (self.nodes.items.len == 0) return &.{};
        var result: std.ArrayList(Row) = .empty;
        try self.appendRows(a, &result, 0);
        return result.items;
    }

    fn appendRows(self: *Explorer, a: std.mem.Allocator, result: *std.ArrayList(Row), id: usize) !void {
        const node = self.nodes.items[id];
        try result.append(a, .{
            .id = id,
            .depth = node.depth,
            .name = node.name,
            .kind = node.kind,
            .expanded = node.expanded,
            .state = node.state,
            .empty = node.children.items.len == 0,
        });
        if (node.expanded) for (node.children.items) |child| try self.appendRows(a, result, child);
    }
};

test "explorer batches reads, loads children on demand and isolates failed siblings" {
    const Fake = struct {
        reads: usize = 0,
        closes: usize = 0,
        fn open(raw: *anyopaque, _: std.mem.Allocator, _: []const u8, path: []const u8) !ports.Directory {
            if (path.len != 0) return error.AccessDenied;
            return .{ .context = raw, .next = next, .close = close };
        }
        fn next(raw: *anyopaque) !?ports.DirectoryEntry {
            const self: *@This() = @ptrCast(@alignCast(raw));
            defer self.reads += 1;
            return switch (self.reads) {
                1 => .{ .name = "unreadable", .kind = .folder },
                70 => .{ .name = "نص.zig", .kind = .file },
                72 => null,
                else => .{ .name = ".", .kind = .blocked },
            };
        }
        fn close(raw: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            self.closes += 1;
        }
        fn read(_: *anyopaque, _: std.mem.Allocator, _: []const u8, _: []const u8) !ports.FileData {
            return error.UnexpectedRead;
        }
    };
    var fake: Fake = .{};
    var tree = Explorer.init(std.testing.allocator, .{ .context = &fake, .open = Fake.open, .read = Fake.read });
    defer tree.deinit();
    var frame = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer frame.deinit();
    try tree.reset("/sample");
    tree.tick();
    try std.testing.expectEqual(Explorer.batch_size, fake.reads);
    tree.tick();
    const ready = try tree.rows(frame.allocator());
    try std.testing.expectEqual(State.ready, ready[0].state);
    try std.testing.expectEqual(State.idle, ready[1].state);
    try std.testing.expectEqualStrings("نص.zig", tree.relativeFile(ready[2].id).?);
    tree.toggle(ready[1].id);
    tree.tick();
    const failed = try tree.rows(frame.allocator());
    try std.testing.expectEqual(State.failed, failed[1].state);
    try std.testing.expectEqualStrings("نص.zig", failed[2].name);
    try std.testing.expectEqual(@as(usize, 1), fake.closes);
}
