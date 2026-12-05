const std = @import("std");
const application = @import("application");
const foundation = @import("foundation");
const adapters = @import("adapters");
const shell = @import("native_shell");
const ui = @import("ui").shell;
const Workbench = @import("workbench.zig").Workbench;

pub const dvui_app = shell.App(Host).definition;
pub const panic = shell.panic;
pub const std_options: std.Options = .{ .logFn = shell.logFn };

const Configuration = application.configuration;
const Recovery = application.recovery;
const Editor = application.editor;
const Failure = enum {
    configuration,
    resources,
    recovery,
    save,
    lifecycle,
    dialog,
    edit,
    explorer,
    stale_location,
    build_save,
    watch,
    watch_root,
    reload,
    fn message(self: Failure) []const u8 {
        return switch (self) {
            .configuration => "Check the Zigide settings files in Application Support.",
            .resources => "Choose a readable local folder or UTF-8 file.",
            .recovery => "Check permissions on Zigide’s Recovery folder.",
            .save => "The document could not be saved. Review file conflicts or permissions.",
            .lifecycle => "Zigide could not complete the shutdown.",
            .dialog => "The file picker could not open. Close it and try again.",
            .edit => "The edit could not be applied. Check the document or clipboard size.",
            .explorer => "The path could not be opened inside this workspace. Check permissions and symbolic links.",
            .stale_location => "This location changed. Run the search or build again.",
            .build_save => "Build stopped before launch. Resolve the file save error and try again.",
            .watch => "File watching is unavailable. Reopen the workspace to retry.",
            .watch_root => "The workspace folder moved or was removed. Open its new location.",
            .reload => "The disk file could not be reloaded. The editor still has its contents.",
        };
    }
};

