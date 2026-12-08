const std = @import("std");
const application = @import("application");
const foundation = @import("foundation");
const adapters = @import("adapters");
const shell = @import("native_shell");
const ui = @import("ui").shell;
const Toolchain = @import("toolchain.zig");
const Workbench = @import("workbench.zig").Workbench;
const UserData = @import("user_data.zig");
const preview_benchmark = @import("preview_benchmark.zig");
const terminal_adapter = @import("terminal");
const diagnostics = application.diagnostics;
const contributions = application.extension_contributions;

pub const dvui_app = shell.App(Host).definition;
pub const panic = shell.panic;
pub const std_options: std.Options = .{ .logFn = shell.logFn };

const Configuration = application.configuration;
const Recovery = application.recovery;
const Editor = application.editor;
const Lsp = adapters.LspClient;

const LanguageCommand = struct { id: []const u8, title: []const u8 };
const language_commands: std.EnumArray(Lsp.Feature, LanguageCommand) = .init(.{
    .completion = .{ .id = "zigide.language.complete", .title = "Complete at Cursor" },
    .hover = .{ .id = "zigide.language.hover", .title = "Show Hover Information" },
    .definition = .{ .id = "zigide.language.definition", .title = "Go to Definition" },
    .references = .{ .id = "zigide.language.references", .title = "Find References" },
    .formatting = .{ .id = "zigide.language.format", .title = "Format Document" },
    .document_symbols = .{ .id = "zigide.language.documentSymbols", .title = "Show Document Symbols" },
    .workspace_symbols = .{ .id = "zigide.language.workspaceSymbols", .title = "Find Workspace Symbols" },
});

const LanguageTarget = struct {
    stamp: application.FileStamp,
    document: ?application.DocumentId,
    version: ?u64,
};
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
    stale_problem,
    build_save,
    watch,
    toolchain,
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
            .stale_problem => "This diagnostic location changed or is unavailable. Refresh the diagnostics and try again.",
            .build_save => "Build stopped before launch. Resolve the file save error and try again.",
            .watch => "File watching is unavailable. Reopen the workspace to retry.",
            .toolchain => "Tool selections could not be saved. Check toolchain.json in Application Support.",
            .watch_root => "The workspace folder moved or was removed. Open its new location.",
            .reload => "The disk file could not be reloaded. The editor still has its contents.",
        };
    }
};

const OutlineCache = struct {
    id: application.DocumentId,
    revision: u64,
    source: ?[:0]u8 = null,
    result: application.document_outline.Result = .{},

    fn deinit(self: OutlineCache, a: std.mem.Allocator) void {
        a.free(self.result.symbols);
        if (self.source) |source| a.free(source);
    }
};

