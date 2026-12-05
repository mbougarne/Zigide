//! Editor transactions over the workspace's existing document and history.
const std = @import("std");
const workspace = @import("workspace");
const commands = @import("commands");
const foundation = @import("foundation");
const ports = @import("ports");
const Workspace = @import("workspace.zig").Workspace;

pub const max_insert = 1024 * 1024;
pub const max_mark = 4096;
pub const Action = enum {
    insert,
    newline,
    tab,
    backspace,
    delete,
    left,
    right,
    up,
    down,
    line_start,
    line_end,
    document_start,
    document_end,
    select_left,
    select_right,
    select_up,
    select_down,
    select_line_start,
    select_line_end,
    select_document_start,
    select_document_end,
    select_all,
    undo,
    redo,
    save,
    copy,
    cut,
    paste,

    pub fn id(comptime self: Action) []const u8 {
        return "zigide.editor." ++ @tagName(self);
    }

    fn title(self: Action) ?[]const u8 {
        return switch (self) {
            .save => "Save Document",
            .undo => "Undo",
            .redo => "Redo",
            .select_all => "Select All",
            .copy => "Copy Selection",
            .cut => "Cut Selection",
            .paste => "Paste Text",
            else => null,
        };
    }
};

pub const Mark = struct {
    doc: workspace.DocumentId,
    selection: workspace.Selection,
    text: []const u8,
};

