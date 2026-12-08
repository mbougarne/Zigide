//! Application-thread tree cache. One directory at a time, in bounded batches.
const std = @import("std");
const ports = @import("ports");

pub const Kind = @FieldType(ports.DirectoryEntry, "kind");
pub const State = enum { idle, loading, ready, failed, limited };
pub const Row = struct {
    id: usize,
    identity: usize,
    root: bool,
    depth: u8,
    name: []const u8,
    path: []const u8,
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
    revision: usize = 0,
    restore_expanded: std.StringHashMapUnmanaged(void) = .empty,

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
        self.restore_expanded = .empty;
        self.revision +%= 1;
        self.root = "";
        const root = path orelse return;
        const a = self.arena.allocator();
        const owned = try a.dupe(u8, root);
        try self.nodes.append(a, .{ .expanded = true, .state = .loading });
        self.root = owned;
    }

    /// Keep the expanded paths across a bounded rescan. Build the replacement
    /// first so allocation failure leaves the old tree and handles usable.
    pub fn refresh(self: *Explorer) !void {
        if (self.root.len == 0) return;
        var next = Explorer.init(self.arena.child_allocator, self.port);
        errdefer next.deinit();
        next.revision = self.revision;
        try next.reset(self.root);
        const allocator = next.arena.allocator();
        for (self.nodes.items[1..]) |node| {
            if (node.expanded) try next.restore_expanded.put(allocator, try allocator.dupe(u8, node.relative), {});
        }
        self.deinit();
        self.* = next;
    }

    pub fn loading(self: *Explorer) bool {
        return self.scan != null or self.nextFolder(0) != null;
    }

    fn localIndex(self: *Explorer, id: usize) ?usize {
        const index = std.math.sub(usize, id, self.revision *% max_nodes) catch return null;
        return if (index < self.nodes.items.len) index else null;
    }

    pub fn toggle(self: *Explorer, id: usize) void {
        const node = &self.nodes.items[self.localIndex(id) orelse return];
        if (node.kind != .folder) return;
        node.expanded = !node.expanded;
        if (node.expanded and (node.state == .idle or (node.state == .failed and node.children.items.len == 0))) node.state = .loading;
    }

    pub fn collapseFolders(self: *Explorer) void {
        if (self.nodes.items.len == 0) return;
        for (self.nodes.items[1..]) |*node| node.expanded = false;
        self.restore_expanded.clearRetainingCapacity();
    }

    pub fn relativeFile(self: *Explorer, id: usize) ?[]const u8 {
        const node = self.nodes.items[self.localIndex(id) orelse return null];
        return if (node.kind == .file) node.relative else null;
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
        // Workspace-relative paths always use "/"; std.fs.path.join would use "\" on Windows.
        const relative = if (node.relative.len == 0) try a.dupe(u8, entry.name) else try std.mem.join(a, "/", &.{ node.relative, entry.name });
        const name = if (std.unicode.utf8ValidateSlice(entry.name)) std.fs.path.basename(relative) else "(invalid UTF-8 name)";
        const depth = if (parent == 0) 0 else node.depth + 1;
        const kind: Kind = if (depth == max_depth or !std.unicode.utf8ValidateSlice(entry.name)) .blocked else entry.kind;
        const expanded = kind == .folder and self.restore_expanded.contains(relative);
        try self.nodes.ensureUnusedCapacity(a, 1);
        try self.nodes.items[parent].children.append(a, self.nodes.items.len);
        self.nodes.appendAssumeCapacity(.{ .name = name, .relative = relative, .kind = kind, .depth = depth, .expanded = expanded, .state = if (expanded) .loading else .idle });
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
            .id = (self.revision *% max_nodes) +% id,
            .identity = @truncate(std.hash.Wyhash.hash(0, node.relative)),
            .root = id == 0,
            .depth = node.depth,
            .name = node.name,
            .path = node.relative,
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

test "a rescan preserves expansion and widget identity while invalidating old file actions" {
    const Fake = struct {
        name: ?[]const u8 = "نص.zig",
        is_root: bool = true,
        read_once: bool = false,
        fn open(raw: *anyopaque, _: std.mem.Allocator, _: []const u8, path: []const u8) !ports.Directory {
            const self: *@This() = @ptrCast(@alignCast(raw));
            self.is_root = path.len == 0;
            self.read_once = false;
            return .{ .context = raw, .next = next, .close = close };
        }
        fn next(raw: *anyopaque) !?ports.DirectoryEntry {
            const self: *@This() = @ptrCast(@alignCast(raw));
            if (self.read_once) return null;
            self.read_once = true;
            if (self.is_root) return .{ .name = "src", .kind = .folder };
            const name = self.name orelse return null;
            return .{ .name = name, .kind = .file };
        }
        fn close(_: *anyopaque) void {}
        fn read(_: *anyopaque, _: std.mem.Allocator, _: []const u8, _: []const u8) !ports.FileData {
            return error.UnexpectedRead;
        }
    };
    var fake: Fake = .{};
    var tree = Explorer.init(std.testing.allocator, .{ .context = &fake, .open = Fake.open, .read = Fake.read });
    defer tree.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try tree.reset("/work");
    tree.tick();
    const root = try tree.rows(arena.allocator());
    tree.toggle(root[1].id);
    tree.tick();
    const before = try tree.rows(arena.allocator());
    const old_file = before[2].id;
    try std.testing.expectEqualStrings("src/نص.zig", tree.relativeFile(old_file).?);
    fake.name = "مرحبًا.zig";
    try tree.refresh();
    try std.testing.expect(tree.relativeFile(old_file) == null);
    tree.tick();
    tree.tick();
    const after = try tree.rows(arena.allocator());
    try std.testing.expect(after[1].expanded);
    try std.testing.expectEqual(root[1].identity, after[1].identity);
    try std.testing.expectEqualStrings("src/مرحبًا.zig", tree.relativeFile(after[2].id).?);
    fake.name = null;
    try tree.refresh();
    tree.tick();
    tree.tick();
    const deleted = try tree.rows(arena.allocator());
    try std.testing.expectEqual(@as(usize, 2), deleted.len);
    try std.testing.expect(deleted[1].expanded and deleted[1].empty);

    // Collapse during a refresh also clears expansion waiting to be restored.
    try tree.refresh();
    tree.collapseFolders();
    tree.tick();
    const collapsed = try tree.rows(arena.allocator());
    try std.testing.expect(collapsed[0].expanded);
    try std.testing.expect(!collapsed[1].expanded);
    try std.testing.expect(!tree.loading());
}