const State = struct {
    allocator: std.mem.Allocator,
    clock: adapters.SystemClock,
    queue: ui.Queue,
    resources: adapters.LocalResources,
    tree_files: adapters.LocalTree = undefined,
    explorer: application.explorer.Explorer = undefined,
    status: application.status.Status = undefined,
    files: adapters.LocalFiles,
    config_files: adapters.LocalFiles,
    logs: adapters.DiscardLog = .{},
    context: application.Context = undefined,
    workspace: application.Workspace = undefined,
    configuration: Configuration.Configuration = undefined,
    editor: Editor.Editor = undefined,
    workspace_settings: ?[]const u8 = null,
    recovery_store: ?adapters.LocalRecovery = null,
    recovery: ?Recovery.Recovery = null,
    catalogue: ?Recovery.Catalogue = null,
    recovered: std.StaticBitSet(256) = .initEmpty(),
    inspection: ?Recovery.Inspection = null,
    inspection_index: usize = 0,
    pending: ?shell.Intent = null,
    just_closed: bool = false,
    smoke: bool = false,
    message: ?Failure = null,
    pending_picker: ?shell.Pick = null,
    pending_workbench: ?shell.WorkAction = null,
    workbench: Workbench,
    lsp: adapters.LspClient,
    selected_zls: ?[]u8 = null,
    watch: adapters.macos_watch.Watch,
    rescan_at: ?i96 = null,
    observe_documents: ?usize = null,

    fn init(self: *State, init_data: std.process.Init, test_mode: bool) !void {
        self.* = .{
            .allocator = init_data.gpa,
            .clock = .{ .io = init_data.io },
            .queue = .{ .io = init_data.io },
            .resources = .{ .io = init_data.io },
            .files = .{ .io = init_data.io },
            .config_files = .{ .io = init_data.io, .max_bytes = Configuration.json.max_bytes },
            .smoke = test_mode,
            .workbench = Workbench.init(init_data.gpa, init_data.io, init_data.environ_map),
            .lsp = adapters.LspClient.init(init_data.gpa, init_data.io),
            .watch = .{ .allocator = init_data.gpa },
        };
        errdefer self.workbench.deinit();
        errdefer self.lsp.deinit();
        self.context = application.Context.init(self.allocator, .{ .clock = self.clock.clock(), .log_sink = self.logs.sink(), .ui = self.queue.port() });
        errdefer self.context.deinit();
        self.workspace = application.Workspace.init(self.allocator, self.resources.port());
        errdefer self.workspace.deinit();
        self.workspace.files = self.files.port();
        self.tree_files = .{ .io = init_data.io, .files = &self.files };
        self.explorer = application.explorer.Explorer.init(self.allocator, self.tree_files.port());
        errdefer self.explorer.deinit();
        self.status = .{ .session = &self.workspace.session };
        var paths: Configuration.Paths = .initFill(null);
        if (!test_mode) {
            if (init_data.environ_map.get("HOME")) |home| {
                if (std.fs.path.isAbsolute(home)) {
                    const arena = init_data.arena.allocator();
                    const base = try std.fs.path.join(arena, &.{ home, "Library", "Application Support", "Zigide" });
                    paths.set(.user_settings, try std.fs.path.join(arena, &.{ base, "settings.json" }));
                    paths.set(.user_keybindings, try std.fs.path.join(arena, &.{ base, "keybindings.json" }));
                    self.openRecovery(init_data.io, arena, base) catch self.setFailure(.recovery);
                } else self.setFailure(.configuration);
            } else self.setFailure(.configuration);
        }
        self.configuration = Configuration.Configuration.init(self.allocator, paths, self.config_files.port());
        errdefer self.configuration.deinit();
        self.editor = .{ .allocator = self.allocator, .workspace = &self.workspace, .registry = &self.context.commands };
        try self.editor.register();
        errdefer self.editor.dispose();
        try self.registerNavigation();
        try self.context.start(&.{});
    }

    fn registerNavigation(self: *State) !void {
        const Nav = struct {
            fn openFile(raw: *anyopaque, _: application.CommandArguments, _: foundation.cancellation.Token) !void {
                const state_ptr: *State = @ptrCast(@alignCast(raw));
                state_ptr.pending_picker = .file;
            }
            fn openFolder(raw: *anyopaque, _: application.CommandArguments, _: foundation.cancellation.Token) !void {
                const state_ptr: *State = @ptrCast(@alignCast(raw));
                state_ptr.pending_picker = .folder;
            }
            fn closeDocument(_: *anyopaque, _: application.CommandArguments, _: foundation.cancellation.Token) !void {
                const active = state.workspace.session.active orelse return error.DocumentClosed;
                Host.request(.{ .document = @intFromEnum(active) });
            }
            fn canClose(_: *anyopaque) bool {
                return state.workspace.session.active != null and state.pending == null;
            }
            fn reload(raw: *anyopaque, _: application.CommandArguments, _: foundation.cancellation.Token) !void {
                const self_ptr: *State = @ptrCast(@alignCast(raw));
                const id = self_ptr.workspace.session.active orelse return error.DocumentClosed;
                Host.request(.{ .reload = @intFromEnum(id) });
            }
            fn canReload(raw: *anyopaque) bool {
                const self_ptr: *State = @ptrCast(@alignCast(raw));
                if (self_ptr.pending != null) return false;
                const session = &self_ptr.workspace.session;
                const view = session.view(session.active orelse return false) catch return false;
                return view.external_changed;
            }
            fn find(raw: *anyopaque, _: application.CommandArguments, _: foundation.cancellation.Token) !void {
                const self_ptr: *State = @ptrCast(@alignCast(raw));
                self_ptr.pending_workbench = .find;
            }
            fn build(raw: *anyopaque, _: application.CommandArguments, _: foundation.cancellation.Token) !void {
                const self_ptr: *State = @ptrCast(@alignCast(raw));
                self_ptr.pending_workbench = .build;
            }
            fn language(raw: *anyopaque, _: application.CommandArguments, _: foundation.cancellation.Token) !void {
                const self_ptr: *State = @ptrCast(@alignCast(raw));
                self_ptr.pending_workbench = .language;
            }
            fn hasWorkspace(raw: *anyopaque) bool {
                const self_ptr: *State = @ptrCast(@alignCast(raw));
                return self_ptr.workspace.session.root != null and self_ptr.pending == null and !self_ptr.workbench.approval;
            }
        };
        _ = try self.context.commands.register("zigide.file.open", .{ .context = self, .title = "Open File…", .call = Nav.openFile });
        _ = try self.context.commands.register("zigide.folder.open", .{ .context = self, .title = "Open Folder…", .call = Nav.openFolder });
        _ = try self.context.commands.register("zigide.file.close", .{ .context = self, .title = "Close Active Document", .call = Nav.closeDocument, .enabled = Nav.canClose });
        _ = try self.context.commands.register("zigide.file.reload", .{ .context = self, .title = "Reload From Disk…", .call = Nav.reload, .enabled = Nav.canReload });
        _ = try self.context.commands.register("zigide.workspace.find", .{ .context = self, .title = "Find in Workspace", .call = Nav.find, .enabled = Nav.hasWorkspace });
        _ = try self.context.commands.register("zigide.workspace.build", .{ .context = self, .title = "Run Zig Build", .call = Nav.build, .enabled = Nav.hasWorkspace });
        _ = try self.context.commands.register("zigide.language.show", .{ .context = self, .title = "Show Language Server", .call = Nav.language, .enabled = Nav.hasWorkspace });
    }

    fn openRecovery(self: *State, io: std.Io, arena: std.mem.Allocator, base: []const u8) !void {
        std.Io.Dir.createDirAbsolute(io, base, .fromMode(0o700)) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
        const path = try std.fs.path.join(arena, &.{ base, "Recovery" });
        self.recovery_store = try adapters.LocalRecovery.open(io, path, Recovery.format.max_record, true);
        const store = self.recovery_store.?.port();
        var identity: [16]u8 = undefined;
        io.random(&identity);
        self.recovery = Recovery.Recovery.init(self.allocator, &self.workspace.session, store, identity);
        self.recovery.?.logger = self.context.logger;
        self.workspace.recovery = &self.recovery.?;
        self.catalogue = try Recovery.discover(store, self.allocator);
        if (self.catalogue.?.truncated) self.setFailure(.recovery);
        for (self.catalogue.?.entries) |entry| {
            if (entry == .corrupt) {
                self.setFailure(.recovery);
                break;
            }
        }
    }

    fn deinit(self: *State) void {
        self.watch.stop();
        self.workbench.deinit();
        self.lsp.deinit();
        if (self.selected_zls) |path| self.allocator.free(path);
        self.editor.dispose();
        self.explorer.deinit();
        self.status.deinit();
        // If the window adapter failed, keep published recovery files while
        // unwinding the process and releasing the in-memory workspace.
        self.workspace.recovery = null;
        if (self.recovery) |*recover| recover.deinit();
        if (self.recovery_store) |*store| store.close();
        if (self.inspection) |*inspection| inspection.deinit();
        if (self.catalogue) |*catalogue| catalogue.deinit();
        self.workspace.close(.{ .context = self, .decide = discard }) catch unreachable;
        self.workspace.deinit();
        self.configuration.deinit();
        if (self.workspace_settings) |path| self.allocator.free(path);
        if (self.context.state != .stopped) {
            self.context.shutdown(self.deadline()) catch self.setFailure(.lifecycle);
        }
        self.context.deinit();
        self.queue.close();
    }

    fn discard(_: *anyopaque, _: application.WorkspacePrompt) !application.WorkspaceDecision {
        return .discard;
    }

    fn setFailure(self: *State, failure: Failure) void {
        self.message = failure;
    }

    fn deadline(self: *State) foundation.clock.MonotonicTime {
        return .{ .ns = self.clock.clock().monotonic().ns +| std.time.ns_per_s };
    }

    fn apply(self: *State, choice: shell.Choice) void {
        const pending = self.pending orelse return;
        if (choice == .cancel) {
            self.pending = null;
            return;
        }
        if (pending == .reload) {
            self.pending = null;
            self.workspace.reloadTreeFile(self.tree_files.port(), @enumFromInt(pending.reload), true) catch return self.setFailure(.reload);
            self.message = null;
            return;
        }
        if (pending == .document) {
            const id: application.DocumentId = @enumFromInt(pending.document);
            if (choice == .save) self.workspace.saveFile(id, null) catch return self.setFailure(.save);
            self.workspace.closeDocument(id, .{ .context = self, .decide = discard }) catch return self.setFailure(.lifecycle);
            self.pending = null;
            return;
        }
        if (choice == .save) {
            var i: usize = 0;
            while (self.workspace.session.documentIdAt(i)) |id| : (i += 1) {
                const view = self.workspace.session.view(id) catch continue;
                if (!view.dirty) continue;
                self.workspace.saveFile(id, null) catch {
                    self.setFailure(.save);
                    return;
                };
            }
        }
        self.workspace.prepareShutdown(.{ .context = self, .decide = discard }) catch {
            self.setFailure(.lifecycle);
            return;
        };
        self.pending = null;
        self.queue.invalidate();
        self.watch.stop();
        self.rescan_at = null;
        self.observe_documents = null;
        self.workbench.reset(self.workspace.session.generation);
        self.lsp.stop();
        self.explorer.reset(null) catch unreachable;
        self.clearWorkspaceSettings();
        switch (pending) {
            .close => self.just_closed = true,
            .quit => self.context.shutdown(self.deadline()) catch self.setFailure(.lifecycle),
            .document => unreachable,
            .reload => unreachable,
        }
    }

    fn openFolder(self: *State, path: []const u8) !void {
        const cwd = try std.process.currentPathAlloc(self.clock.io, self.allocator);
        defer self.allocator.free(cwd);
        try self.workspace.open(cwd, path, null);
        if (self.workbench.generation != self.workspace.session.generation) {
            self.workbench.reset(self.workspace.session.generation);
            self.lsp.stop();
        }
        self.editor.cancel();
        self.queue.invalidate();
        self.clearWorkspaceSettings();
        const root = self.workspace.session.root.?.path;
        try self.status.watch();
        try self.explorer.reset(root);
        const new_settings = try std.fs.path.join(self.allocator, &.{ root, ".zigide-settings.json" });
        errdefer self.allocator.free(new_settings);
        try self.configuration.setWorkspacePath(new_settings);
        self.workspace_settings = new_settings;
        self.rescan_at = null;
        self.observe_documents = null;
        if (!self.smoke) self.watch.start(root) catch self.setFailure(.watch);
    }

    fn reconcile(self: *State, now: i96) void {
        const session = &self.workspace.session;
        const root = session.root orelse return;
        const changes = self.watch.take();
        if (changes.root_changed) {
            self.watch.stop();
            self.setFailure(.watch_root);
        }
        if (changes.tree or changes.rescan) {
            if (self.rescan_at == null) self.rescan_at = now + 120 * std.time.ns_per_ms;
        }
        if (changes.contents or changes.rescan) self.observe_documents = 0;
        if (!changes.empty()) self.workbench.invalidateSearch();
        if (self.rescan_at) |at| {
            if (now >= at and !self.explorer.loading()) {
                self.rescan_at = null;
                self.explorer.refresh() catch self.setFailure(.watch);
            }
        }
        var index = self.observe_documents orelse return;
        for (0..16) |_| {
            const id = session.documentIdAt(index) orelse {
                self.observe_documents = null;
                return;
            };
            index += 1;
            const view = session.view(id) catch continue;
            const relative = application.work_loop.relativePath(root.path, view.resource) orelse continue;
            const stamp = self.tree_files.stamp(root.path, relative) catch null;
            self.workspace.observeExternal(id, stamp) catch self.setFailure(.watch);
        }
        self.observe_documents = index;
    }

    fn clearWorkspaceSettings(self: *State) void {
        self.configuration.setWorkspacePath(null) catch return;
        if (self.workspace_settings) |path| self.allocator.free(path);
        self.workspace_settings = null;
    }

    fn syncLanguage(self: *State) !void {
        if (self.lsp.phase != .ready) return;
        const session = &self.workspace.session;
        const root = session.root orelse return;
        var present: [adapters.LspClient.max_documents]u64 = undefined;
        var length: usize = 0;
        var index: usize = 0;
        while (length < present.len) : (index += 1) {
            const id = session.documentIdAt(index) orelse break;
            const view = session.view(id) catch continue;
            if (application.work_loop.relativePath(root.path, view.resource) == null) continue;
            if (!std.mem.endsWith(u8, view.resource, ".zig") and !std.mem.endsWith(u8, view.resource, ".zon")) continue;
            if (view.model.len() > adapters.LspClient.max_document_bytes) continue;
            self.lsp.observeDocument(@intFromEnum(id), view.resource, view.model.version);
            present[length] = @intFromEnum(id);
            length += 1;
        }
        try self.lsp.endSync(present[0..length]);
        var synced: usize = 0;
        for (present[0..length]) |id| {
            const view = session.view(@enumFromInt(id)) catch continue;
            if (!self.lsp.wantsDocument(id, view.resource, view.model.version, view.saved_version)) continue;
            var snapshot = try view.model.snapshot(self.allocator);
            defer snapshot.deinit();
            const saved = if (self.lsp.wantsSavedText(id, view.saved_version)) try session.savedText(@enumFromInt(id)) else "";
            try self.lsp.sync(.{ .id = id, .path = view.resource, .version = snapshot.version, .saved = view.saved_version, .bytes = snapshot.bytes, .saved_bytes = saved });
            synced += 1;
            if (synced == 2) break;
        }
    }
};