pub const Editor = struct {
    allocator: std.mem.Allocator,
    workspace: *Workspace,
    registry: *commands.Registry,
    clipboard: ?ports.Clipboard = null,
    mark: ?Mark = null,
    ended: ?struct { doc: workspace.DocumentId, selection: workspace.Selection } = null,
    tab_size: usize = 4,
    insert_spaces: bool = true,
    registrations: std.EnumArray(Action, ?commands.Registration) = .initFill(null),
    cause: ?anyerror = null,

    pub fn register(self: *Editor) !void {
        errdefer self.dispose();
        inline for (std.enums.values(Action)) |action| {
            const Handler = struct {
                fn available(raw: *anyopaque) bool {
                    const editor: *Editor = @ptrCast(@alignCast(raw));
                    return editor.workspace.session.active != null;
                }

                fn run(raw: *anyopaque, args: commands.Arguments, _: foundation.cancellation.Token) !void {
                    const editor: *Editor = @ptrCast(@alignCast(raw));
                    editor.execute(action, args) catch |err| {
                        editor.cause = err;
                        return err;
                    };
                }
            };
            self.registrations.set(action, try self.registry.register(action.id(), .{
                .context = self,
                .title = action.title(),
                .enabled = Handler.available,
                .call = Handler.run,
                .argument_kind = if (action == .insert) .text else .none,
            }));
        }
    }

    pub fn dispose(self: *Editor) void {
        self.cancel();
        for (&self.registrations.values) |*slot| {
            if (slot.*) |entry| entry.dispose() catch unreachable;
            slot.* = null;
        }
    }

    pub fn dispatch(self: *Editor, action: Action, args: commands.Arguments) !void {
        self.cause = null;
        var scope: foundation.cancellation.Source = .{};
        const registration = self.registrations.get(action) orelse return error.UnknownCommand;
        registration.dispatch(args, scope.token()) catch |err| return self.cause orelse err;
    }

    /// Preedit belongs to the original document and selection. The platform can
    /// update, clear, or commit it without ever creating an intermediate edit.
    pub fn updateMark(self: *Editor, bytes: []const u8) !void {
        if (bytes.len == 0) {
            const mark = self.mark orelse return;
            self.cancel();
            self.ended = .{ .doc = mark.doc, .selection = mark.selection };
            return;
        }
        if (bytes.len > max_mark or !std.unicode.utf8ValidateSlice(bytes)) {
            self.cancel();
            return error.InvalidPreedit;
        }
        const view = try self.activeView();
        const captured = if (self.currentMark(view)) |mark| mark.selection else view.selection;
        const owned = try self.allocator.dupe(u8, bytes);
        self.cancel();
        self.mark = .{ .doc = view.id, .selection = captured, .text = owned };
    }

    pub fn cancel(self: *Editor) void {
        if (self.mark) |mark| self.allocator.free(mark.text);
        self.mark = null;
        self.ended = null;
    }

    /// Cocoa finishes a commit with adjacent clear and insert events. A
    /// standalone clear expires after this batch without changing the model.
    pub fn finishEventBatch(self: *Editor) void {
        self.ended = null;
    }

    pub fn currentMark(self: *const Editor, view: workspace.lifecycle.View) ?Mark {
        const mark = self.mark orelse return null;
        if (mark.doc != view.id or !mark.selection.eql(view.selection)) return null;
        return mark;
    }

    pub fn select(self: *Editor, doc: workspace.DocumentId, version: u64, anchor: usize, active: usize) !void {
        if (self.workspace.session.active != doc) return error.StaleSelection;
        self.cancel();
        try self.workspace.session.select(doc, .{ .version = version, .anchor = anchor, .active = active });
    }

    fn activeView(self: *const Editor) !workspace.lifecycle.View {
        const session = &self.workspace.session;
        return session.view(session.active orelse return error.DocumentClosed);
    }

    fn execute(self: *Editor, action: Action, args: commands.Arguments) !void {
        const view = try self.activeView();
        const selected = view.selection.range();
        if (action == .insert) {
            const had_mark = self.mark != null or self.ended != null;
            defer self.cancel();
            if (self.mark != null and self.currentMark(view) == null) return error.StaleComposition;
            if (self.ended) |ended| {
                if (ended.doc != view.id or !ended.selection.eql(view.selection)) return error.StaleComposition;
            }
            return self.replace(view, selected.start, selected.end, args.text, if (had_mark) .command else .typing, if (had_mark) "ime.commit" else "typing");
        }

        self.cancel();
        switch (action) {
            .insert => unreachable,
            .newline => {
                const ending = switch (view.model.metadata().endings) {
                    .crlf => "\r\n",
                    .cr => "\r",
                    else => "\n",
                };
                try self.replace(view, selected.start, selected.end, ending, .command, "newline");
            },
            .tab => {
                const position = try view.model.position(selected.start);
                const columns = self.tab_size - position.column % self.tab_size;
                const spaces = " " ** 16;
                try self.replace(view, selected.start, selected.end, if (self.insert_spaces) spaces[0..columns] else "\t", .command, "tab");
            },
            .backspace, .delete => {
                const left = selected.start == selected.end and action == .backspace;
                const right = selected.start == selected.end and action == .delete;
                const start = if (left) try step(view, selected.start, false) else selected.start;
                const end = if (right) try step(view, selected.end, true) else selected.end;
                try self.replace(view, start, end, "", if (action == .backspace) .backspace else .delete_forward, "delete");
            },
            .undo => _ = try self.workspace.session.undo(view.id),
            .redo => _ = try self.workspace.session.redo(view.id),
            .save => try self.workspace.saveFile(view.id, null),
            .copy, .cut => {
                if (selected.start == selected.end) return;
                if (selected.end - selected.start > max_insert) return error.EditorPayloadTooLarge;
                const clipboard = self.clipboard orelse return error.ClipboardUnavailable;
                const bytes = try self.allocator.alloc(u8, selected.end - selected.start);
                defer self.allocator.free(bytes);
                try view.model.read(selected, bytes);
                try clipboard.write(clipboard.context, bytes);
                if (action == .cut) try self.replace(view, selected.start, selected.end, "", .command, "cut");
            },
            .paste => {
                const clipboard = self.clipboard orelse return error.ClipboardUnavailable;
                const bytes = try clipboard.read(clipboard.context, self.allocator, max_insert);
                defer self.allocator.free(bytes);
                if (bytes.len == 0) return;
                try self.replace(view, selected.start, selected.end, bytes, .paste, "paste");
            },
            .select_all => try self.select(view.id, view.model.version, 0, view.model.len()),
            else => try self.move(view, action),
        }
    }

    fn replace(self: *Editor, view: workspace.lifecycle.View, start: usize, end: usize, bytes: []const u8, kind: @FieldType(@FieldType(workspace.EditTransaction, "command"), "kind"), id: []const u8) !void {
        if (bytes.len > max_insert) return error.EditorPayloadTooLarge;
        if (bytes.len == 0 and start == end) return;
        const caret = std.math.add(usize, start, bytes.len) catch return error.EditorPayloadTooLarge;
        try self.workspace.session.transaction(view.id, .{
            .version = view.model.version,
            .edits = &.{.{ .start = start, .end = end, .inserted = bytes }},
            .after = .{ .anchor = caret, .active = caret },
            .command = .{ .kind = kind, .id = id },
        });
    }

    fn move(self: *Editor, view: workspace.lifecycle.View, action: Action) !void {
        const cursor = view.selection.active;
        const current = try view.model.position(cursor);
        const selected = view.selection.range();
        const extending = switch (action) {
            .left, .right, .up, .down, .line_start, .line_end, .document_start, .document_end => false,
            else => true,
        };
        const next = switch (action) {
            .left, .select_left => if (!extending and selected.start != selected.end) selected.start else try step(view, cursor, false),
            .right, .select_right => if (!extending and selected.start != selected.end) selected.end else try step(view, cursor, true),
            .up, .select_up, .down, .select_down => blk: {
                const upwards = action == .up or action == .select_up;
                const row = if (upwards) current.line -| 1 else @min(view.model.lineCount() - 1, current.line + 1);
                const range = try view.model.lineRange(row);
                break :blk view.model.scalarBoundary(@min(range.end, range.start + current.column), false);
            },
            .line_start, .select_line_start => (try view.model.lineRange(current.line)).start,
            .line_end, .select_line_end => (try view.model.lineRange(current.line)).end,
            .document_start, .select_document_start => 0,
            .document_end, .select_document_end => view.model.len(),
            else => unreachable,
        };
        try self.select(view.id, view.model.version, if (extending) view.selection.anchor else next, next);
    }
};

