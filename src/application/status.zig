const std = @import("std");
const workspace = @import("workspace");

pub const Document = struct {
    line: usize,
    byte_column: usize,
    selected_bytes: usize,
    encoding: []const u8,
    endings: []const u8,
    dirty: bool,
    external: bool,
};

pub const Status = struct {
    session: *workspace.Session,
    subscription: ?workspace.lifecycle.Changes.Subscription = null,
    document: ?Document = null,

    pub fn watch(self: *Status) !void {
        self.deinit();
        self.subscription = try self.session.changes.subscribe(.{ .context = self, .call = changed, .destroy = detach });
        self.refresh();
    }

    pub fn deinit(self: *Status) void {
        if (self.subscription) |s| s.dispose();
    }

    fn detach(raw: *anyopaque, _: std.mem.Allocator) void {
        const self: *Status = @ptrCast(@alignCast(raw));
        self.subscription = null;
        self.document = null;
    }

    fn changed(raw: *anyopaque, event: workspace.lifecycle.Change) void {
        const self: *Status = @ptrCast(@alignCast(raw));
        switch (event) {
            .active => self.refresh(),
            .dirty => |change| if (change.document == self.session.active) self.refresh(),
            .selection => |change| if (change.document == self.session.active) self.refresh(),
            .external => |document| if (document == self.session.active) self.refresh(),
        }
    }

    fn refresh(self: *Status) void {
        self.document = null;
        const view = self.session.view(self.session.active orelse return) catch return;
        const pos = view.model.position(view.selection.active) catch return;
        const range = view.selection.range();
        const meta = view.model.metadata();
        self.document = .{
            .line = pos.line + 1,
            .byte_column = pos.column + 1,
            .selected_bytes = range.end - range.start,
            .encoding = if (meta.utf8_bom) "UTF-8 BOM" else "UTF-8",
            .endings = switch (meta.endings) {
                .none => "No line endings",
                .lf => "LF",
                .crlf => "CRLF",
                .cr => "CR",
                .mixed => "Mixed endings",
            },
            .dirty = view.dirty,
            .external = view.external_changed,
        };
    }
};

test "status consumes activation, Arabic selections, edits and closure events" {
    const a = std.testing.allocator;
    var session = workspace.Session.init(a);
    defer session.deinit();
    var root = try workspace.Resource.initCanonical(a, "/status");
    defer root.deinit();
    var path = try workspace.Resource.initCanonical(a, "/status/مثال.zig");
    defer path.deinit();
    try session.openWorkspace(root, null);
    var status: Status = .{ .session = &session };
    defer status.deinit();
    try status.watch();
    const id = try session.openDocument(path, "أ\r\n");
    try std.testing.expectEqualStrings("CRLF", status.document.?.endings);
    const version = (try session.view(id)).model.version;
    try session.select(id, .{ .version = version, .anchor = 2, .active = 0 });
    try std.testing.expectEqual(@as(usize, 2), status.document.?.selected_bytes);
    try session.edit(id, &.{.{ .start = 0, .end = 2, .inserted = "نَص" }});
    try std.testing.expect(status.document.?.dirty);
    _ = try session.undo(id);
    try std.testing.expect(!status.document.?.dirty);
    try session.edit(id, &.{.{ .start = 0, .end = 2, .inserted = "نَص" }});
    try session.externalChange(id);
    try std.testing.expect(status.document.?.external);
    try session.reload(id, "أ\r\n", .{ .inode = 1, .size = 4, .mtime = 0, .ctime = 0, .mode = 0 }, true);
    try std.testing.expect(!status.document.?.external);
    try session.closeWorkspace(.workspace_close, null);
    try std.testing.expect(status.document == null);
    try std.testing.expect(status.subscription == null);
}