var state: State = undefined;

pub fn main(init: std.process.Init) !u8 {
    const args = init.minimal.args.toSlice(init.arena.allocator()) catch return shell.launchError("Close other apps to free memory, then open Zigide again.");
    const smoke_mode = args.len == 2 and std.mem.eql(u8, args[1], "--smoke");
    if (args.len > 2) return shell.launchError("Open Zigide with at most one workspace file.");
    state.init(init, smoke_mode) catch |err| {
        if (smoke_mode) return err;
        return shell.launchError("Zigide could not initialize its application services. Open Zigide again or check the app installation.");
    };
    defer state.deinit();
    if (smoke_mode) return runSmoke(init);
    if (args.len == 2) Host.open(.file, args[1]);
    return shell.run(init, smoke_mode);
}

fn runSmoke(init: std.process.Init) !u8 {
    const temporary = init.environ_map.get("TMPDIR") orelse "/tmp";
    if (!std.fs.path.isAbsolute(temporary)) return error.InvalidTemporaryDirectory;
    var nonce: [16]u8 = undefined;
    init.io.random(&nonce);
    const name = "zigide-shell-smoke-" ++ std.fmt.bytesToHex(nonce, .lower);
    const path = try std.fs.path.join(init.gpa, &.{ temporary, name });
    defer init.gpa.free(path);
    try std.Io.Dir.createDirAbsolute(init.io, path, .fromMode(0o700));
    defer std.Io.Dir.cwd().deleteTree(init.io, path) catch {};
    const dir = try std.Io.Dir.openDirAbsolute(init.io, path, .{});
    defer dir.close(init.io);
    try dir.writeFile(init.io, .{ .sub_path = "fixture.zig", .data = "before\n" });
    try dir.createDir(init.io, "examples", .default_dir);
    try dir.writeFile(init.io, .{ .sub_path = "examples/نص.zig", .data = "// السَّلَام ١٢٣\n" });
    try state.openFolder(path);
    const id = try state.workspace.openFile("fixture.zig");
    try state.workspace.session.edit(id, &.{.{ .start = 0, .end = 6, .inserted = "after" }});
    const status = try shell.run(init, true);
    if (status != 0) return status;
    const bytes = try dir.readFileAlloc(init.io, "fixture.zig", init.gpa, .limited(128));
    defer init.gpa.free(bytes);
    if (!std.mem.eql(u8, bytes, "after\n")) return error.SmokeDirtySaveDidNotPersist;
    return 0;
}