fn step(view: workspace.lifecycle.View, byte: usize, forward: bool) !usize {
    const position = try view.model.position(byte);
    const range = try view.model.lineRange(position.line);
    if (forward and byte >= range.end and position.line + 1 < view.model.lineCount())
        return (try view.model.lineRange(position.line + 1)).start;
    if (!forward and byte == range.start and position.line != 0)
        return (try view.model.lineRange(position.line - 1)).end;
    if (!forward and byte > range.end) return range.end;
    return view.model.scalarBoundary(if (forward) byte +| 1 else byte -| 1, forward);
}

const Fixture = struct {
    registry: commands.Registry,
    ws: Workspace,
    editor: Editor,
    doc: workspace.DocumentId,

    fn init(self: *Fixture, initial: []const u8) !void {
        const a = std.testing.allocator;
        self.registry = commands.Registry.init(a);
        errdefer self.registry.deinit();
        self.ws = Workspace.init(a, .{ .context = self, .resolve = unused });
        errdefer self.ws.deinit();
        var root = try workspace.Resource.initCanonical(a, "/editor");
        defer root.deinit();
        try self.ws.session.openWorkspace(root, null);
        errdefer self.ws.session.closeWorkspace(.workspace_close, .{ .context = self, .decide = discard }) catch unreachable;
        var file = try workspace.Resource.initCanonical(a, "/editor/test.zig");
        defer file.deinit();
        self.doc = try self.ws.session.openDocument(file, initial);
        self.editor = .{ .allocator = a, .workspace = &self.ws, .registry = &self.registry };
        try self.editor.register();
    }

    fn deinit(self: *Fixture) void {
        self.editor.dispose();
        self.registry.deinit();
        self.ws.session.closeWorkspace(.workspace_close, .{ .context = self, .decide = discard }) catch unreachable;
        self.ws.deinit();
    }

    fn unused(_: *anyopaque, _: std.mem.Allocator, _: []const u8, _: []const u8, _: ports.ResourceKind) ports.ResourceError!ports.Resource {
        return error.Unavailable;
    }

    fn discard(_: *anyopaque, _: workspace.lifecycle.Prompt) !workspace.lifecycle.Decision {
        return .discard;
    }

    fn select(self: *Fixture, anchor: usize, active: usize) !void {
        const version = (try self.ws.session.view(self.doc)).model.version;
        try self.editor.select(self.doc, version, anchor, active);
    }

    fn text(self: *Fixture, expected: []const u8) !void {
        var copy = try self.ws.session.snapshot(self.doc, std.testing.allocator);
        defer copy.deinit();
        try std.testing.expectEqualStrings(expected, copy.bytes);
    }
};