const SyntaxCache = struct {
    document: application.DocumentId,
    revision: u64,
    spans: ?[]application.zig_highlight.Span = null,

    fn deinit(self: SyntaxCache, a: std.mem.Allocator) void {
        if (self.spans) |spans| a.free(spans);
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
    smoke_fixture: ?[]const u8 = null,
    preview: ?preview_benchmark.Trial = null,
    message: ?Failure = null,
    pending_picker: ?shell.Pick = null,
    pending_workbench: ?shell.WorkAction = null,
    workbench: Workbench,
    terminal: terminal_adapter.Terminal,
    lsp: adapters.LspClient,
    language_targets: [Lsp.max_results]?LanguageTarget = @splat(null),
    language_received: bool = false,
    language_feedback: ?[]const u8 = null,
    searching_symbols: bool = false,
    outline_cache: ?OutlineCache = null,
    syntax_cache: ?SyntaxCache = null,
    previous_lsp_phase: Lsp.Phase = .stopped,
    toolchain: Toolchain.Setup,
    language_start_pending: bool = false,
    watch: adapters.macos_watch.Watch,
    rescan_at: ?i96 = null,
    observe_documents: ?usize = null,
    extension_process: adapters.LocalExtensionProcess,
    extensions: contributions.Manager = undefined,
    extension_catalog: ?application.extension_discovery.Catalog = null,
    extension_build: ?contributions.TaskAuthorization = null,
    quit_after_extensions: bool = false,

    fn init(self: *State, init_data: std.process.Init, test_mode: bool) !void {
        self.* = .{
            .allocator = init_data.gpa,
            .clock = .{ .io = init_data.io },
            .queue = .{ .io = init_data.io },
            .resources = .{ .io = init_data.io },
            .files = .{ .io = init_data.io },
            .config_files = .{ .io = init_data.io, .max_bytes = Configuration.json.max_bytes },
            .smoke = test_mode,
            .toolchain = .init(init_data.gpa, init_data.io, init_data.environ_map),
            .workbench = Workbench.init(init_data.gpa, init_data.io, init_data.environ_map),
            .terminal = .init(init_data.gpa, init_data.io),
            .lsp = adapters.LspClient.init(init_data.gpa, init_data.io),
            .watch = .{ .allocator = init_data.gpa },
            .extension_process = .{ .io = init_data.io },
        };
        errdefer self.workbench.deinit();
        errdefer self.toolchain.deinit();
        errdefer self.lsp.deinit();
        self.context = application.Context.init(self.allocator, .{
            .clock = self.clock.clock(),
            .log_sink = .{ .context = self, .write = writeLog },
            .ui = self.queue.port(),
        });
        self.lsp.diagnostic_sink = .{ .context = self, .receive = receiveDiagnostics };
        errdefer self.context.deinit();
        self.workspace = application.Workspace.init(self.allocator, self.resources.port());
        errdefer self.workspace.deinit();
        self.workspace.files = self.files.port();
        self.tree_files = .{ .io = init_data.io, .files = &self.files };
        self.explorer = application.explorer.Explorer.init(self.allocator, self.tree_files.port());
        errdefer self.explorer.deinit();
        self.status = .{ .session = &self.workspace.session };
        var paths: Configuration.Paths = .initFill(null);
        const arena = init_data.arena.allocator();
        const profile = if (test_mode) null else UserData.resolve(arena, init_data.environ_map.get("HOME")) catch |err| switch (err) {
            error.InvalidHomeDirectory => null,
            else => return err,
        };
        if (!test_mode) {
            if (profile) |data| {
                paths.set(.user_settings, try data.path(arena, .settings));
                paths.set(.user_keybindings, try data.path(arena, .keybindings));
                self.openRecovery(init_data.io, arena, data) catch self.setFailure(.recovery);
                self.toolchain.attach(try data.path(arena, .toolchain));
                if (self.toolchain.profile_problem) self.setFailure(.toolchain);
            } else self.setFailure(.configuration);
        }
        self.configuration = Configuration.Configuration.init(self.allocator, paths, self.config_files.port());
        errdefer self.configuration.deinit();
        self.editor = .{ .allocator = self.allocator, .workspace = &self.workspace, .registry = &self.context.commands };
        try self.editor.register();
        errdefer self.editor.dispose();
        try self.registerNavigation();
        try self.context.start(&.{});
        self.extensions = .{
            .a = self.allocator,
            .registry = &self.context.commands,
            .session = &self.workspace.session,
            .problems = &self.workbench.problems,
            .clock = self.clock.clock(),
            .factory = self.extension_process.factory(),
            .ide_version = @import("project").version,
        };
        if (!test_mode) self.loadExtensions(init_data, profile) catch self.workbench.output.record(.application, "Extension packages could not be indexed.");
    }

    fn loadExtensions(self: *State, init_data: std.process.Init, profile: ?UserData) !void {
        const user = if (profile) |data| try data.path(init_data.arena.allocator(), .extensions) else null;
        const roots: application.extension_discovery.Roots = .{ .user = user, .development = init_data.environ_map.get("ZIGIDE_EXTENSION_DEVELOPMENT") };
        var files: adapters.LocalExtensionPackages = .{ .io = init_data.io };
        self.extension_catalog = try application.extension_discovery.discover(self.allocator, files.port(), roots);
        try self.extensions.install(&self.extension_catalog.?, roots);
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
            fn problems(raw: *anyopaque, _: application.CommandArguments, _: foundation.cancellation.Token) !void {
                const self_ptr: *State = @ptrCast(@alignCast(raw));
                self_ptr.pending_workbench = .problems;
            }
            fn output(raw: *anyopaque, _: application.CommandArguments, _: foundation.cancellation.Token) !void {
                const self_ptr: *State = @ptrCast(@alignCast(raw));
                self_ptr.pending_workbench = .output;
            }
            fn terminal(raw: *anyopaque, _: application.CommandArguments, _: foundation.cancellation.Token) !void {
                const self_ptr: *State = @ptrCast(@alignCast(raw));
                self_ptr.pending_workbench = .terminal;
            }
            fn hasWorkspace(raw: *anyopaque) bool {
                const self_ptr: *State = @ptrCast(@alignCast(raw));
                return self_ptr.workspace.session.root != null and self_ptr.pending == null and !self_ptr.workbench.approval;
            }
            fn appearance(raw: *anyopaque, _: application.CommandArguments, _: foundation.cancellation.Token) !void {
                const self_ptr: *State = @ptrCast(@alignCast(raw));
                self_ptr.pending_workbench = .appearance;
            }
            fn toggleAppearance(raw: *anyopaque, _: application.CommandArguments, _: foundation.cancellation.Token) !void {
                const self_ptr: *State = @ptrCast(@alignCast(raw));
                self_ptr.pending_workbench = .toggle_appearance;
            }
            fn settings(raw: *anyopaque, _: application.CommandArguments, _: foundation.cancellation.Token) !void {
                const self_ptr: *State = @ptrCast(@alignCast(raw));
                self_ptr.pending_workbench = .settings;
            }
        };
        _ = try self.context.commands.register("zigide.file.open", .{ .context = self, .title = "Open File…", .call = Nav.openFile });
        _ = try self.context.commands.register("zigide.folder.open", .{ .context = self, .title = "Open Folder…", .call = Nav.openFolder });
        _ = try self.context.commands.register("zigide.file.close", .{ .context = self, .title = "Close Active Document", .call = Nav.closeDocument, .enabled = Nav.canClose });
        _ = try self.context.commands.register("zigide.file.reload", .{ .context = self, .title = "Reload From Disk…", .call = Nav.reload, .enabled = Nav.canReload });
        _ = try self.context.commands.register("zigide.workspace.find", .{ .context = self, .title = "Find in Workspace", .call = Nav.find, .enabled = Nav.hasWorkspace });
        _ = try self.context.commands.register("zigide.workspace.build", .{ .context = self, .title = "Run Zig Build", .call = Nav.build, .enabled = Nav.hasWorkspace });
        _ = try self.context.commands.register("zigide.language.show", .{ .context = self, .title = "Show Language Server", .call = Nav.language, .enabled = Nav.hasWorkspace });
        _ = try self.context.commands.register("zigide.workspace.problems", .{ .context = self, .title = "Show Problems", .call = Nav.problems, .enabled = Nav.hasWorkspace });
        _ = try self.context.commands.register("zigide.workspace.output", .{ .context = self, .title = "Show Output", .call = Nav.output, .enabled = Nav.hasWorkspace });
        _ = try self.context.commands.register("zigide.workspace.terminal", .{ .context = self, .title = "Open Terminal", .call = Nav.terminal, .enabled = Nav.hasWorkspace });
        _ = try self.context.commands.register("zigide.theme.select", .{ .context = self, .title = "Color Theme…", .call = Nav.appearance });
        _ = try self.context.commands.register("zigide.theme.toggle", .{ .context = self, .title = "Toggle Light and Dark Theme", .call = Nav.toggleAppearance });
        _ = try self.context.commands.register("zigide.configuration.editUser", .{ .context = self, .title = "Settings…", .call = Nav.settings });
        inline for (std.enums.values(Lsp.Feature)) |feature| {
            const Command = struct {
                fn enabled(raw: *anyopaque) bool {
                    const owner: *State = @ptrCast(@alignCast(raw));
                    return owner.languageUnavailable(feature) == null;
                }
                fn call(raw: *anyopaque, _: application.CommandArguments, _: foundation.cancellation.Token) !void {
                    const owner: *State = @ptrCast(@alignCast(raw));
                    owner.pending_workbench = switch (feature) {
                        .references => .references,
                        .definition => .definition,
                        .hover => .hover,
                        .formatting => .format,
                        else => .language,
                    };
                    if (feature == .workspace_symbols) {
                        if (owner.lsp.pending_probe != null) owner.lsp.cancelProbe() else owner.lsp.clearResult();
                        owner.searching_symbols = true;
                        owner.language_feedback = null;
                    } else try owner.runLanguageQuery(feature, "");
                }
            };
            const descriptor = language_commands.get(feature);
            _ = try self.context.commands.register(descriptor.id, .{ .context = self, .title = descriptor.title, .call = Command.call, .enabled = Command.enabled });
        }
    }

    fn languageUnavailable(self: *State, feature: Lsp.Feature) ?[]const u8 {
        if (self.pending != null or self.workbench.approval or self.workspace.session.root == null) return "Open a workspace and close any active dialog";
        const session = &self.workspace.session;
        const view = if (session.active) |id| session.view(id) catch null else null;
        if (view) |doc| {
            if (doc.external_changed and feature != .workspace_symbols) return "Resolve the document’s external change first";
        }
        const document: ?Lsp.Document = if (view) |doc| .{
            .id = @intFromEnum(doc.id),
            .path = doc.resource,
            .version = doc.model.version,
            .saved = doc.saved_version,
            .bytes = "",
        } else null;
        return self.lsp.unavailable(feature, document);
    }

    fn runLanguageQuery(self: *State, feature: Lsp.Feature, query: []const u8) !void {
        if (self.languageUnavailable(feature) != null) return error.LanguageFeatureUnavailable;
        const session = &self.workspace.session;
        const view = if (feature == .workspace_symbols) null else try session.view(session.active.?);
        var snapshot = if (view) |doc| try doc.model.snapshot(self.allocator) else null;
        defer if (snapshot) |*owned| owned.deinit();
        try self.lsp.query(.{
            .feature = feature,
            .document = if (view) |doc| .{
                .id = @intFromEnum(doc.id),
                .path = doc.resource,
                .version = doc.model.version,
                .saved = doc.saved_version,
                .bytes = snapshot.?.bytes,
            } else null,
            .caret = if (view) |doc| doc.selection.active else 0,
            .symbol_query = query,
            .tab_size = self.editor.tab_size,
            .insert_spaces = self.editor.insert_spaces,
        });
        self.language_received = false;
        self.language_feedback = null;
        self.searching_symbols = feature == .workspace_symbols;
    }

    fn languageDocument(self: *const State, info: Lsp.RequestInfo) ?application.DocumentId {
        const id: application.DocumentId = @enumFromInt(info.document orelse return null);
        if (self.workspace.session.active != id) return null;
        const view = self.workspace.session.view(id) catch return null;
        if (info.version != view.model.version or view.external_changed) return null;
        if ((info.feature == .completion or info.feature == .hover) and info.caret != view.selection.active) return null;
        return id;
    }

    fn stampLanguageResult(self: *State, target: Lsp.Location) !LanguageTarget {
        const session = &self.workspace.session;
        const root = session.root orelse return error.WorkspaceClosed;
        const relative = application.work_loop.relativePath(root.path, target.path) orelse return error.OutsideWorkspace;
        var index: usize = 0;
        while (session.documentIdAt(index)) |id| : (index += 1) {
            const view = try session.view(id);
            if (!std.mem.eql(u8, view.resource, target.path)) continue;
            if (view.external_changed or self.lsp.documentVersion(target.path) != view.model.version) return error.StaleLocation;
            const disk = try self.tree_files.stamp(root.path, relative);
            const base = (try session.baseStamp(id)) orelse return error.StaleLocation;
            if (!disk.eql(base)) return error.StaleLocation;
            return .{ .stamp = disk, .document = id, .version = view.model.version };
        }
        return .{ .stamp = try self.tree_files.stamp(root.path, relative), .document = null, .version = null };
    }

    fn receiveLanguage(self: *State) void {
        const info = self.lsp.request_info orelse return;
        if (info.document != null and self.languageDocument(info) == null) {
            if (self.lsp.pending_probe != null) self.lsp.cancelProbe() else if (self.lsp.outcome == .result) self.lsp.clearResult();
            return;
        }
        if (self.lsp.outcome != .result or self.language_received) return;
        self.language_received = true;
        switch (self.lsp.outcome.result) {
            .formatting => |edits| {
                self.applyLanguageEdits(info, edits) catch {
                    self.language_feedback = "Formatting edits were rejected. Run Format Document again.";
                    return;
                };
                self.language_feedback = if (edits.len == 0) "Document is already formatted" else "Document formatted. Undo restores the previous text.";
                self.lsp.clearResult();
            },
            .items => |items| {
                for (items.entries, 0..) |item, i| {
                    self.language_targets[i] = if (item.location) |target| self.stampLanguageResult(target) catch null else null;
                }
            },
            else => {},
        }
    }

    fn applyLanguageEdits(self: *State, info: Lsp.RequestInfo, edits: []const Lsp.Edit) !void {
        const id = self.languageDocument(info) orelse return error.StaleLocation;
        const converted = try self.allocator.alloc(application.Edit, edits.len);
        defer self.allocator.free(converted);
        for (edits, 0..) |edit, i| converted[i] = .{ .start = edit.start, .end = edit.end, .inserted = edit.inserted };
        self.editor.cancel();
        const formatting = info.feature == .formatting;
        const view = try self.workspace.session.view(id);
        var snapshot = if (formatting) try view.model.snapshot(self.allocator) else null;
        defer if (snapshot) |*owned| owned.deinit();
        try self.workspace.session.transaction(id, .{
            .version = info.version,
            .edits = converted,
            .after = if (snapshot) |before| application.language_edits.selection(before.bytes, view.selection, converted) else null,
            .command = .{ .kind = if (formatting) .formatting else .command, .id = if (formatting) "zigide.language.format" else "zigide.language.complete" },
        });
    }

    fn openLanguageTarget(self: *State, item: Lsp.Location, stamp: LanguageTarget) !void {
        const session = &self.workspace.session;
        const root = session.root orelse return error.WorkspaceClosed;
        const path = application.work_loop.relativePath(root.path, item.path) orelse return error.OutsideWorkspace;
        const expected = stamp.stamp;
        const tree = self.tree_files.port();
        var disk = try tree.read(tree.context, self.allocator, root.path, path);
        defer disk.deinit();
        if (!expected.eql(disk.stamp)) return error.StaleLocation;
        var snapshot: ?application.Snapshot = null;
        defer if (snapshot) |*owned| owned.deinit();
        var index: usize = 0;
        while (session.documentIdAt(index)) |id| : (index += 1) {
            const view = try session.view(id);
            if (!std.mem.eql(u8, view.resource, item.path)) continue;
            if (view.external_changed or (stamp.document != null and stamp.document != id) or
                (if (stamp.version) |version| version != view.model.version else view.dirty)) return error.StaleLocation;
            snapshot = try view.model.snapshot(self.allocator);
            break;
        }
        if (stamp.document != null and snapshot == null) return error.StaleLocation;
        const range = try self.lsp.locationSpan(if (snapshot) |buffer| buffer.bytes else disk.bytes, item);
        const document = try self.workspace.openTreeFileAtStamp(tree, path, expected);
        const view = try session.view(document);
        try session.select(document, .{ .version = view.model.version, .anchor = range.start, .active = range.end });
        self.editor.cancel();
        self.message = null;
    }

    fn openRecovery(self: *State, io: std.Io, arena: std.mem.Allocator, profile: UserData) !void {
        try profile.prepare(io);
        const path = try profile.path(arena, .recovery);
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
        self.terminal.deinit();
        self.watch.stop();
        self.lsp.deinit();
        self.extensions.deinit();
        if (self.extension_catalog) |*catalogue| catalogue.deinit();
        self.workbench.deinit();
        if (self.outline_cache) |cache| cache.deinit(self.allocator);
        if (self.syntax_cache) |cache| cache.deinit(self.allocator);
        self.toolchain.deinit();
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
        if (self.message != failure) self.workbench.output.record(.application, failure.message());
        self.message = failure;
    }

    fn writeLog(raw: *anyopaque, event: foundation.logging.Event) error{Unavailable}!void {
        const self: *State = @ptrCast(@alignCast(raw));
        var scratch: [180]u8 = undefined;
        const message = std.fmt.bufPrint(&scratch, "{s} · {s} · {s}{s}{s}", .{
            @tagName(event.severity),                               @tagName(event.subsystem), @tagName(event.name),
            if (event.failure != null) " · " else "",
            if (event.failure) |failure| failure.message() else "",
        }) catch return error.Unavailable;
        self.workbench.output.record(.application, message);
    }

    fn receiveDiagnostics(raw: *anyopaque, event: diagnostics.Event) void {
        const self: *State = @ptrCast(@alignCast(raw));
        const store = &self.workbench.problems;
        switch (event) {
            .reset => store.clearOwner(.zls),
            .close => |id| store.forget(.{ .owner = .zls, .resource = id }),
            .replace => |report| {
                const session = &self.workspace.session;
                const root = session.root orelse return;
                const id: application.DocumentId = @enumFromInt(report.document);
                const view = session.view(id) catch return;
                if (!std.mem.eql(u8, view.resource, report.path)) return;
                if (report.version) |version| if (version != view.model.version or view.external_changed) return;
                const path = application.work_loop.relativePath(root.path, report.path) orelse return;
                var rows: [diagnostics.max_batch]diagnostics.Diagnostic = undefined;
                const count = @min(rows.len, report.entries.len);
                for (report.entries[0..count], rows[0..count]) |entry, *row| {
                    row.* = .{ .path = path, .entry = entry };
                    if (report.version) |version| if (entry.span) |span| {
                        row.target = .{ .buffer = .{ .id = id, .version = version, .span = span } };
                    };
                }
                const changed = store.replace(.{ .owner = .zls, .resource = report.document }, report.version, rows[0..count], report.limited or count < report.entries.len) catch {
                    self.workbench.problem_failure = true;
                    return;
                };
                if (changed and count != 0) {
                    var scratch: [64]u8 = undefined;
                    const message = std.fmt.bufPrint(&scratch, "ZLS published {d} diagnostic{s}", .{ count, if (count == 1) "" else "s" }) catch "ZLS published diagnostics";
                    self.workbench.output.record(.zls, message);
                }
            },
        }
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
        self.terminal.stop();
        self.extension_build = null;
        self.language_start_pending = false;
        self.lsp.stop();
        self.searching_symbols = false;
        self.language_feedback = null;
        self.explorer.reset(null) catch unreachable;
        self.clearWorkspaceSettings();
        switch (pending) {
            .close => self.just_closed = true,
            .quit => {
                self.extensions.stopAll();
                if (self.extensions.busy()) {
                    self.quit_after_extensions = true;
                } else self.context.shutdown(self.deadline()) catch self.setFailure(.lifecycle);
            },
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
            self.terminal.stop();
            self.language_start_pending = false;
            self.lsp.stop();
            self.searching_symbols = false;
            self.language_feedback = null;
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

const WorkspaceLaunch = struct {
    folder: []const u8,
    file: ?[]const u8 = null,
    start_zls: bool = false,

    fn parse(args: []const [:0]const u8) !WorkspaceLaunch {
        if (args.len < 2 or args[1].len == 0 or std.mem.startsWith(u8, args[1], "--")) return error.InvalidWorkspaceLaunch;
        var result: WorkspaceLaunch = .{ .folder = args[1] };
        var index: usize = 2;
        while (index < args.len) : (index += 1) {
            const flag = args[index];
            if (std.mem.eql(u8, flag, "--file") and result.file == null) {
                index += 1;
                if (index == args.len or args[index].len == 0 or std.mem.startsWith(u8, args[index], "--"))
                    return error.InvalidWorkspaceLaunch;
                result.file = args[index];
            } else if (std.mem.eql(u8, flag, "--start-zls") and !result.start_zls) {
                result.start_zls = true;
            } else {
                return error.InvalidWorkspaceLaunch;
            }
        }
        return result;
    }

    fn open(self: WorkspaceLaunch) void {
        state.openFolder(self.folder) catch return state.setFailure(.resources);
        if (self.file) |file| {
            _ = state.workspace.openTreeFile(state.tree_files.port(), file) catch return state.setFailure(.explorer);
        }
        if (self.start_zls) Host.startLanguage();
    }
};

pub fn main(init: std.process.Init) !u8 {
    const launched_at = if (@import("project").release_native) 0 else std.Io.Clock.awake.now(init.io).nanoseconds;
    const args = init.minimal.args.toSlice(init.arena.allocator()) catch return shell.launchError("Close other apps to free memory, then open Zigide again.");
    const smoke_mode = !@import("project").release_native and args.len == 2 and std.mem.eql(u8, args[1], "--smoke");
    const preview_mode = !@import("project").release_native and args.len == 2 and std.mem.eql(u8, args[1], "--preview-benchmark");
    const usage = "Open one file or use --workspace <folder> [--file <relative file>] [--start-zls].";
    const workspace = if (args.len > 1 and std.mem.eql(u8, args[1], "--workspace"))
        WorkspaceLaunch.parse(args[1..]) catch return shell.launchError(usage)
    else
        null;
    if (workspace == null and args.len > 1 and !smoke_mode and !preview_mode and
        (args.len != 2 or std.mem.eql(u8, args[1], "--start-zls") or std.mem.eql(u8, args[1], "--file")))
        return shell.launchError(usage);
    if (preview_mode) return runPreviewBenchmark(init, launched_at);
    state.init(init, smoke_mode) catch |err| {
        if (smoke_mode) return err;
        return shell.launchError("Zigide could not initialize its application services. Open Zigide again or check the app installation.");
    };
    defer state.deinit();
    if (smoke_mode) return runSmoke(init);
    if (workspace) |launch| launch.open() else if (args.len == 2) Host.open(.file, args[1]);
    return shell.run(init, smoke_mode);
}

fn runPreviewBenchmark(init: std.process.Init, launched_at: i96) !u8 {
    const io = init.io;
    var random: [16]u8 = undefined;
    io.random(&random);
    const name = "zigide-preview-benchmark-" ++ std.fmt.bytesToHex(random, .lower);
    const temporary = try std.Io.Dir.openDirAbsolute(io, init.environ_map.get("TMPDIR") orelse "/tmp", .{});
    defer temporary.close(io);
    try temporary.createDir(io, name, .fromMode(0o700));
    defer temporary.deleteTree(io, name) catch {};
    const root = try temporary.realPathFileAlloc(io, name, init.arena.allocator());
    const quit = measured: {
        try state.init(init, true);
        defer state.deinit();
        state.preview = .{ .root = root, .launched_at = launched_at };
        const status = try shell.run(init, true);
        if (status != 0) return status;
        break :measured state.preview.?.quit_started orelse return error.IncompletePreviewBenchmark;
    };
    preview_benchmark.sample("shutdown", 0, preview_benchmark.now(io) - quit, 0);
    return 0;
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
    const longer_document = "// minimap\n" ** 100;
    try dir.writeFile(init.io, .{ .sub_path = "fixture.zig", .data = "before\n" ++ longer_document });
    try dir.createDir(init.io, "examples", .default_dir);
    const arabic_source = "// مرحبا في Zigide\n// مرحبا مرة أخرى\n// " ++ "نص طويل في Zigide مع أرقام ١٢٣ وإشارة 👩‍💻. " ** 10 ++ "\n";
    try dir.writeFile(init.io, .{ .sub_path = "examples/نص.zig", .data = arabic_source });
    state.smoke_fixture = path;
    const status = try shell.run(init, true);
    if (status != 0) return status;
    const bytes = try dir.readFileAlloc(init.io, "fixture.zig", init.gpa, .limited(4096));
    defer init.gpa.free(bytes);
    if (!std.mem.eql(u8, bytes, "after\n" ++ longer_document)) return error.SmokeDirtySaveDidNotPersist;
    const arabic = try dir.readFileAlloc(init.io, "examples/نص.zig", init.gpa, .limited(4096));
    defer init.gpa.free(arabic);
    if (!std.mem.eql(u8, arabic, "// toolbar save\n" ++ arabic_source)) return error.SmokeArabicSourceChanged;
    return 0;
}

const Host = struct {
    pub fn smoke() bool {
        return state.smoke;
    }

    pub fn smokeOpenWorkspace() !void {
        const path = state.smoke_fixture orelse return error.InvalidSmokeState;
        state.smoke_fixture = null;
        try state.openFolder(path);
        _ = try state.workbench.problems.replace(.{ .owner = .build }, null, &.{
            .{ .path = "examples/نص.zig", .entry = .{ .severity = .err, .message = "مرحبا" } },
            .{ .path = "fixture.zig", .entry = .{ .severity = .information, .message = "Related note" } },
        }, false);
        const id = try state.workspace.openFile("fixture.zig");
        try state.workspace.session.edit(id, &.{.{ .start = 0, .end = 6, .inserted = "after" }});
    }

    pub fn smokeWordWrap(enabled: bool) !void {
        if (!state.smoke) return error.InvalidSmokeState;
        var values = state.configuration.settings.user;
        values.set(.word_wrap, .{ .boolean = enabled });
        try state.configuration.settings.replace(.user, values);
    }

    pub fn previewActive() bool {
        return !@import("project").release_native and state.preview != null;
    }

    pub fn previewFrame() !bool {
        if (@import("project").release_native) return false;
        const trial = if (state.preview) |*current| current else return false;
        const io = state.clock.io;
        const frame = trial.frame;
        if (trial.search_started) |start| {
            const search = &state.workbench.workspace_search;
            if (search.search_failure) |err| return err;
            if (search.shown_search != null) {
                const results = search.searchResults(state.allocator);
                if (results.len != 1 or !std.mem.eql(u8, results[0].match, preview_benchmark.marker) or
                    !std.mem.eql(u8, results[0].path, preview_benchmark.search_name))
                    return error.PreviewSearchResultMissing;
                preview_benchmark.sample("workspace_search", 0, preview_benchmark.now(io) - start, 0);
                trial.search_started = null;
            } else if (preview_benchmark.now(io) - start > 5 * std.time.ns_per_s) return error.PreviewSearchDeadline;
        }
        if (frame > preview_benchmark.last_sample_frame) {
            if (trial.search_started == null) {
                trial.quit_started = preview_benchmark.now(io);
                request(.quit);
                if (!stopped()) return error.PreviewShutdownIncomplete;
            }
            return false;
        }
        if (frame == 1) {
            if (trial.idle_until) |deadline| {
                if (preview_benchmark.now(io) < deadline) return false;
                preview_benchmark.sample("idle_rss", 0, 0, try preview_benchmark.rss());
                trial.idle_until = null;
            }
            const directory = try std.Io.Dir.openDirAbsolute(io, trial.root, .{});
            defer directory.close(io);
            try preview_benchmark.fixture(io, directory, state.allocator);
        }
        trial.started_at = preview_benchmark.now(io);
        switch (frame) {
            0 => {},
            1 => {
                try state.openFolder(trial.root);
                _ = try state.workspace.openFile(preview_benchmark.fixture_name);
                return true;
            },
            2 => {
                trial.search_started = trial.started_at;
                find(preview_benchmark.marker, .text);
            },
            else => {
                if (frame % 2 == 1) {
                    const line = if (frame % 8 == 3) 1 else 2 + frame * 480;
                    if (!goToLine(line)) return error.PreviewMissingLine;
                    commitText("ن");
                } else {
                    command(.undo);
                    if (!goToLine(2 + frame * 640)) return error.PreviewMissingLine;
                }
                return true;
            },
        }
        return false;
    }

    pub fn previewDrawn() !void {
        if (@import("project").release_native) return;
        const trial = if (state.preview) |*current| current else return;
        const now = preview_benchmark.now(state.clock.io);
        switch (trial.frame) {
            0 => {
                preview_benchmark.sample("startup_workbench_draw", 0, now - trial.launched_at, try preview_benchmark.rss());
                trial.idle_until = now + std.time.ns_per_s;
            },
            1 => {
                if (trial.idle_until != null) return;
                preview_benchmark.sample("workspace_open_draw", 0, now - trial.started_at, try preview_benchmark.rss());
            },
            3...preview_benchmark.last_sample_frame => {
                const name = if (trial.frame % 2 == 1) "edit_draw" else "scroll_draw";
                const index = (trial.frame - 3) / 2;
                preview_benchmark.sample(name, index, now - trial.started_at, 0);
                if (trial.frame == preview_benchmark.last_sample_frame)
                    preview_benchmark.sample("workspace_final_rss", 0, 0, try preview_benchmark.rss());
            },
            else => {},
        }
        trial.frame += 1;
    }

    pub fn tick(focus_lost: bool) void {
        state.queue.drain();
        state.terminal.tick();
        state.explorer.tick();
        state.workbench.tick(&state.tree_files, if (state.workspace.session.root) |root| root.path else null);
        const now = state.clock.clock().monotonic();
        state.reconcile(now.ns);
        state.extensions.tick();
        if (state.extension_build) |task| {
            if (!state.extensions.taskAllowed(task)) {
                state.extension_build = null;
                if (state.workspace.session.root) |root| state.workbench.confirmBuild(root.path, false);
            }
        }
        if (state.quit_after_extensions and !state.extensions.busy()) {
            state.quit_after_extensions = false;
            state.context.shutdown(state.deadline()) catch state.setFailure(.lifecycle);
            return;
        }
        state.syncLanguage() catch |err| state.lsp.reportSyncFailure(err);
        const session = &state.workspace.session;
        if (!state.smoke) {
            state.toolchain.tick(session.generation, if (session.root) |root| root.path else null);
            driveLanguageStart();
        }
        const active_view = if (session.active) |id| session.view(id) catch null else null;
        state.lsp.setInlayHints(state.configuration.settings.get(.inlay_hints).value.boolean);
        if (active_view) |active|
            state.lsp.decorateDocument(@intFromEnum(active.id), active.model.version)
        else
            state.lsp.decorateDocument(null, 0);
        state.receiveLanguage();
        state.lsp.tick();
        if (state.previous_lsp_phase != state.lsp.phase) {
            state.previous_lsp_phase = state.lsp.phase;
            // The phase name is closed metadata. Server stderr is drained
            // without retaining raw log lines or protocol payloads.
            var buffer: [80]u8 = undefined;
            const message = std.fmt.bufPrint(&buffer, "ZLS · {s}", .{@tagName(state.lsp.phase)}) catch unreachable;
            state.workbench.output.record(.zls, message);
        }
        state.receiveLanguage();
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
        return state.context.state == .stopped and !state.lsp.busy() and state.terminal.pid == null;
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
            .zig => changeTool(.zig, path),
            .zls => changeTool(.zls, path),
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
        state.extensions.clearNotice();
        state.message = null;
    }

    fn settingsResource(layer: Configuration.settings.Layer) Configuration.Resource {
        return if (layer == .user) .user_settings else .workspace_settings;
    }

    pub fn settingsView(layer: Configuration.settings.Layer) shell.SettingsView {
        const config = &state.configuration;
        var effective: std.EnumArray(Configuration.settings.Key, Configuration.settings.Effective) = undefined;
        for (std.enums.values(Configuration.settings.Key)) |key| effective.set(key, config.settings.get(key));
        return .{
            .file = config.file(settingsResource(layer)),
            .overrides = if (layer == .user) config.settings.user else config.settings.workspace,
            .effective = effective,
        };
    }

    pub fn hasKeybindingsFile() bool {
        return state.configuration.file(.user_keybindings).stamp != null;
    }

    pub fn openKeybindings() bool {
        const file = state.configuration.file(.user_keybindings);
        if (file.stamp == null) return false;
        _ = state.workspace.openFile(file.path orelse return false) catch return false;
        return true;
    }

    pub fn openSettingsFile(layer: Configuration.settings.Layer) bool {
        const path = state.configuration.file(settingsResource(layer)).path orelse return false;
        _ = state.workspace.openFile(path) catch return false;
        return true;
    }

    pub fn writeSetting(layer: Configuration.settings.Layer, key: Configuration.settings.Key, value: ?Configuration.settings.Value) ?[]const u8 {
        const config = &state.configuration;
        const path = config.file(settingsResource(layer)).path orelse return "Choose a workspace to edit its settings.";
        const session = &state.workspace.session;
        for (0..session.documents.items.len) |index| {
            const document = session.view(session.documentIdAt(index).?) catch continue;
            if (document.dirty and std.mem.eql(u8, document.resource, path))
                return "Save or close the unsaved settings file, then try again.";
        }
        config.saveSetting(layer, key, value) catch |err| return switch (err) {
            error.InvalidExistingConfiguration => "Fix the current settings JSON before saving a setting.",
            error.ExternalChange, error.DestinationExists => "The settings file changed. Wait for it to reload, then try again.",
            error.InvalidConfiguration => "Check the setting’s value and scope.",
            else => "Could not save the settings file. Check its permissions.",
        };
        return null;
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

    pub fn treeCollapse() void {
        state.explorer.collapseFolders();
    }

    pub fn treeRefresh() void {
        state.explorer.refresh() catch state.setFailure(.explorer);
    }

    pub fn treeCreate(folder: []const u8, name: []const u8) ?[]const u8 {
        const root = state.workspace.session.root orelse return "Open a workspace first.";
        if (name.len == 0 or std.mem.indexOfAny(u8, name, "/\x00\r\n") != null or
            std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, ".."))
            return "Enter a file name without path separators.";
        const relative = std.fs.path.join(state.allocator, &.{ folder, name }) catch return "Could not allocate the file path.";
        defer state.allocator.free(relative);
        state.tree_files.createEmpty(root.path, relative) catch |err| return switch (err) {
            error.PathAlreadyExists => "A file or folder with this name already exists.",
            error.NameTooLong => "This file name is too long.",
            error.FileNotFound => "The destination folder no longer exists.",
            else => "Could not create a file in this folder.",
        };
        _ = state.workspace.openTreeFile(state.tree_files.port(), relative) catch {
            state.setFailure(.explorer);
            return null;
        };
        state.editor.cancel();
        return null;
    }

    pub fn treeOpen(id: usize) void {
        const relative = state.explorer.relativeFile(id) orelse return;
        _ = state.workspace.openTreeFile(state.tree_files.port(), relative) catch return state.setFailure(.explorer);
        state.editor.cancel();
    }

    pub fn paletteEntries(arena: std.mem.Allocator, query: []const u8) []const application.palette.Entry {
        const entries = application.palette.filter(arena, &state.context.commands, query) catch return &.{};
        for (entries) |*entry| {
            if (entry.disabled == null) continue;
            for (std.enums.values(Lsp.Feature)) |feature| {
                if (std.mem.eql(u8, entry.command.id, language_commands.get(feature).id)) {
                    entry.disabled = state.languageUnavailable(feature) orelse entry.disabled;
                    break;
                }
            }
        }
        return entries;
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

    pub fn extensionActionPending() bool {
        return state.extensions.actionPending();
    }

    pub fn extensionPollFast() bool {
        return state.extensions.transportPending();
    }

    pub fn confirmExtension(approved: bool) void {
        state.extensions.confirm(approved);
    }

    pub fn dismissExtensionTasks() void {
        state.extensions.dismissTasks();
    }

    pub fn selectExtensionTask(index: usize) void {
        const root = state.workspace.session.root orelse return;
        if (state.workbench.approval or state.workbench.build.child != null) return;
        const task = state.extensions.chooseTask(index) orelse return;
        const dirty = workspaceEdits(root.path, false) catch return;
        const timeout = state.configuration.settings.get(.build_timeout_seconds).value.integer;
        state.workbench.beginExtensionBuild(root.path, dirty != 0, @intCast(timeout), state.toolchain.executable(.zig));
        if (state.workbench.approval) state.extension_build = task;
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
            .references => language_commands.get(.references).id,
            .definition => language_commands.get(.definition).id,
            .appearance => "zigide.theme.select",
            .toggle_appearance => "zigide.theme.toggle",
            .settings => "zigide.configuration.editUser",
            .language => "zigide.language.show",
            .hover => language_commands.get(.hover).id,
            .format => language_commands.get(.formatting).id,
            .problems => "zigide.workspace.problems",
            .output => "zigide.workspace.output",
            .terminal => "zigide.workspace.terminal",
        };
        state.context.commands.dispatch(id, .none, cancellation.token()) catch {};
    }

    pub fn takeWorkAction() ?shell.WorkAction {
        const result = state.pending_workbench;
        state.pending_workbench = null;
        return result;
    }

    pub const TerminalKey = terminal_adapter.Key;

    pub fn startTerminal() void {
        if (state.terminal.pid != null) return;
        const root = state.workspace.session.root orelse return;
        state.terminal.start(root.path, state.workbench.environment) catch {
            state.terminal.status = "Could not start the terminal shell.";
        };
    }

    pub fn closeTerminal() void {
        state.terminal.stop();
    }

    pub fn terminalActive() bool {
        return state.terminal.pid != null;
    }

    pub fn terminalInfo() shell.TerminalInfo {
        return .{
            .open = state.terminal.vt != null,
            .running = state.terminal.fd != null,
            .rows = state.terminal.rows,
            .history = state.terminal.history_len,
            .status = state.terminal.status,
            .shell = std.fs.path.basename(state.workbench.environment.get("SHELL") orelse "/bin/zsh"),
        };
    }

    pub fn resizeTerminal(rows: u16, cols: u16) void {
        state.terminal.resize(rows, cols);
    }

    pub fn terminalPalette(colors: [16]u32) void {
        state.terminal.setPalette(colors);
    }

    pub fn terminalRow(index: usize, arena: std.mem.Allocator) !terminal_adapter.Row {
        return state.terminal.row(index, arena);
    }

    pub fn terminalCursor() ?terminal_adapter.Cursor {
        return state.terminal.cursor();
    }

    pub fn terminalText(bytes: []const u8, paste: bool) void {
        state.terminal.text(bytes, paste);
    }

    pub fn terminalControl(letter: u8) void {
        state.terminal.control(letter);
    }

    pub fn terminalKey(key: TerminalKey, shift: bool, alt: bool, ctrl: bool) void {
        state.terminal.key(key, shift, alt, ctrl);
    }

    pub fn find(query: []const u8, mode: application.work_loop.SearchMode) void {
        const root = state.workspace.session.root orelse return;
        state.message = null;
        state.workbench.workspace_search.search(root.path, query, mode);
    }

    pub fn cancelSearch() void {
        state.workbench.workspace_search.cancelSearch();
    }

    pub fn quickOpen(query: []const u8) void {
        const root = state.workspace.session.root orelse return;
        state.workbench.quick_open.search(root.path, query, .filenames);
    }

    pub fn closeQuickOpen() void {
        state.workbench.quick_open.reset(state.workspace.session.generation);
    }

    pub fn quickSymbols(scope: shell.SymbolScope, query: []const u8) ?[]const u8 {
        const feature: Lsp.Feature = switch (scope) {
            .document => .document_symbols,
            .workspace => .workspace_symbols,
        };
        if (state.languageUnavailable(feature)) |reason| return reason;
        state.runLanguageQuery(feature, query) catch return "ZLS could not start the symbol request.";
        return null;
    }

    pub fn outline() shell.OutlineView {
        const session = &state.workspace.session;
        const id = session.active orelse return .{};
        const view = session.view(id) catch return .{};
        if (!std.ascii.endsWithIgnoreCase(view.resource, ".zig")) return .{ .available = false };
        const cached = if (state.outline_cache) |cache| cache.id == id and cache.revision == view.revision else false;
        if (!cached) {
            const a = state.allocator;
            if (state.outline_cache) |cache| cache.deinit(a);
            state.outline_cache = .{ .id = id, .revision = view.revision };
            const cache = &state.outline_cache.?;
            if (view.model.len() > application.document_outline.max_bytes) {
                cache.result.limited = true;
            } else {
                cache.source = a.allocSentinel(u8, view.model.len(), 0) catch null;
                if (cache.source) |source| {
                    if (view.model.read(.{ .start = 0, .end = source.len }, source)) |_| {
                        cache.result = application.document_outline.read(a, source) catch .{ .limited = true };
                    } else |_| {
                        cache.result.limited = true;
                    }
                } else cache.result.limited = true;
            }
        }
        return .{
            .available = true,
            .symbols = state.outline_cache.?.result.symbols,
            .limited = state.outline_cache.?.result.limited,
            .revision = view.revision,
            .caret = view.selection.active,
        };
    }

    pub fn outlineLine(offset: usize) usize {
        const session = &state.workspace.session;
        const view = session.view(session.active orelse return 0) catch return 0;
        const position = view.model.position(offset) catch return 0;
        return position.line + 1;
    }

    pub fn goToOutline(symbol: application.document_outline.Symbol) bool {
        const session = &state.workspace.session;
        const id = session.active orelse return false;
        const view = session.view(id) catch return false;
        const cache = state.outline_cache orelse return false;
        if (cache.id != id or cache.revision != view.revision) return false;
        state.editor.cancel();
        session.select(id, .{
            .version = view.model.version,
            .anchor = symbol.name_start,
            .active = symbol.name_end,
        }) catch return false;
        return true;
    }

    pub fn goToLine(number: usize) bool {
        if (number == 0) return false;
        const session = &state.workspace.session;
        const id = session.active orelse return false;
        const view = session.view(id) catch return false;
        const line = view.model.lineRange(number - 1) catch return false;
        state.editor.cancel();
        session.select(id, .{ .version = view.model.version, .anchor = line.start, .active = line.start }) catch return false;
        return true;
    }

    pub fn beginBuild(task: ui.ZigTask) void {
        const root = state.workspace.session.root orelse return;
        state.message = null;
        const dirty = workspaceEdits(root.path, false) catch unreachable;
        const timeout = state.configuration.settings.get(.build_timeout_seconds).value.integer;
        state.workbench.beginBuild(root.path, dirty != 0, @intCast(timeout), task, state.toolchain.executable(.zig));
    }

    pub fn confirmBuild(choice: shell.BuildChoice) void {
        const root = state.workspace.session.root orelse return;
        if (!state.workbench.approval) return;
        if (state.extension_build) |task| {
            state.extension_build = null;
            if (!state.extensions.taskAllowed(task)) return state.workbench.confirmBuild(root.path, false);
        }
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

    pub fn taskRun(a: std.mem.Allocator, task: ui.ZigTask, include_output: bool) application.work_loop.TaskRun {
        return state.workbench.taskRun(a, task, include_output);
    }

    pub fn hasFinishedTasks() bool {
        return state.workbench.hasFinishedTasks();
    }

    pub fn clearFinishedTasks() void {
        state.workbench.clearFinishedTasks();
    }

    pub fn cancelBuild() void {
        state.workbench.build.cancel();
    }

    pub fn recheckTools() void {
        state.toolchain.recheck() catch return state.setFailure(.toolchain);
        state.message = null;
        state.language_feedback = null;
    }

    pub fn changeTool(kind: shell.ToolKind, path: ?[]const u8) void {
        if (state.lsp.busy() or state.workbench.build.child != null or state.workbench.approval) return;
        state.toolchain.save(switch (kind) {
            .zig => .zig,
            .zls => .zls,
        }, path) catch
            return state.setFailure(.toolchain);
        state.message = null;
        state.language_feedback = null;
        state.language_start_pending = false;
    }

    pub fn startLanguage() void {
        if (state.workspace.session.root == null or state.lsp.busy()) return;
        state.language_start_pending = true;
        state.language_feedback = "Checking Zig and ZLS executables…";
    }

    fn driveLanguageStart() void {
        if (!state.language_start_pending) return;
        const root = state.workspace.session.root orelse return;
        if (state.toolchain.view(.zig).phase == .checking or state.toolchain.view(.zls).phase == .checking) return;
        state.language_start_pending = false;
        const zig = state.toolchain.executable(.zig) catch {
            state.language_feedback = "Zig is unavailable. Check the Zig executable in Toolchain settings.";
            return;
        };
        const zls = state.toolchain.executable(.zls) catch {
            state.language_feedback = "ZLS is unavailable. Check the ZLS executable in Toolchain settings.";
            return;
        };
        state.language_feedback = null;
        const env = state.workbench.environment;
        state.lsp.start(.{
            .root = root.path,
            .configured = zls,
            .path = env.get("PATH") orelse "",
            .zig = zig,
            .home = env.get("HOME"),
            .temporary = env.get("TMPDIR"),
        }) catch |err| state.lsp.reportSyncFailure(err);
    }

    pub fn stopLanguage() void {
        state.language_start_pending = false;
        state.lsp.stop();
        state.searching_symbols = false;
        state.language_feedback = null;
    }

    pub fn documentSymbols() void {
        state.runLanguageQuery(.document_symbols, "") catch {
            state.language_feedback = "Document symbols are unavailable. Check the active document and ZLS status.";
        };
    }

    pub fn workspaceSymbols(query: []const u8) void {
        state.runLanguageQuery(.workspace_symbols, query) catch {
            state.language_feedback = "Workspace symbol search is unavailable.";
        };
    }

    pub fn dismissLanguage() void {
        if (state.lsp.pending_probe != null) state.lsp.cancelProbe() else state.lsp.clearResult();
        state.language_feedback = null;
    }

    pub fn clearLanguageResults() void {
        state.searching_symbols = false;
        dismissLanguage();
    }

    pub fn dismissLanguageFromKeyboard(in_editor: bool) bool {
        if (in_editor and (state.lsp.request_info == null or state.lsp.request_info.?.feature != .hover)) return false;
        if (state.lsp.pending_probe != null) {
            dismissLanguage();
        } else if (state.lsp.request_info != null or state.searching_symbols) {
            clearLanguageResults();
        } else return false;
        return true;
    }

    pub fn chooseLanguageResult(index: usize) bool {
        const info = state.lsp.request_info orelse return false;
        if (state.lsp.outcome != .result or state.lsp.outcome.result != .items) return false;
        const entries = state.lsp.outcome.result.items.entries;
        if (index >= entries.len or (info.document != null and state.languageDocument(info) == null)) return false;
        const item = entries[index];
        if (info.feature == .completion) {
            state.applyLanguageEdits(info, item.edits) catch {
                state.language_feedback = "Completion edits were rejected. Request completions again.";
                return false;
            };
            state.lsp.clearResult();
            state.language_feedback = "Completion applied";
            return true;
        }
        const stamp = state.language_targets[index] orelse return false;
        state.openLanguageTarget(item.location orelse return false, stamp) catch {
            state.language_feedback = "This location changed or is unavailable. Run the language command again.";
            return false;
        };
        return true;
    }

    pub fn goTo(location: application.work_loop.Location) bool {
        const root = state.workspace.session.root orelse return false;
        if (location.stamp != null) {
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

    fn openDocumentAt(relative: []const u8) ?application.DocumentId {
        const session = &state.workspace.session;
        const root = session.root orelse return null;
        var index: usize = 0;
        while (session.documentIdAt(index)) |id| : (index += 1) {
            const view = session.view(id) catch continue;
            const path = application.work_loop.relativePath(root.path, view.resource) orelse continue;
            if (std.mem.eql(u8, path, relative)) return id;
        }
        return null;
    }

    fn problemLocation(row: diagnostics.Diagnostic) shell.ProblemLocation {
        const target = row.target orelse return .unavailable;
        const session = &state.workspace.session;
        switch (target) {
            .buffer => |buffer| {
                const view = session.view(buffer.id) catch return .stale;
                if (view.model.version != buffer.version or view.external_changed) return .stale;
                if (buffer.revision) |revision| if (view.revision != revision) return .stale;
            },
            .disk => |disk| if (openDocumentAt(row.path)) |id| {
                const view = session.view(id) catch return .stale;
                const base = (session.baseStamp(id) catch return .stale) orelse return .stale;
                if (view.dirty or view.external_changed or !base.eql(disk.stamp)) return .stale;
            },
        }
        return .available;
    }

    pub fn problems(arena: std.mem.Allocator, filter: diagnostics.Filter, path: ?[]const u8) shell.ProblemView {
        const work = &state.workbench;
        var view: shell.ProblemView = .{
            .loading = work.build_generation == state.workspace.session.generation and work.build.child != null,
            .failed = work.problem_failure or work.build_failure != null,
        };
        var rows: std.ArrayList(shell.ProblemRow) = .empty;
        var seen: std.AutoHashMap(u64, void) = .init(arena);
        for (work.problems.sets) |slot| {
            const batch = slot orelse continue;
            if (filter.owner != null and filter.owner.? != batch.key.owner) continue;
            view.limited = view.limited or batch.limited or work.problems.limited.contains(batch.key.owner);
            for (batch.rows) |row| {
                if (path) |file| if (!std.mem.eql(u8, row.path, file)) continue;
                if (!filter.accepts(batch.key.owner, row)) continue;
                if (rows.items.len == diagnostics.max_visible) {
                    view.limited = true;
                    break;
                }
                var hash = std.hash.Wyhash.init(@intFromEnum(batch.key.owner));
                if (batch.key.extension) |extension| hash.update(std.mem.asBytes(&extension));
                hash.update(row.path);
                hash.update(row.entry.message);
                hash.update(row.entry.source);
                hash.update(row.entry.code);
                hash.update(std.mem.asBytes(&@as(usize, @intFromEnum(row.entry.severity))));
                hash.update(std.mem.asBytes(&@as(usize, row.entry.line orelse 0)));
                hash.update(std.mem.asBytes(&@as(usize, row.entry.column orelse 0)));
                const id = hash.final();
                const unique = seen.getOrPut(id) catch {
                    view.failed = true;
                    break;
                };
                if (unique.found_existing) continue;
                const location = problemLocation(row);
                rows.append(arena, .{
                    .id = id,
                    .owner = batch.key.owner,
                    .diagnostic = row,
                    .location = if (location == .unavailable and batch.key.owner == .zls and batch.version == null) .unverified else location,
                }) catch {
                    view.failed = true;
                    break;
                };
            }
        }
        view.rows = rows.items;
        return view;
    }

    pub fn goToProblem(row: diagnostics.Diagnostic) bool {
        navigateProblem(row) catch {
            state.setFailure(.stale_problem);
            return false;
        };
        state.editor.cancel();
        state.message = null;
        return true;
    }

    fn navigateProblem(row: diagnostics.Diagnostic) !void {
        if (problemLocation(row) != .available) return error.StaleLocation;
        const session = &state.workspace.session;
        const root = session.root orelse return error.WorkspaceClosed;
        const tree = state.tree_files.port();
        var id: application.DocumentId = undefined;
        var span: diagnostics.Span = undefined;
        switch (row.target.?) {
            .disk => |disk| {
                var data = try tree.read(tree.context, state.allocator, root.path, row.path);
                defer data.deinit();
                if (!data.stamp.eql(disk.stamp)) return error.StaleLocation;
                const offset = try diagnostics.diskOffset(data.bytes, disk.point);
                id = try state.workspace.openTreeFileAtStamp(tree, row.path, disk.stamp);
                span = .{ .start = offset, .end = offset };
            },
            .buffer => |buffer| {
                const view = try session.view(buffer.id);
                const base = (try session.baseStamp(buffer.id)) orelse return error.StaleLocation;
                const current = try state.tree_files.stamp(root.path, row.path);
                if (!base.eql(current)) return error.StaleLocation;
                _ = try view.model.position(buffer.span.start);
                _ = try view.model.position(buffer.span.end);
                try session.activate(buffer.id);
                id = buffer.id;
                span = buffer.span;
            },
        }
        const view = try session.view(id);
        try session.select(id, .{ .version = view.model.version, .anchor = span.start, .active = span.end });
    }

    pub fn output(arena: std.mem.Allocator, channel: application.output.Channel) application.output.View {
        if (channel == .extension) return state.extensions.outputView(arena);
        return state.workbench.output.view(arena, channel);
    }

    pub fn extensionRows(arena: std.mem.Allocator) []const shell.ExtensionRow {
        const catalog = if (state.extension_catalog) |*installed| installed else return &.{};
        const rows = arena.alloc(shell.ExtensionRow, catalog.entries.len) catch return &.{};
        for (catalog.entries, rows) |*entry, *row| {
            const status = state.extensions.packageState(entry);
            const name = if (entry.identity) |identity| identity.name else if (std.unicode.utf8ValidateSlice(entry.name)) entry.name else "Invalid package name";
            row.* = .{
                .name = name,
                .id = if (entry.identity) |identity| identity.id else "",
                .version = if (entry.identity) |identity| identity.version else "",
                .status = if (status) |value|
                    switch (value) {
                        .active => "Active",
                        .failed => "Failed",
                        .stopped => "Stopped",
                        .starting => "Starting",
                        .stopping => "Stopping",
                        else => "Inactive",
                    }
                else switch (entry.status) {
                    .inactive => "Installed",
                    .shadowed => "Shadowed",
                    .incompatible_protocol, .unsupported_manifest => "Incompatible",
                    .platform_unavailable => "Platform unavailable",
                    else => "Invalid package",
                },
            };
        }
        return rows;
    }

    fn toolView(kind: Toolchain.Kind) shell.ToolView {
        const tool = state.toolchain.view(kind);
        return .{ .path = tool.executable, .manual = tool.selected != null, .version = tool.version, .status = @enumFromInt(@intFromEnum(tool.phase)) };
    }

    pub fn model(arena: std.mem.Allocator) shell.Model {
        const session = &state.workspace.session;
        const work = &state.workbench;
        const current_build = work.build_generation == session.generation;
        var problem_count: usize = 0;
        var problem_severities: std.EnumArray(diagnostics.Severity, usize) = .initFill(0);
        for (work.problems.sets) |slot| if (slot) |set| {
            problem_count += set.rows.len;
            for (set.rows) |row| problem_severities.getPtr(row.entry.severity).* += 1;
        };
        var result: shell.Model = .{
            .workspace = if (session.root) |root| std.fs.path.basename(root.path) else null,
            .workspace_path = if (session.root) |root| root.path else null,
            .active = if (session.active) |id| @intFromEnum(id) else null,
            .font_size = @floatFromInt(state.configuration.settings.get(.font_size).value.integer),
            .file_icon_theme = state.configuration.settings.get(.file_icon_theme).value.file_icon_theme,
            .tab_size = state.editor.tab_size,
            .minimap = state.configuration.settings.get(.minimap).value.boolean,
            .word_wrap = state.configuration.settings.get(.word_wrap).value.boolean,
            .zig = toolView(.zig),
            .zls = toolView(.zls),
            .tool_settings_available = state.toolchain.profile != null,
            .message = if (state.message) |status| status.message() else null,
            .status = state.status.document,
            .tree = state.explorer.rows(arena) catch &.{},
            .matches = work.workspace_search.searchResults(arena),
            .search_result_mode = work.workspace_search.last_search_mode,
            .search_status = work.workspace_search.searchStatus(),
            .search_running = work.workspace_search.query_job != null,
            .quick_matches = work.quick_open.searchResults(arena),
            .quick_status = work.quick_open.searchStatus(),
            .problem_count = problem_count,
            .problem_severities = problem_severities,
            .workspace_trusted = session.root != null and work.trusted == session.generation,
            .build_status = work.buildStatus(arena),
            .build_running = current_build and work.build.child != null,
            .build_approval = if (work.approval) .{
                .task = work.requested_task,
                .executable = work.executable.?,
                .trust_required = work.trusted != session.generation,
                .unsaved = workspaceEdits(session.root.?.path, false) catch unreachable,
                .timeout_seconds = work.build_timeout_seconds,
                .extension_task = if (state.extension_build) |task| state.extensions.taskSource(task.owner) else null,
            } else null,
            .build_lines = if (current_build) work.build.outputLines(arena) else &.{},
            .output_truncated = current_build and work.build.outputIncomplete(),
            .workspace_generation = session.generation,
            .language = languageModel(arena),
            .extension_consent = state.extensions.consent(),
            .extension_notice = state.extensions.notice(),
            .extension_task_source = if (state.extensions.task_owner) |owner| state.extensions.taskSource(owner) else null,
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
        if (arena.alloc(contributions.TaskOffer, state.extensions.tasks.len)) |tasks| {
            for (state.extensions.tasks, tasks) |item, *copy| {
                copy.* = .{ .label = arena.dupe(u8, item.label) catch return result };
            }
            result.extension_tasks = tasks;
        } else |_| {}
        const items = arena.alloc(shell.File, session.documents.items.len) catch return result;
        for (items, 0..) |*item, index| {
            const id = session.documentIdAt(index).?;
            const view = session.view(id) catch unreachable;
            const path = if (session.root) |root| application.work_loop.relativePath(root.path, view.resource) orelse view.resource else view.resource;
            item.* = .{
                .id = @intFromEnum(id),
                .name = std.fs.path.basename(view.resource),
                .path = path,
                .dirty = view.dirty,
                .external = view.external_changed,
            };
            if (session.active == id) result.active_path = path;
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
        if (session.active) |id| {
            const view = session.view(id) catch return result;
            result.line_count = view.model.lineCount();
            result.file_bytes = view.model.len();
            result.document_language = state.extensions.language(view.resource);
        }
        return result;
    }

    fn languageModel(arena: std.mem.Allocator) shell.LanguageModel {
        const client = &state.lsp;
        const counters = client.counters;
        const feature = if (client.request_info) |info| info.feature else null;
        const items = if (client.outcome == .result and client.outcome.result == .items) client.outcome.result.items else null;
        var rows: std.ArrayList(shell.LanguageRow) = .empty;
        var omitted: usize = 0;
        if (items) |list| {
            omitted = list.excluded;
            for (list.entries, 0..) |entry, i| {
                const title = if (entry.location) |target| title: {
                    if (state.language_targets[i] == null) {
                        omitted += 1;
                        continue;
                    }
                    const root = state.workspace.session.root orelse continue;
                    const path = application.work_loop.relativePath(root.path, target.path) orelse continue;
                    const position = std.fmt.allocPrint(arena, "{s}:{d}:{d}", .{
                        path, @as(usize, target.range.start.line) + 1, @as(usize, target.range.start.character) + 1,
                    }) catch continue;
                    break :title if (entry.label.len != 0) std.fmt.allocPrint(arena, "{s} · {s} · {s}", .{ entry.label, entry.kind, position }) catch continue else position;
                } else arena.dupe(u8, entry.label) catch continue;
                rows.append(arena, .{
                    .index = i,
                    .title = title,
                    .name = arena.dupe(u8, entry.label) catch break,
                    .kind = if (feature == .document_symbols) arena.dupe(u8, entry.kind) catch break else "",
                    .line = if (entry.location) |target| target.range.start.line +| 1 else null,
                }) catch break;
            }
        }
        const summary = if (items) |list| std.fmt.allocPrint(arena, "{d} {s}{s}{s}{s}", .{
            rows.items.len,
            if (feature == .completion) "completion" else "location",
            if (rows.items.len == 1) "" else "s",
            if (list.limited) " · result limit reached" else "",
            if (omitted > 0) " · unsupported or unavailable results omitted" else "",
        }) catch "" else "";
        const caption = if (feature) |f| language_commands.get(f).title else "Language request";
        const feedback = state.language_feedback orelse switch (client.outcome) {
            .idle => "",
            .pending => std.fmt.allocPrint(arena, "{s} · Waiting for ZLS…", .{caption}) catch "",
            .result => |result| switch (result) {
                .items => summary,
                .empty => if (feature == .formatting) "ZLS returned no formatting changes" else "ZLS returned no results",
                else => "",
            },
            .cancelled => "Language request cancelled",
            .timed_out => "Language request timed out",
            .invalid_response => "ZLS returned an invalid result",
            .server_error => "ZLS could not complete the request",
        };
        return .{
            .status = client.status(),
            .status_label = switch (client.phase) {
                .stopped => "ZLS stopped",
                .starting, .initializing => "ZLS starting",
                .ready => "ZLS ready",
                .stopping => "ZLS stopping",
                .restart_wait => "ZLS retrying",
                .failed => "ZLS failed",
            },
            .executable = if (client.executable) |path| path else state.toolchain.view(.zls).executable,
            .version = if (client.busy()) client.version else null,
            .busy = client.busy(),
            .can_stop = client.busy() and !client.stop_wanted,
            .document_symbols = state.languageUnavailable(.document_symbols) == null,
            .workspace_symbols = state.searching_symbols and state.languageUnavailable(.workspace_symbols) == null,
            .completion = feature == .completion,
            .can_go_to_definition = state.languageUnavailable(.definition) == null,
            .can_find_references = state.languageUnavailable(.references) == null,
            .references = feature == .references,
            .symbol_scope = if (feature) |current| switch (current) {
                .document_symbols => .document,
                .workspace_symbols => .workspace,
                else => null,
            } else null,
            .pending = client.pending_probe != null,
            .probe_status = feedback,
            .rows = rows.items,
            .hover = if (feature == .hover and client.outcome == .result and client.outcome.result == .hover)
                arena.dupe(u8, client.outcome.result.hover.text) catch ""
            else if (feature == .hover) feedback else "",
            .activity = if (counters.opened +| counters.changed +| counters.saved +| counters.closed +| counters.cancelled != 0)
                std.fmt.allocPrint(arena, "Opened {d} · Changed {d} · Saved {d} · Closed {d} · Cancelled {d}", .{
                    counters.opened, counters.changed, counters.saved, counters.closed, counters.cancelled,
                }) catch ""
            else
                "",
        };
    }

    pub fn inlayHints(id: u64, version: u64) []const @import("ui").InlayHint {
        return state.lsp.inlayHints(id, version) orelse &.{};
    }

    pub fn semanticHighlights(id: u64, version: u64) []const application.zig_highlight.Span {
        return state.lsp.semanticHighlights(id, version) orelse &.{};
    }

    pub fn syntaxHighlights(id: u64) ?[]const application.zig_highlight.Span {
        const session = &state.workspace.session;
        const document = session.active orelse return null;
        if (@intFromEnum(document) != id) return null;
        const view = session.view(document) catch return null;
        if (state.syntax_cache) |cache| {
            if (cache.document == document and cache.revision == view.revision) return cache.spans;
            cache.deinit(state.allocator);
        }

        state.syntax_cache = .{ .document = document, .revision = view.revision };
        if (!std.ascii.endsWithIgnoreCase(view.resource, ".zig") or view.model.len() > application.zig_highlight.max_source_bytes)
            return null;
        const a = state.allocator;
        const source = a.allocSentinel(u8, view.model.len(), 0) catch return null;
        defer a.free(source);
        view.model.read(.{ .start = 0, .end = source.len }, source) catch return null;
        const spans = application.zig_highlight.document(a, source) catch return null;
        state.syntax_cache.?.spans = spans;
        return spans;
    }

    pub fn sampleMinimap(id: u64, rows: []application.viewport.MinimapRow, tab_size: usize) bool {
        const session = &state.workspace.session;
        const document = session.active orelse return false;
        if (@intFromEnum(document) != id) return false;
        const view = session.view(document) catch return false;
        application.viewport.sampleMinimap(view, rows, tab_size) catch return false;
        return true;
    }

    pub fn viewportSource(id: u64) ?application.viewport.Source {
        const session = &state.workspace.session;
        const active = session.active orelse return null;
        if (@intFromEnum(active) != id) return null;
        return session.view(active) catch null;
    }

    pub fn viewportFrame(id: u64, visible: ui.VisibleLines, column: usize, arena: std.mem.Allocator) ?application.viewport.Snapshot {
        const view = viewportSource(id) orelse return null;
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

    pub fn findDocument(current: shell.Cursor, query: []const u8, arena: std.mem.Allocator) ?ui.FindResults {
        const session = &state.workspace.session;
        const id = session.active orelse return null;
        if (@intFromEnum(id) != current.id) return null;
        const view = session.view(id) catch return null;
        if (view.model.version != current.version) return null;
        const bytes = view.model.copy(arena) catch return null;
        return ui.findInDocument(bytes, query, current.anchor, current.caret);
    }

    pub fn canFormatDocument() bool {
        return state.languageUnavailable(.formatting) == null;
    }

    pub fn shortcut(stroke: Configuration.keybindings.Stroke) bool {
        var cancellation: foundation.cancellation.Source = .{};
        var arena: std.heap.ArenaAllocator = .init(state.allocator);
        defer arena.deinit();
        const bindings = state.extensions.keybindings(arena.allocator());
        const result = state.configuration.pressWithExtensions(&state.context.commands, stroke, state.clock.clock().monotonic(), cancellation.token(), bindings) catch {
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