const Host = struct {
    pub fn smoke() bool {
        return state.smoke;
    }

    pub fn tick(focus_lost: bool) void {
        state.queue.drain();
        state.explorer.tick();
        state.workbench.tick(&state.tree_files, if (state.workspace.session.root) |root| root.path else null);
        const now = state.clock.clock().monotonic();
        state.reconcile(now.ns);
        state.syncLanguage() catch |err| state.lsp.reportSyncFailure(err);
        state.lsp.tick();
        state.configuration.poll(now) catch state.setFailure(.configuration);
        state.editor.tab_size = @intCast(state.configuration.settings.get(.tab_size).value.integer);
        state.editor.insert_spaces = state.configuration.settings.get(.insert_spaces).value.boolean;
        for (std.enums.values(Configuration.Resource)) |resource| {
            const view = state.configuration.file(resource);
            if (view.read_error != null or view.diagnostics.len != 0) {
                if (state.message == null) state.setFailure(.configuration);
                break;
            }
        }
        if (state.recovery) |*recover| {
            if (focus_lost) {
                recover.focusLost(now) catch state.setFailure(.recovery);
            } else recover.tick(now) catch state.setFailure(.recovery);
        }
    }

    pub fn request(intent: shell.Intent) void {
        if (state.pending != null) return;
        state.editor.cancel();
        closeInspection();
        state.pending = intent;
        if (intent == .reload) return;
        if (intent == .document) {
            const view = state.workspace.session.view(@enumFromInt(intent.document)) catch {
                state.pending = null;
                return;
            };
            if (!view.dirty) state.apply(.discard);
            return;
        }
        var index: usize = 0;
        while (state.workspace.session.documentIdAt(index)) |id| : (index += 1) {
            if ((state.workspace.session.view(id) catch continue).dirty) return;
        }
        state.apply(.discard);
    }

    pub fn confirm(choice: shell.Choice) void {
        state.apply(choice);
    }

    pub fn stopped() bool {
        return state.context.state == .stopped and !state.lsp.busy();
    }

    pub fn hasPrompt() bool {
        return state.pending != null;
    }

    pub fn takeClosed() bool {
        const closed = state.just_closed;
        state.just_closed = false;
        return closed;
    }

    pub fn open(kind: shell.Pick, path: []const u8) void {
        switch (kind) {
            .folder => state.openFolder(path) catch state.setFailure(.resources),
            .zls => {
                if (state.lsp.busy()) return;
                const selected = state.allocator.dupe(u8, path) catch return state.setFailure(.resources);
                if (state.selected_zls) |previous| state.allocator.free(previous);
                state.selected_zls = selected;
            },
            .file => {
                var path_data: ?[]u8 = null;
                defer if (path_data) |bytes| state.allocator.free(bytes);
                const absolute = if (std.fs.path.isAbsolute(path)) path else blk: {
                    const cwd = std.process.currentPathAlloc(state.clock.io, state.allocator) catch return state.setFailure(.resources);
                    defer state.allocator.free(cwd);
                    path_data = std.fs.path.join(state.allocator, &.{ cwd, path }) catch return state.setFailure(.resources);
                    break :blk path_data.?;
                };
                if (state.workspace.session.root == null) state.openFolder(std.fs.path.dirname(absolute) orelse "/") catch return state.setFailure(.resources);
                _ = state.workspace.openFile(absolute) catch return state.setFailure(.resources);
            },
        }
    }

    pub fn dialogFailed() void {
        state.setFailure(.dialog);
    }

    pub fn clearMessage() void {
        state.message = null;
    }

    pub fn inspectRecovery(index: usize) void {
        if (state.pending != null or state.inspection != null) return;
        const catalogue = state.catalogue orelse return;
        const local = if (state.recovery_store) |*store| store.port() else return;
        const entry = catalogue.entries[index];
        if (entry != .available) return;
        state.inspection = Recovery.inspect(local, state.files.port(), state.allocator, entry.available.key, entry.available.stamp) catch return state.setFailure(.recovery);
        state.inspection_index = index;
    }

    pub fn resolveRecovery(choice: shell.Choice) void {
        const inspection = if (state.inspection) |*value| value else return;
        const local = if (state.recovery_store) |*store| store.port() else return;
        switch (choice) {
            .cancel => return closeInspection(),
            .discard => Recovery.discard(local, inspection.key, inspection.file.stamp) catch return state.setFailure(.recovery),
            .save => {
                const recover = if (state.recovery) |*r| r else return;
                const root = inspection.record.manifest.value.workspace;
                state.openFolder(root) catch return state.setFailure(.resources);
                _ = recover.restore(inspection, state.files.port(), true) catch return state.setFailure(.recovery);
            },
        }
        state.recovered.set(state.inspection_index);
        closeInspection();
    }

    fn closeInspection() void {
        if (state.inspection) |*inspection| inspection.deinit();
        state.inspection = null;
    }

    pub fn activate(id: u64) void {
        state.editor.cancel();
        state.workspace.session.activate(@enumFromInt(id)) catch state.setFailure(.resources);
    }

    pub fn treeToggle(id: usize) void {
        state.explorer.toggle(id);
    }

    pub fn treeOpen(id: usize) void {
        const relative = state.explorer.relativeFile(id) orelse return;
        _ = state.workspace.openTreeFile(state.tree_files.port(), relative) catch return state.setFailure(.explorer);
        state.editor.cancel();
    }

    pub fn paletteEntries(arena: std.mem.Allocator, query: []const u8) []const application.palette.Entry {
        return application.palette.filter(arena, &state.context.commands, query) catch &.{};
    }

    pub fn paletteRun(command_id: application.palette.Command) ?[]const u8 {
        var cancellation: foundation.cancellation.Source = .{};
        command_id.dispatch(.none, cancellation.token()) catch |err| return switch (err) {
            error.Cancelled => "Command cancelled",
            error.UnknownCommand => "Command was removed",
            error.DisabledCommand => "Command is unavailable in the current context",
            else => "Command could not complete. Check the workspace and try again.",
        };
        return null;
    }

    pub fn takePicker() ?shell.Pick {
        const result = state.pending_picker;
        state.pending_picker = null;
        return result;
    }

    pub fn workAction(action: shell.WorkAction) void {
        var cancellation: foundation.cancellation.Source = .{};
        const id = switch (action) {
            .find => "zigide.workspace.find",
            .build => "zigide.workspace.build",
            .language => "zigide.language.show",
        };
        state.context.commands.dispatch(id, .none, cancellation.token()) catch {};
    }

    pub fn takeWorkAction() ?shell.WorkAction {
        const result = state.pending_workbench;
        state.pending_workbench = null;
        return result;
    }

    pub fn find(query: []const u8, mode: application.work_loop.SearchMode) void {
        const root = state.workspace.session.root orelse return;
        state.message = null;
        state.workbench.search(root.path, query, mode);
    }

    pub fn cancelSearch() void {
        state.workbench.cancelSearch();
    }

    pub fn beginBuild() void {
        const root = state.workspace.session.root orelse return;
        state.message = null;
        const dirty = workspaceEdits(root.path, false) catch unreachable;
        const timeout = state.configuration.settings.get(.build_timeout_seconds).value.integer;
        state.workbench.beginBuild(root.path, dirty != 0, @intCast(timeout));
    }

    pub fn confirmBuild(choice: shell.BuildChoice) void {
        const root = state.workspace.session.root orelse return;
        if (!state.workbench.approval) return;
        if (choice == .save) _ = workspaceEdits(root.path, true) catch {
            state.workbench.confirmBuild(root.path, false);
            return state.setFailure(.build_save);
        };
        state.workbench.confirmBuild(root.path, choice != .cancel);
    }

    fn workspaceEdits(root: []const u8, save: bool) !usize {
        const session = &state.workspace.session;
        var dirty: usize = 0;
        var index: usize = 0;
        while (session.documentIdAt(index)) |id| : (index += 1) {
            const view = session.view(id) catch continue;
            if (!view.dirty or application.work_loop.relativePath(root, view.resource) == null) continue;
            dirty += 1;
            if (save) try state.workspace.saveFile(id, null);
        }
        return dirty;
    }

    pub fn cancelBuild() void {
        state.workbench.build.cancel();
    }

    pub fn startLanguage() void {
        const root = state.workspace.session.root orelse return;
        if (state.lsp.busy()) return;
        const env = state.workbench.environment;
        const path = std.fmt.allocPrint(state.allocator, "{s}:/opt/homebrew/bin:/usr/local/bin", .{env.get("PATH") orelse ""}) catch return state.setFailure(.resources);
        defer state.allocator.free(path);
        const found = adapters.LocalBuild.findZig(state.allocator, state.clock.io, env) catch null;
        defer if (found) |zig| state.allocator.free(zig);
        const zig = if (found) |executable| if (application.work_loop.relativePath(root.path, executable) == null) executable else null else null;
        state.lsp.start(.{
            .root = root.path,
            .configured = state.selected_zls orelse env.get("ZIGIDE_ZLS"),
            .path = path,
            .zig = zig,
            .home = env.get("HOME"),
            .temporary = env.get("TMPDIR"),
        }) catch |err| state.lsp.reportSyncFailure(err);
    }

    pub fn stopLanguage() void {
        state.lsp.stop();
    }

    pub fn checkSymbols() void {
        const id = state.workspace.session.active orelse return;
        const view = state.workspace.session.view(id) catch return;
        if (!state.lsp.hasCurrentDocument(@intFromEnum(id), view.resource, view.model.version)) return;
        state.lsp.checkSymbols(@intFromEnum(id)) catch |err| switch (err) {
            error.SymbolsUnavailable, error.ServerBackpressure => {},
            else => state.lsp.reportSyncFailure(err),
        };
    }

    pub fn cancelSymbols() void {
        state.lsp.cancelProbe();
    }

    pub fn goTo(location: application.work_loop.Location) bool {
        const root = state.workspace.session.root orelse return false;
        if (location.severity != null or location.stamp != null) {
            const stamp = state.tree_files.stamp(root.path, location.path) catch return navigationFailed();
            if (!stamp.eql(location.stamp orelse return navigationFailed())) return navigationFailed();
        }
        const id = state.workspace.openTreeFile(state.tree_files.port(), location.path) catch return navigationFailed();
        if (!location.filename) application.work_loop.navigate(&state.workspace.session, id, location) catch return navigationFailed();
        state.editor.cancel();
        state.message = null;
        return true;
    }

    fn navigationFailed() bool {
        state.setFailure(.stale_location);
        return false;
    }

    pub fn model(arena: std.mem.Allocator) shell.Model {
        const session = &state.workspace.session;
        const work = &state.workbench;
        const current_build = work.build_generation == session.generation;
        var result: shell.Model = .{
            .workspace = if (session.root) |root| std.fs.path.basename(root.path) else null,
            .workspace_path = if (session.root) |root| root.path else null,
            .active = if (session.active) |id| @intFromEnum(id) else null,
            .font_size = @floatFromInt(state.configuration.settings.get(.font_size).value.integer),
            .tab_size = state.editor.tab_size,
            .message = if (state.message) |status| status.message() else null,
            .status = state.status.document,
            .tree = state.explorer.rows(arena) catch &.{},
            .matches = work.searchResults(arena),
            .search_result_mode = work.last_search_mode,
            .search_status = work.searchStatus(),
            .search_running = work.query_job != null,
            .problems = if (current_build and work.build.state == .finished) work.problems else &.{},
            .build_status = work.buildStatus(arena),
            .build_running = current_build and work.build.state == .running,
            .build_approval = if (work.approval) .{
                .executable = work.executable.?,
                .trust_required = work.trusted != session.generation,
                .unsaved = workspaceEdits(session.root.?.path, false) catch unreachable,
                .timeout_seconds = work.build_timeout_seconds,
            } else null,
            .build_lines = if (current_build) work.build.outputLines(arena) else &.{},
            .output_truncated = current_build and work.build.outputIncomplete(),
            .language = languageModel(session.active, arena),
            .prompt = state.pending != null,
            .reload_prompt = if (state.pending) |intent| intent == .reload else false,
            .recovery_prompt = if (state.inspection) |inspection| switch (inspection.status) {
                .unchanged => "Open the recovered changes as an unsaved document.",
                .diverged => "The file on disk changed. Restore into an unsaved buffer to keep both versions.",
                .missing => "The original file is missing. Restore into an unsaved buffer.",
                .unreadable, .unverified => "The original file could not be verified. Restore into an unsaved buffer.",
                .already_saved => "The snapshot already matches the file on disk.",
            } else null,
        };
        const items = arena.alloc(shell.File, session.documents.items.len) catch return result;
        for (items, 0..) |*item, index| {
            const id = session.documentIdAt(index).?;
            const view = session.view(id) catch unreachable;
            item.* = .{ .id = @intFromEnum(id), .name = std.fs.path.basename(view.resource), .dirty = view.dirty, .external = view.external_changed };
        }
        result.files = items;
        if (state.catalogue) |catalogue| {
            const recovery_items = arena.alloc(shell.RecoveryFile, catalogue.entries.len) catch return result;
            var count: usize = 0;
            for (catalogue.entries, 0..) |entry, index| {
                if (entry != .available or state.recovered.isSet(index)) continue;
                recovery_items[count] = .{ .index = index, .name = std.fs.path.basename(entry.available.resource) };
                count += 1;
            }
            result.recoveries = recovery_items[0..count];
        }
        if (session.active) |id| result.line_count = (session.view(id) catch return result).model.lineCount();
        return result;
    }

    fn languageModel(active: ?application.DocumentId, arena: std.mem.Allocator) shell.LanguageModel {
        const client = &state.lsp;
        const counters = client.counters;
        return .{
            .status = client.status(),
            .executable = if (client.executable) |path| path else state.selected_zls orelse state.workbench.environment.get("ZIGIDE_ZLS"),
            .version = if (client.busy()) client.version else null,
            .busy = client.busy(),
            .can_stop = client.busy() and !client.stop_wanted,
            .can_probe = if (active) |id| client.canProbe(@intFromEnum(id)) else false,
            .probing = client.pending_probe != null,
            .probe_status = switch (client.outcome) {
                .idle => "",
                .pending => "Waiting for document symbols…",
                .symbols => |count| std.fmt.allocPrint(arena, "ZLS returned {d} document symbols", .{count}) catch "",
                .cancelled => "Language request cancelled",
                .timed_out => "Language request timed out",
                .invalid_response => "Invalid document symbols from ZLS",
                .server_error => "ZLS could not return document symbols",
            },
            .activity = if (counters.opened +| counters.changed +| counters.saved +| counters.closed +| counters.cancelled != 0)
                std.fmt.allocPrint(arena, "Opened {d} · Changed {d} · Saved {d} · Closed {d} · Cancelled {d}", .{
                    counters.opened, counters.changed, counters.saved, counters.closed, counters.cancelled,
                }) catch ""
            else
                "",
        };
    }

    pub fn viewportFrame(id: u64, visible: ui.VisibleLines, column: usize, arena: std.mem.Allocator) ?application.viewport.Snapshot {
        const session = &state.workspace.session;
        const active = session.active orelse return null;
        if (@intFromEnum(active) != id) return null;
        const view = session.view(active) catch return null;
        return application.viewport.captureColumns(arena, view, visible.first, visible.count, column) catch null;
    }

    pub fn cursor() ?shell.Cursor {
        const session = &state.workspace.session;
        const view = session.view(session.active orelse return null) catch return null;
        const position = view.model.position(view.selection.active) catch return null;
        return .{ .id = @intFromEnum(view.id), .version = view.model.version, .anchor = view.selection.anchor, .caret = view.selection.active, .line = position.line, .column = position.column };
    }

    pub fn command(action: Editor.Action) void {
        state.editor.dispatch(action, .none) catch state.setFailure(if (action == .save) .save else .edit);
    }

    pub fn shortcut(stroke: Configuration.keybindings.Stroke) bool {
        var cancellation: foundation.cancellation.Source = .{};
        const result = state.configuration.press(&state.context.commands, stroke, state.clock.clock().monotonic(), cancellation.token()) catch {
            state.setFailure(.edit);
            return true;
        };
        return result != .unmatched;
    }

    pub fn select(document: shell.Cursor, anchor: usize, caret_value: usize) void {
        state.editor.select(@enumFromInt(document.id), document.version, anchor, caret_value) catch state.setFailure(.edit);
    }

    pub fn markedText() []const u8 {
        const session = &state.workspace.session;
        const view = session.view(session.active orelse return "") catch return "";
        return if (state.editor.currentMark(view)) |mark| mark.text else "";
    }

    pub fn changeMark(value: []const u8) void {
        state.editor.updateMark(value) catch state.setFailure(.edit);
    }

    pub fn cancelMark() void {
        state.editor.cancel();
    }

    pub fn finishEditorEvents() void {
        state.editor.finishEventBatch();
    }

    pub fn commitText(value: []const u8) void {
        state.editor.dispatch(.insert, .{ .text = value }) catch state.setFailure(.edit);
    }

    pub fn clipboard(value: @FieldType(Editor.Editor, "clipboard")) void {
        state.editor.clipboard = value;
    }
};