test "Kana preedit updates and clear leave the original selection, version and history intact" {
    var fixture: Fixture = undefined;
    try fixture.init("left right");
    defer fixture.deinit();
    try fixture.select(10, 5);
    const before = try fixture.ws.session.view(fixture.doc);
    try fixture.editor.updateMark("か");
    try fixture.editor.updateMark("かち");
    try fixture.text("left right");
    try fixture.editor.updateMark("");
    fixture.editor.finishEventBatch();
    const after = try fixture.ws.session.view(fixture.doc);
    try std.testing.expect(before.selection.eql(after.selection));
    try std.testing.expect(!after.dirty and !after.can_undo);
    try std.testing.expect(fixture.editor.currentMark(after) == null);
    try fixture.text("left right");
}

test "Cocoa clear followed by commit replaces the selection in one undo group" {
    var fixture: Fixture = undefined;
    try fixture.init("left right");
    defer fixture.deinit();
    try fixture.select(10, 5);
    try fixture.editor.updateMark("かち");
    try fixture.editor.updateMark("");
    try fixture.editor.dispatch(.insert, .{ .text = "価値" });
    try fixture.text("left 価値");
    try fixture.editor.dispatch(.undo, .none);
    try fixture.text("left right");
    try std.testing.expectEqual(@as(usize, 10), (try fixture.ws.session.view(fixture.doc)).selection.anchor);
    try fixture.editor.dispatch(.redo, .none);
    try fixture.text("left 価値");
}

test "late marked text cannot mutate another document version" {
    var fixture: Fixture = undefined;
    try fixture.init("x");
    defer fixture.deinit();
    try fixture.editor.updateMark("か");
    try fixture.ws.session.edit(fixture.doc, &.{.{ .start = 0, .end = 0, .inserted = "new " }});
    try std.testing.expectError(error.StaleComposition, fixture.editor.dispatch(.insert, .{ .text = "か" }));
    try fixture.text("new x");
}

test "keyboard movement and deletion keep Unicode boundaries and whole CRLF endings" {
    var fixture: Fixture = undefined;
    try fixture.init("😀\r\n右");
    defer fixture.deinit();
    try fixture.editor.dispatch(.right, .none);
    try std.testing.expectEqual(@as(usize, 4), (try fixture.ws.session.view(fixture.doc)).selection.active);
    try fixture.editor.dispatch(.right, .none);
    try std.testing.expectEqual(@as(usize, 6), (try fixture.ws.session.view(fixture.doc)).selection.active);
    try fixture.editor.dispatch(.backspace, .none);
    try fixture.text("😀右");
    try fixture.editor.dispatch(.undo, .none);
    try fixture.text("😀\r\n右");
}

test "copy cut and paste are bounded transactions and a failed cut leaves content intact" {
    const Clip = struct {
        bytes: std.ArrayList(u8) = .empty,
        fail: bool = false,

        fn read(raw: *anyopaque, a: std.mem.Allocator, limit: usize) ![]u8 {
            const self: *@This() = @ptrCast(@alignCast(raw));
            if (self.bytes.items.len > limit) return error.EditorPayloadTooLarge;
            return a.dupe(u8, self.bytes.items);
        }

        fn write(raw: *anyopaque, bytes: []const u8) !void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            if (self.fail) return error.ClipboardUnavailable;
            try self.bytes.resize(std.testing.allocator, bytes.len);
            @memcpy(self.bytes.items, bytes);
        }
    };
    const sample = "café\n日本語 😀\n";
    var fixture: Fixture = undefined;
    try fixture.init(sample);
    defer fixture.deinit();
    var clip: Clip = .{};
    defer clip.bytes.deinit(std.testing.allocator);
    fixture.editor.clipboard = .{ .context = &clip, .read = Clip.read, .write = Clip.write };
    try fixture.editor.dispatch(.select_all, .none);
    try fixture.editor.dispatch(.copy, .none);
    try std.testing.expectEqualStrings(sample, clip.bytes.items);
    clip.fail = true;
    try std.testing.expectError(error.ClipboardUnavailable, fixture.editor.dispatch(.cut, .none));
    try fixture.text(sample);
    clip.fail = false;
    try fixture.editor.dispatch(.cut, .none);
    try fixture.text("");
    try fixture.editor.dispatch(.paste, .none);
    try fixture.text(sample);
    try fixture.editor.dispatch(.undo, .none);
    try fixture.text("");
    try fixture.editor.dispatch(.undo, .none);
    try fixture.text(sample);
}
