const std = @import("std");
const dvui = @import("dvui");
const ui_mod = @import("ui");
const ui = ui_mod.shell;
const editor_ui = @import("editor.zig");
const terminal_ui = @import("terminal.zig");
const icons = @import("icons.zig");
const Icon = icons.Icon;
const shaping = @import("shaping.zig");
const theme = @import("theme.zig");
const c = dvui.backend.c;
const settings = ui_mod.settings;

extern fn zigide_watch_activation(*const fn () callconv(.c) void) ?*anyopaque;
extern fn zigide_unwatch_activation(?*anyopaque) void;
extern fn zigide_hide_application() void;
extern fn zigide_startup_alert([*:0]const u8) void;
extern fn zigide_watch_escape(*anyopaque, *const fn () callconv(.c) bool) ?*anyopaque;
extern fn zigide_unwatch_escape(?*anyopaque) void;
extern fn zigide_discard_marked_text(?*anyopaque) void;
extern fn zigide_install_menu(?*const fn ([*:0]const u8) callconv(.c) void) void;
extern fn zigide_configure_titlebar(*anyopaque) void;
extern fn zigide_set_window_appearance(*anyopaque, bool) void;
extern fn zigide_titlebar_inset(*anyopaque) f32;

pub const panic = dvui.App.panic;
pub const logFn = dvui.App.logFn;
pub const Intent = union(enum) { close, quit, document: u64, reload: u64 };
pub const Choice = enum { cancel, save, discard };
pub const BuildChoice = enum { cancel, saved, save };
pub const Pick = enum { folder, file, zig, zls };
pub const ToolKind = enum { zig, zls };
pub const ToolView = struct {
    path: ?[]const u8 = null,
    manual: bool = false,
    version: ?[]const u8 = null,
    status: enum { checking, missing, incompatible, unusable, ready } = .checking,
};
const outline = ui_mod.document_outline;

pub const OutlineView = struct {
    available: bool = false,
    symbols: []const outline.Symbol = &.{},
    limited: bool = false,
    revision: u64 = 0,
    caret: usize = 0,
};

pub const WorkAction = enum { find, build, language, definition, hover, format, complete, problems, output, terminal, references, appearance, toggle_appearance, settings };
const Panel = enum { problems, output, tasks, terminal, references, language };
pub const TerminalInfo = struct {
    open: bool,
    running: bool,
    rows: usize,
    history: usize,
    status: []const u8,
    shell: []const u8,
};
const Sidebar = enum { explorer, search, extensions };
const EditorPage = enum { document, welcome, settings, shortcuts };
const MenuAction = enum {
    new_file,
    open_file,
    open_folder,
    save,
    close_editor,
    find_document,
    find_workspace,
    explorer,
    extensions,
    problems,
    output,
    terminal,
    commands,
    settings,
    welcome,
};
const WalkthroughStep = enum { build, problems, fix, rebuild, definition, references, search, settings };
const SettingsCategory = enum {
    editor,
    language_server,
    appearance,
    tasks,

    fn title(self: SettingsCategory) []const u8 {
        return switch (self) {
            .editor => "Editor",
            .language_server => "Toolchain",
            .appearance => "Appearance",
            .tasks => "Tasks",
        };
    }
};
const SettingRow = struct {
    category: SettingsCategory,
    title: []const u8,
    detail: []const u8,
    control: union(enum) { config: settings.Key, theme, tool: ToolKind, planned: []const u8 },

    fn key(self: SettingRow) []const u8 {
        return switch (self.control) {
            .config => |setting| settings.descriptors.get(setting).name,
            .theme => "workbench.colorTheme",
            .tool => |kind| switch (kind) {
                .zig => "zig.path",
                .zls => "zls.path",
            },
            .planned => |name| name,
        };
    }

    fn matches(self: SettingRow, query: []const u8) bool {
        return query.len == 0 or std.ascii.indexOfIgnoreCase(self.title, query) != null or
            std.ascii.indexOfIgnoreCase(self.key(), query) != null or
            std.ascii.indexOfIgnoreCase(self.category.title(), query) != null or
            std.ascii.indexOfIgnoreCase(self.detail, query) != null;
    }
};

const setting_rows = [_]SettingRow{
    .{ .category = .editor, .title = "Font Size", .detail = "Editor font size in points.", .control = .{ .config = .font_size } },
    .{ .category = .editor, .title = "Tab Size", .detail = "Number of columns in one indentation step.", .control = .{ .config = .tab_size } },
    .{ .category = .editor, .title = "Minimap", .detail = "Show a clickable overview of the document beside the editor.", .control = .{ .config = .minimap } },
    .{ .category = .editor, .title = "Insert Spaces", .detail = "Insert spaces when Tab is pressed.", .control = .{ .config = .insert_spaces } },
    .{ .category = .editor, .title = "Word Wrap", .detail = "Wrap long lines at the editor width.", .control = .{ .config = .word_wrap } },
    .{ .category = .editor, .title = "Indent Guides", .detail = "Draw a vertical guide at each indentation step.", .control = .{ .planned = "editor.indentGuides" } },
    .{ .category = .editor, .title = "Format on Save", .detail = "Format Zig files before saving.", .control = .{ .planned = "editor.formatOnSave" } },
    .{ .category = .language_server, .title = "Suggest While Typing", .detail = "Show suggestions for names and members as you type.", .control = .{ .config = .suggest_on_type } },
    .{ .category = .language_server, .title = "Inlay Hints", .detail = "Show inferred types and argument names from the active language server.", .control = .{ .config = .inlay_hints } },
    .{ .category = .language_server, .title = "Zig Executable", .detail = "Compiler for builds and ZLS. Requires version 0.16.0.", .control = .{ .tool = .zig } },
    .{ .category = .language_server, .title = "ZLS Executable", .detail = "Zig language server. Requires version 0.16.0.", .control = .{ .tool = .zls } },
    .{ .category = .appearance, .title = "Color Theme", .detail = "Color theme for the current workbench.", .control = .theme },
    .{ .category = .appearance, .title = "Preferred Light Theme", .detail = "Light theme used when matching the system.", .control = .{ .planned = "workbench.preferredLightTheme" } },
    .{ .category = .appearance, .title = "Preferred Dark Theme", .detail = "Dark theme used when matching the system.", .control = .{ .planned = "workbench.preferredDarkTheme" } },
    .{ .category = .appearance, .title = "File Icon Theme", .detail = "Line icons or colored badges for workspace files.", .control = .{ .config = .file_icon_theme } },
    .{ .category = .appearance, .title = "Density", .detail = "Row height in trees, lists, and the panel.", .control = .{ .planned = "workbench.density" } },
    .{ .category = .tasks, .title = "Build Timeout", .detail = "Seconds before a task stops. Use 0 for no timeout.", .control = .{ .config = .build_timeout_seconds } },
};

const BreadcrumbTarget = struct { document: u64, length: usize };
const PaletteMode = enum {
    files,
    commands,
    document_symbols,
    workspace_symbols,
    line,

    fn prefix(self: PaletteMode) []const u8 {
        return switch (self) {
            .files => "",
            .commands => ">",
            .document_symbols => "@",
            .workspace_symbols => "#",
            .line => ":",
        };
    }

    fn caption(self: PaletteMode) []const u8 {
        return switch (self) {
            .files => "Files",
            .commands => ">  Commands",
            .document_symbols => "@  Symbols in file",
            .workspace_symbols => "#  Workspace symbols",
            .line => ":  Go to line",
        };
    }

    fn parse(text: []const u8) PaletteMode {
        for (std.enums.values(PaletteMode)[1..]) |mode| {
            if (std.mem.startsWith(u8, text, mode.prefix())) return mode;
        }
        return .files;
    }
};
const PaletteAction = union(enum) {
    document: u64,
    file: ui_mod.work_loop.Location,
    command: ui_mod.palette.Command,
    symbol: usize,
    line: usize,
};
const PaletteItem = struct {
    title: []const u8,
    detail: []const u8 = "",
    section: ?[]const u8 = null,
    file_path: ?[]const u8 = null,
    action: ?PaletteAction = null,
};
pub const File = struct { id: u64, name: []const u8, path: []const u8, dirty: bool, external: bool = false };
pub const Cursor = editor_ui.Cursor;
pub const RecoveryFile = struct { index: usize, name: []const u8 };
pub const ProblemLocation = enum { available, unavailable, stale, unverified };
pub const ProblemRow = struct {
    id: u64,
    owner: ui_mod.diagnostics.Owner,
    diagnostic: ui_mod.diagnostics.Diagnostic,
    location: ProblemLocation,
};
pub const ProblemView = struct {
    rows: []const ProblemRow = &.{},
    loading: bool = false,
    failed: bool = false,
    limited: bool = false,
};
pub const LanguageRow = struct {
    index: usize,
    title: []const u8,
    name: []const u8 = "",
    kind: []const u8 = "",
    line: ?u32 = null,
};

pub const SettingsView = struct {
    file: ui_mod.ConfigurationFile,
    overrides: settings.Values,
    effective: std.EnumArray(settings.Key, settings.Effective),
};
pub const SymbolScope = enum { document, workspace };
pub const LanguageModel = struct {
    server_name: []const u8 = "ZLS",
    uses_zig_tools: bool = true,
    status: []const u8 = "",
    status_label: []const u8 = "",
    executable: ?[]const u8 = null,
    version: ?[]const u8 = null,
    activity: []const u8 = "",
    probe_status: []const u8 = "",
    busy: bool = false,
    can_stop: bool = false,
    document_symbols: bool = false,
    workspace_symbols: bool = false,
    completion: bool = false,
    can_go_to_definition: bool = false,
    can_find_references: bool = false,
    references: bool = false,
    symbol_scope: ?SymbolScope = null,
    pending: bool = false,
    rows: []const LanguageRow = &.{},
    hover: []const u8 = "",
};
const BuildApproval = struct {
    task: ui.ZigTask,
    executable: []const u8,
    trust_required: bool,
    unsaved: usize,
    timeout_seconds: u16,
    extension_task: ?[]const u8 = null,
};
pub const ExtensionRow = struct {
    name: []const u8,
    id: []const u8,
    version: []const u8,
    status: []const u8,
};

pub const Model = struct {
    minimap: bool = true,
    word_wrap: bool = false,
    zig: ToolView = .{},
    zls: ToolView = .{},
    tool_settings_available: bool = false,
    workspace: ?[]const u8 = null,
    workspace_path: ?[]const u8 = null,
    files: []const File = &.{},
    active: ?u64 = null,
    active_path: []const u8 = "",
    tree: []const ui_mod.explorer.Row = &.{},
    status: ?ui_mod.status.Document = null,
    line_count: usize = 0,
    file_bytes: usize = 0,
    font_size: f32 = 14,
    file_icon_theme: settings.FileIconTheme = .minimal,
    tab_size: usize = 4,
    message: ?[]const u8 = null,
    prompt: bool = false,
    reload_prompt: bool = false,
    recoveries: []const RecoveryFile = &.{},
    recovery_prompt: ?[]const u8 = null,
    matches: []const ui_mod.work_loop.Location = &.{},
    quick_matches: []const ui_mod.work_loop.Location = &.{},
    quick_status: []const u8 = "",
    search_needs_refresh: bool = false,
    search_status: []const u8 = "",
    search_running: bool = false,
    problem_count: usize = 0,
    problem_severities: std.EnumArray(ui_mod.diagnostics.Severity, usize) = .initFill(0),
    workspace_trusted: bool = false,
    build_status: []const u8 = "",
    build_running: bool = false,
    build_approval: ?BuildApproval = null,
    build_lines: []const ui_mod.TaskOutput.Line = &.{},
    output_truncated: bool = false,
    workspace_generation: u64 = 0,
    language: LanguageModel = .{},
    extension_consent: ?ui_mod.extensions.Consent = null,
    extension_notice: ?ui_mod.extensions.Notice = null,
    extension_tasks: []const ui_mod.extensions.TaskOffer = &.{},
    extension_task_source: ?[]const u8 = null,
    document_language: ?[]const u8 = null,
};

pub fn run(init: std.process.Init, smoke: bool) !u8 {
    const result = dvui.App.main(init) catch |err| {
        if (!smoke) zigide_startup_alert("Check that SDL3 is installed and that this Mac has an active graphical session.");
        return err;
    };
    if (result != 0 and !smoke) zigide_startup_alert("Check the application's window and graphics dependencies, then open Zigide again.");
    return result;
}

pub fn launchError(text: [:0]const u8) u8 {
    zigide_startup_alert(text);
    return 1;
}

pub fn App(comptime Host: type) type {
    return struct {
        const Self = @This();
        const Dialog = struct {
            mutex: std.Io.Mutex = .init,
            pending: bool = false,
            ready: bool = false,
            result: Selection = .{},
        };
        const Selection = struct {
            failed: bool = false,
            size: usize = 0,
            path: [std.Io.Dir.max_path_bytes]u8 = @splat(0),
            kind: Pick = .folder,
            generation: u64 = 0,
        };
        var dialog: Dialog = .{};
        var focus: ui.Focus = .{};
        var anchors: std.EnumArray(ui.Region, ?dvui.Id) = .initFill(null);
        var move_focus = true;
        var activation = false;
        var hidden = false;
        var view_generation: u64 = 0;
        var was_focused = false;
        var observed_active: ?u64 = null;
        var editor: editor_ui.State = .{};
        var watch: ?*anyopaque = null;
        var escape_watch: ?*anyopaque = null;
        var cocoa_window: ?*anyopaque = null;
        var editor_window_id: c.SDL_WindowID = 0;
        var ime_cancel: std.atomic.Value(bool) = .init(false);
        var native_mark: std.atomic.Value(bool) = .init(false);
        var native_edit_generation: std.atomic.Value(u64) = .init(0);
        var escape_generation: ?u64 = null;
        var discarding_text: std.atomic.Value(bool) = .init(false);
        var previous_filter: c.SDL_EventFilter = null;
        var filter_context: ?*anyopaque = null;
        var frames: usize = 0;
        var initial_draw = true;
        var previous_choice_prompt = false;
        var palette_open = false;
        var palette_focus = false;
        var palette_selection: usize = 0;
        var palette_query: [256]u8 = @splat(0);
        var palette_previous_mode: ?PaletteMode = null;
        var palette_symbol_scope: ?SymbolScope = null;
        var palette_feedback: ?[]const u8 = null;
        var palette_rows_height: f32 = 350;
        var palette_pending: ?struct { command: ui_mod.palette.Command, presented: bool = false } = null;
        var palette_message: ?[]const u8 = null;
        var panel: Panel = .terminal;
        var terminal_view: terminal_ui.State = .{};
        var sidebar: Sidebar = .explorer;
        var welcome_open = false;
        var shortcuts_open = false;
        var welcome_workspace: ?u64 = null;
        var smoke_toolchain_link: dvui.Rect.Physical = .{};
        var walkthrough_step: usize = 0;
        var welcome_icons_error: ?[]const u8 = null;
        var editor_page: EditorPage = .document;
        var open_editors_collapsed = false;
        var close_editor: ?u64 = null;
        var pending_menu: ?MenuAction = null;
        var settings_category: SettingsCategory = .editor;
        var new_file_open = false;
        var new_file_focus = false;
        var new_file_name: [256]u8 = @splat(0);
        var new_file_error: ?[]const u8 = null;
        var new_file_workspace: u64 = 0;
        var refresh_explorer = false;
        var panel_maximized = false;
        var selected_task: usize = 0;
        var viewed_task: ui.ZigTask = .build;
        var outline_query: [256]u8 = @splat(0);
        var outline_revision: ?u64 = null;
        var outline_folded: std.StaticBitSet(outline.max_symbols) = .initEmpty();
        var appearance: theme.Choice = .ember;
        var appearance_preview: ?theme.Choice = null;
        var appearance_needs_focus = false;
        var displayed_appearance: theme.Palette = .ember;
        var pane_sizes: std.EnumArray(ui.Pane, f32) = .init(.{
            .sidebar = ui.Pane.sidebar.default(),
            .panel = ui.Pane.panel.default(),
            .inspector = ui.Pane.inspector.default(),
        });
        var splitter_drag: struct { start: f32 = 0, origin: dvui.Point.Physical = .{} } = .{};
        var splitter_press: struct { pane: ?ui.Pane = null, time: i128 = 0 } = .{};
        var settings_open = false;
        var settings_needs_focus = false;
        var settings_scope: settings.Layer = .user;
        var settings_query: [256]u8 = @splat(0);
        var settings_message: ?[]const u8 = null;
        var settings_baselines: std.EnumArray(settings.Key, ?i64) = .initFill(null);
        var settings_drafts: std.EnumArray(settings.Key, i64) = .initFill(0);
        var search_query: [ui_mod.work_loop.max_query]u8 = @splat(0);
        var search_due: ?i128 = null;
        var search_mode: ui_mod.work_loop.SearchMode = .text;
        var search_workspace: ?u64 = null;
        var symbol_query: [256]u8 = @splat(0);
        var completion_filter: [256]u8 = @splat(0);
        var focus_language_results = false;
        var terminal_workspace: ?u64 = null;
        var focus_search = false;
        var focus_problem = false;
        var problem_owner: usize = 0;
        var problem_severities: std.EnumSet(ui_mod.diagnostics.Severity) = .initFull();
        var problem_query: [256]u8 = @splat(0);
        var find_open = false;
        var find_needs_focus = false;
        var find_field: ?dvui.Id = null;
        var find_previous = false;
        var find_query: [256]u8 = @splat(0);
        var find_cursor: ?Cursor = null;
        var find_results: ?ui.FindResults = null;
        var reveal_crumb: ?BreadcrumbTarget = null;
        var smoke_problem_field: ?dvui.Id = null;
        var smoke_problem_field_rect: dvui.Rect.Physical = .{};
        var smoke_error_control_rect: dvui.Rect.Physical = .{};
        var smoke_save_control_rect: dvui.Rect.Physical = .{};
        var smoke_arabic_file_rect: dvui.Rect.Physical = .{};
        var smoke_sidebar_splitter: dvui.Rect.Physical = .{};
        var smoke_hover_caret: ?usize = null;
        var output_choice: usize = 0;
        var show_task_stream = false;
        var viewed_workspace: ?u64 = null;
        var close_prompt_visible = false;
        var build_prompt_visible = false;
        var extension_prompt_visible = false;

        pub const definition: dvui.App = .{
            .config = .{ .startFn = &options },
            .initFn = initialize,
            .frameFn = frame,
            .deinitFn = deinitialize,
        };

        fn options() dvui.App.StartOptions {
            return .{
                .title = "Zigide",
                .org = "org.zigide",
                .size = .{ .w = 1060, .h = 690 },
                .min_size = .{ .w = ui.minimum_width, .h = ui.minimum_height },
                .persist_window_geometry = false,
                .window_init_options = .{ .theme = theme.make(.ember), .keybinds_zoom = true },
                .hidden = Host.smoke(),
            };
        }

        fn initialize(win: *dvui.Window) !void {
            _ = c.SDL_SetAppMetadata("Zigide", @import("project").version ++ "\x00", "org.zigide.editor");
            Host.clipboard(editor_ui.clipboard(win));
            editor_ui.loadFallback(win, dvui.App.main_init.?.io) catch |err| {
                std.log.warn("The macOS editor fallback font could not load: {s}", .{@errorName(err)});
            };
            if (theme.loadSystemFonts(win, dvui.App.main_init.?.io)) {
                win.themeSet(theme.make(displayed_appearance));
            } else |err| {
                std.log.warn("The macOS system fonts could not load, so Zigide uses its bundled fonts: {s}", .{@errorName(err)});
            }
            const window = win.backend.impl.window;
            editor_window_id = c.SDL_GetWindowID(window);
            cocoa_window = c.SDL_GetPointerProperty(c.SDL_GetWindowProperties(window), c.SDL_PROP_WINDOW_COCOA_WINDOW_POINTER, null);
            if (cocoa_window) |native| {
                zigide_configure_titlebar(native);
                if (!Host.smoke()) zigide_install_menu(nativeMenu);
                escape_watch = zigide_watch_escape(native, escape);
            }
            _ = c.SDL_GetEventFilter(&previous_filter, &filter_context);
            c.SDL_SetEventFilter(filter, null);
            if (!Host.smoke()) watch = zigide_watch_activation(activated);
        }

        fn deinitialize(win: *dvui.Window) void {
            Host.clipboard(null);
            editor.deinit(win.gpa);
            c.SDL_SetEventFilter(previous_filter, filter_context);
            zigide_unwatch_escape(escape_watch);
            zigide_unwatch_activation(watch);
            if (!Host.smoke()) zigide_install_menu(null);
        }

        fn filter(_: ?*anyopaque, input: [*c]c.SDL_Event) callconv(.c) bool {
            if (previous_filter) |prior| if (!prior(filter_context, input)) return false;
            if (input.*.type == c.SDL_EVENT_TEXT_INPUT and input.*.text.windowID == editor_window_id)
                return !discarding_text.load(.acquire);
            if (input.*.type != c.SDL_EVENT_TEXT_EDITING or input.*.edit.windowID != editor_window_id) return true;
            const value = input.*.edit.text;
            if (value == null or discarding_text.load(.acquire)) return false;
            native_mark.store(value[0] != 0, .release);
            _ = native_edit_generation.fetchAdd(1, .release);
            // The pinned DVUI SDL backend stores the preedit length as u8.
            if (c.SDL_strlen(value) <= std.math.maxInt(u8)) return true;
            ime_cancel.store(true, .release);
            return false;
        }

        fn escape() callconv(.c) bool {
            // Cocoa may consume Escape while interpreting marked text before
            // SDL delivers a key event. Cancel via the app's own window.
            if (!native_mark.load(.acquire) and Host.markedText().len == 0) return false;
            // Queue Escape in order with SDL's text events. Other keystrokes
            // in the same frame still belong to the editor.
            var event = std.mem.zeroes(c.SDL_Event);
            event.key.type = c.SDL_EVENT_KEY_DOWN;
            event.key.windowID = editor_window_id;
            event.key.key = c.SDLK_ESCAPE;
            event.key.scancode = c.SDL_SCANCODE_ESCAPE;
            event.key.down = true;
            escape_generation = native_edit_generation.load(.acquire);
            if (!c.SDL_PushEvent(&event)) ime_cancel.store(true, .release);
            return true;
        }

        fn discardComposition() void {
            discarding_text.store(true, .release);
            defer discarding_text.store(false, .release);
            native_mark.store(false, .release);
            zigide_discard_marked_text(cocoa_window);
        }

        fn activated() callconv(.c) void {
            activation = true;
        }

        fn nativeMenu(action: [*:0]const u8) callconv(.c) void {
            pending_menu = std.meta.stringToEnum(MenuAction, std.mem.span(action));
        }

        fn runMenuAction(action: MenuAction, model: Model, window: *c.SDL_Window) void {
            switch (action) {
                .new_file => openNewFile(model),
                .open_file => pick(.file, window),
                .open_folder => pick(.folder, window),
                .save => if (editor_page == .document and model.active != null) Host.command(.save),
                .close_editor => switch (editor_page) {
                    .document => if (model.active) |id| {
                        close_editor = id;
                    },
                    .welcome => closeWelcome(),
                    .settings => closeSettings(),
                    .shortcuts => closeShortcuts(),
                },
                .find_document => if (model.active != null) {
                    editor_page = .document;
                    openEditorFind();
                },
                .find_workspace => showSidebar(.search, false),
                .explorer => showSidebar(.explorer, false),
                .extensions => showSidebar(.extensions, false),
                .problems => showPanel(.problems),
                .output => showPanel(.output),
                .terminal => showPanel(.terminal),
                .commands => openPalette(.commands),
                .settings => openSettings(),
                .welcome => openWelcome(),
            }
        }

        fn frame() !dvui.App.Result {
            const win = dvui.currentWindow();
            // AccessKit can reinitialize its tree between frames. Discard
            // previous text positions if their nodes no longer exist.
            if (win.accesskit.text_runs.getLastOrNull()) |text_run| {
                if (!win.accesskit.nodes.contains(text_run.node_id)) {
                    win.accesskit.text_runs.clearRetainingCapacity();
                    win.accesskit.text_run_prev_parent_id = .zero;
                    win.accesskit.text_run_prev_wordbreak = true;
                }
            }
            const window = win.backend.impl.window;
            var intent: ?Intent = null;
            for (dvui.events()) |*event| {
                switch (event.evt) {
                    .window => |e| if (e.action == .close) {
                        if (intent == null) intent = .close;
                        event.handled = true;
                    },
                    .app => |e| if (e.action == .quit) {
                        intent = .quit;
                        event.handled = true;
                    },
                    .key => |e| if (!event.handled and e.action == .down) {
                        if (new_file_open and !previous_choice_prompt) {
                            if (e.code == .escape and !e.mod.command() and !e.mod.alt() and !e.mod.control()) {
                                closeNewFile();
                                event.handled = true;
                            }
                        } else if (!e.mod.command() and !e.mod.alt() and !e.mod.control() and appearanceKey(e.code)) {
                            event.handled = true;
                        } else if (palette_open and e.code == .escape and !e.mod.command() and !e.mod.alt() and !e.mod.control()) {
                            if (palette_pending != null) palette_message = "Command cancelled";
                            closePalette();
                            event.handled = true;
                        } else if (close_prompt_visible and e.code == .escape and !e.mod.command() and !e.mod.alt() and !e.mod.control()) {
                            Host.confirm(.cancel);
                            event.handled = true;
                        } else if (build_prompt_visible and e.code == .escape and !e.mod.command() and !e.mod.alt() and !e.mod.control()) {
                            Host.confirmBuild(.cancel);
                            event.handled = true;
                        } else if (extension_prompt_visible and e.code == .escape and !e.mod.command() and !e.mod.alt() and !e.mod.control()) {
                            Host.confirmExtension(false);
                            Host.dismissExtensionTasks();
                            event.handled = true;
                        } else if (find_open and focus.region == .editor and !previous_choice_prompt and !native_mark.load(.acquire) and Host.markedText().len == 0 and !e.mod.command() and !e.mod.alt() and !e.mod.control() and e.code == .escape) {
                            closeEditorFind();
                            event.handled = true;
                        } else if (find_open and foundEditorQueryFocus() and !previous_choice_prompt and !e.mod.command() and !e.mod.alt() and !e.mod.control() and e.mod.shift() and e.code == .enter) {
                            find_previous = true;
                            event.handled = true;
                        } else if (!previous_choice_prompt and !palette_open and editor_page == .document and !inspectorDrawerOpen() and e.mod.command() and !e.mod.shift() and !e.mod.alt() and !e.mod.control() and e.code == .f and Host.cursor() != null) {
                            openEditorFind();
                            event.handled = true;
                        } else if (!previous_choice_prompt and !palette_open and editor_page != .document and
                            e.mod.command() and !e.mod.alt() and !e.mod.control() and !e.mod.shift() and e.code == .w)
                        {
                            switch (editor_page) {
                                .settings => closeSettings(),
                                .welcome => closeWelcome(),
                                .shortcuts => closeShortcuts(),
                                .document => unreachable,
                            }
                            event.handled = true;
                        } else if (inspectorDrawerOpen() and e.code == .escape and
                            !e.mod.command() and !e.mod.alt() and !e.mod.control() and !previous_choice_prompt)
                        {
                            toggleInspector();
                            event.handled = true;
                        } else if (!previous_choice_prompt and Host.markedText().len == 0 and e.code == .escape and !e.mod.command() and !e.mod.alt() and !e.mod.control() and
                            (focus.region == .panel and (panel == .language or panel == .references) or focus.region == .editor) and Host.dismissLanguageFromKeyboard(focus.region == .editor))
                        {
                            event.handled = true;
                        } else if (!previous_choice_prompt and !palette_open and e.mod.command() and !e.mod.alt() and !e.mod.control() and e.mod.shift() and
                            (e.code == .e or e.code == .x))
                        {
                            showSidebar(if (e.code == .e) .explorer else .extensions, false);
                            event.handled = true;
                        } else if (!previous_choice_prompt and !palette_open and e.mod.command() and !e.mod.alt() and !e.mod.control() and e.mod.shift() and e.code == .m) {
                            showPanel(.problems);
                            focus_problem = true;
                            move_focus = true;
                            event.handled = true;
                        } else if (!previous_choice_prompt and !palette_open and taskChord(e) != null) {
                            taskShortcut(taskChord(e).?);
                            event.handled = true;
                        } else if (!previous_choice_prompt and !palette_open and e.mod.command() and !e.mod.alt() and !e.mod.control() and
                            ((e.code == .f and e.mod.shift()) or (e.code == .b and !e.mod.shift())))
                        {
                            Host.workAction(if (e.code == .f) .find else .build);
                            event.handled = true;
                        } else if (e.code == .p and e.mod.command() and !e.mod.alt() and !e.mod.control() and !previous_choice_prompt) {
                            if (palette_open) closePalette() else openPalette(if (e.mod.shift()) .commands else .files);
                            event.handled = true;
                        } else if (editor_page != .document and !previous_choice_prompt and !palette_open and appearance_preview == null and
                            (e.mod.command() or e.mod.control()) and editor_ui.shortcut(Host, e))
                        {
                            event.handled = true;
                        } else if (e.code == .f6 and !e.mod.command() and !e.mod.alt() and !e.mod.control()) {
                            if (!previous_choice_prompt) {
                                if (inspectorDrawerOpen()) focus.region = .inspector else focus.advance(e.mod.shift());
                            }
                            move_focus = true;
                            event.handled = true;
                        } else if (e.mod.command() and e.code == .q) {
                            intent = .quit;
                            event.handled = true;
                        } else if (e.mod.command() and e.code == .w) {
                            if (intent == null) intent = .close;
                            event.handled = true;
                        }
                    },
                    else => {},
                }
            }
            const focused = c.SDL_GetWindowFlags(window) & c.SDL_WINDOW_INPUT_FOCUS != 0;
            const pending_escape = escape_generation;
            escape_generation = null;
            if (ime_cancel.swap(false, .acq_rel) or (was_focused and !focused and Host.markedText().len != 0)) {
                Host.cancelMark();
                discardComposition();
                for (dvui.events()) |*event| if (event.evt == .text and event.evt.text.action == .value and event.evt.text.action.value.selected) {
                    event.handled = true;
                };
            } else if (pending_escape == native_edit_generation.load(.acquire)) {
                // Reset Cocoa outside its key dispatch. Resetting it in the
                // monitor can prevent the next Kana keystroke from composing.
                discardComposition();
            }
            Host.tick(was_focused and !focused);
            was_focused = focused;
            if (activation) {
                activation = false;
                if (hidden) {
                    hidden = false;
                    if (!Host.smoke()) {
                        _ = c.SDL_ShowWindow(window);
                        _ = c.SDL_RaiseWindow(window);
                    }
                    move_focus = true;
                }
            }
            if (intent) |requested| Host.request(requested) else readDialog();
            if (Host.takePicker()) |kind| pick(kind, window);
            if (Host.takeWorkAction()) |action| {
                switch (action) {
                    .find => {
                        showSidebar(.search, false);
                    },
                    .build => runTask(.build),
                    .problems => {
                        showPanel(.problems);
                        focus_problem = true;
                        move_focus = true;
                    },
                    .output => {
                        showPanel(.output);
                        move_focus = true;
                    },
                    .terminal => showPanel(.terminal),
                    .appearance => openAppearance(),
                    .settings => openSettings(),
                    .toggle_appearance => {
                        closeAppearance(false);
                        appearance = if (displayed_appearance.dark()) .daylight else .ember;
                        dvui.refresh(null, @src(), null);
                    },
                    .language, .references => {
                        showPanel(if (action == .references) .references else .language);
                        @memset(&completion_filter, 0);
                        focus_language_results = true;
                        move_focus = true;
                    },
                    .definition, .hover, .format, .complete => {
                        if (action == .format) showPanel(.language);
                        if (action == .complete) editor.suggestion_index = 0;
                        editor.reveal = true;
                        focus.region = .editor;
                        move_focus = true;
                    },
                }
            }
            if (Host.smoke() and !Host.previewActive()) {
                frames += 1;
                try smokeFrame(window);
            }
            if (Host.takeClosed()) {
                hidden = true;
                view_generation +%= 1;
                _ = c.SDL_HideWindow(window);
                if (!Host.smoke()) zigide_hide_application();
            }
            if (try Host.previewFrame()) editor.reveal = true;
            if (Host.stopped()) return .close;
            if (!hidden) {
                const model = Host.model(win.arena());
                if (initial_draw) {
                    initial_draw = false;
                    if (model.workspace == null and model.active == null and model.recovery_prompt == null) openWelcome();
                }
                if (pending_menu) |action| {
                    pending_menu = null;
                    const blocked = model.prompt or model.reload_prompt or model.recovery_prompt != null or
                        model.build_approval != null or model.extension_consent != null or model.extension_tasks.len != 0;
                    if (!blocked and !new_file_open and !palette_open and appearance_preview == null) runMenuAction(action, model, window);
                }
                try draw(model, window);
            }
            try Host.previewDrawn();
            // Wake periodically for watch and recovery results even without input.
            const poll_us: i32 = if (Host.extensionPollFast()) 8_000 else if (Host.terminalActive() and focus.panel_visible and panel == .terminal) 20_000 else 120_000;
            dvui.animation(win.data().id, "shell-poll", .{ .start_time = poll_us, .end_time = poll_us + 1 });
            if (Host.smoke()) dvui.refresh(null, @src(), null);
            return .ok;
        }

        fn smokeFrame(window: *c.SDL_Window) !void {
            switch (frames) {
                1, 2 => return,
                3 => {
                    if (editor_page != .welcome or !welcome_open) return error.SmokeWelcomeDidNotOpen;
                    if (smoke_toolchain_link.w <= 0 or smoke_toolchain_link.h <= 0)
                        return error.SmokeToolchainLinkNotVisible;
                    try smokeClick(smoke_toolchain_link);
                    return;
                },
                4 => {
                    const selected_query = std.mem.sliceTo(&settings_query, 0);
                    if (editor_page != .settings or settings_category != .language_server or settings_scope != .user or
                        !std.mem.eql(u8, selected_query, SettingsCategory.language_server.title()))
                        return error.SmokeToolchainSettingsDidNotOpen;
                    closeSettings();
                    if (editor_page != .welcome) return error.SmokeWelcomeDidNotResume;
                    try Host.smokeOpenWorkspace();
                    return;
                },
                else => {},
            }
            const smoke_index = frames - 4;
            switch (smoke_index) {
                1 => {
                    smoke_hover_caret = (Host.cursor() orelse return error.SmokeMissingDocument).caret;
                    const point = editor.smoke_hover_point orelse return error.SmokeEditorNotVisible;
                    _ = try dvui.currentWindow().addEventMouseMotion(.{ .pt = point });
                    return;
                },
                2 => {
                    if (editor.pointer_hover) |*hover| {
                        if (hover.offset != 0 or !hover.card.empty()) return error.SmokeHoverDidNotWait;
                        hover.due = 0;
                    } else return error.SmokeHoverDidNotFindKeyword;
                    return;
                },
                3 => {
                    const hover = editor.pointer_hover orelse return error.SmokeHoverDidNotFindKeyword;
                    const current = Host.cursor() orelse return error.SmokeMissingDocument;
                    if (hover.card.empty() or current.caret != smoke_hover_caret) return error.SmokeHoverDidNotRender;
                    if (panel != .terminal or !Host.terminalInfo().open) return error.SmokeTerminalDidNotStart;
                    const map = editor.minimap.smoke_bounds;
                    if (editor.minimap.smoke_scrollbar_x < map.x + map.w) return error.SmokeScrollbarDidNotFollowMinimap;
                    try smokeClick(.{ .x = map.x, .y = map.y + map.h * 0.8, .w = map.w, .h = map.h * 0.1 });
                    return;
                },
                4 => {
                    if (editor.pointer_hover != null) return error.SmokeHoverDidNotDismiss;
                    if (editor.scroll.viewport.y < 100 or (Host.cursor() orelse return error.SmokeMissingDocument).line != 0)
                        return error.SmokeMinimapDidNotScroll;
                    editor.scroll.scrollToOffset(.vertical, 0);
                    return;
                },
                5 => {
                    focus.advance(false);
                    focus.togglePanel();
                    move_focus = true;
                    const model = Host.model(dvui.currentWindow().arena());
                    for (model.tree) |row| {
                        if (std.mem.eql(u8, row.name, "examples")) {
                            Host.treeToggle(row.id);
                            return;
                        }
                    }
                    return error.SmokeExplorerMissingDirectory;
                },
                6 => {
                    // Deliver a whole drag in one frame, as a fast pointer can.
                    const win = dvui.currentWindow();
                    const start = smoke_sidebar_splitter.center();
                    const scale = dvui.parentGet().screenRectScale(.{}).s;
                    _ = try win.addEventMouseMotion(.{ .pt = start });
                    _ = try win.addEventMouseButton(.left, .press);
                    _ = try win.addEventMouseMotion(.{ .pt = .{ .x = start.x + 80 * scale, .y = start.y } });
                    _ = try win.addEventMouseButton(.left, .release);
                    return;
                },
                7 => {
                    if (pane_sizes.get(.sidebar) != 344) return error.SmokeSidebarDidNotDrag;
                    _ = try dvui.currentWindow().addEventKey(.{ .code = .right, .action = .down, .mod = .lshift });
                    return;
                },
                // A resize applies to the next layout, so the divider's rect settles a frame later.
                8 => {
                    if (pane_sizes.get(.sidebar) != 384) return error.SmokeSidebarKeyDidNotResize;
                    return;
                },
                9 => {
                    try smokeClick(smoke_sidebar_splitter);
                    try smokeClick(smoke_sidebar_splitter);
                    return;
                },
                10 => {
                    if (pane_sizes.get(.sidebar) != ui.Pane.sidebar.default()) return error.SmokeSidebarDidNotReset;
                    try smokeClick(smoke_arabic_file_rect);
                    return;
                },
                else => {},
            }
            switch (smoke_index - 9) {
                2 => {
                    const opened = Host.model(dvui.currentWindow().arena());
                    if (!std.mem.eql(u8, opened.active_path, "examples/نص.zig") or opened.status == null or !std.mem.eql(u8, opened.status.?.encoding, "UTF-8"))
                        return error.SmokeExplorerDidNotOpenDocument;
                    _ = c.SDL_SetWindowSize(window, 680, 450);
                    openEditorFind();
                },
                3 => {
                    const win = dvui.currentWindow();
                    const find_id = find_field orelse return error.SmokeFindUnavailable;
                    if (dvui.focusedWidgetId() != find_id) return error.SmokeFindDidNotFocus;
                    _ = try win.addEventText(.{ .text = "مرحبا", .target_id = find_id });
                },
                4 => {
                    const cursor_now = Host.cursor() orelse return error.SmokeMissingDocument;
                    if (cursor_now.line != 0 or cursor_now.caret -| cursor_now.anchor != "مرحبا".len)
                        return error.SmokeFindDidNotSelectArabic;
                    _ = try dvui.currentWindow().addEventKey(.{ .code = .enter, .action = .down, .mod = .none });
                },
                5 => {
                    const cursor_now = Host.cursor() orelse return error.SmokeMissingDocument;
                    if (cursor_now.line != 1 or cursor_now.caret -| cursor_now.anchor != "مرحبا".len)
                        return error.SmokeFindDidNotAdvance;
                    closeEditorFind();
                    try Host.smokeWordWrap(true);
                    showPanel(.problems);
                },
                6 => {
                    const current = Host.cursor() orelse return error.SmokeMissingDocument;
                    const view = Host.viewportSource(current.id) orelse return error.SmokeMissingDocument;
                    try editor.checkWrappedFixture(view, 2);
                    try Host.smokeWordWrap(false);
                },
                7 => {
                    try smokeClick(smoke_problem_field_rect);
                },
                8 => {
                    if (smoke_problem_field == null or dvui.focusedWidgetId() != smoke_problem_field)
                        return error.SmokeProblemsFilterDidNotFocus;
                    _ = try dvui.currentWindow().addEventText(.{ .text = "نص" });
                },
                9 => {
                    if (!std.mem.eql(u8, std.mem.sliceTo(&problem_query, 0), "نص")) return error.SmokeProblemsFilterDidNotAcceptArabic;
                    const filtered = Host.problems(dvui.currentWindow().arena(), .{ .query = std.mem.sliceTo(&problem_query, 0) }, null);
                    if (filtered.rows.len != 1 or !std.mem.eql(u8, filtered.rows[0].diagnostic.path, "examples/نص.zig"))
                        return error.SmokeProblemsDidNotFilterArabic;
                    try smokeClick(smoke_error_control_rect);
                },
                10 => {
                    if (problem_severities.contains(.err) or !problem_severities.contains(.information))
                        return error.SmokeProblemsSeverityDidNotToggle;
                    if (!Host.goToLine(1)) return error.SmokeMissingDocument;
                    Host.commitText("// toolbar save\n");
                },
                11 => {
                    const model = Host.model(dvui.currentWindow().arena());
                    if (model.status == null or !model.status.?.dirty) return error.SmokeEditorDidNotBecomeDirty;
                    try smokeClick(smoke_save_control_rect);
                },
                12 => {
                    const saved = Host.model(dvui.currentWindow().arena());
                    if (saved.status == null or saved.status.?.dirty) return error.SmokeToolbarSaveFailed;
                    const opened = Host.cursor() orelse return error.SmokeMissingDocument;
                    Host.request(.{ .document = opened.id });
                    if (Host.hasPrompt()) return error.SmokeCleanClosePrompted;
                    const select_all = Host.paletteEntries(dvui.currentWindow().arena(), "Select All");
                    if (select_all.len != 1 or Host.paletteRun(select_all[0].command.registration) != null)
                        return error.SmokePaletteDispatchFailed;
                    const model = Host.model(dvui.currentWindow().arena());
                    if (model.status.?.selected_bytes == 0) return error.SmokeStatusDidNotObserveSelection;
                    Host.request(.{ .document = model.active orelse return error.SmokeMissingDocument });
                },
                13 => {
                    if (!Host.hasPrompt() or hidden) return error.SmokeDirtyCloseDidNotPrompt;
                    Host.confirm(.cancel);
                },
                14 => {
                    if (Host.hasPrompt() or hidden or Host.stopped()) return error.SmokeCancelDidNotKeepWindow;
                    Host.request(.close);
                    Host.confirm(.save);
                },
                15 => {
                    if (!hidden) return error.SmokeCloseDidNotHide;
                    activation = true;
                },
                16 => {
                    if (hidden) return error.SmokeActivationDidNotReopen;
                    Host.request(.quit);
                    if (!Host.stopped()) return error.SmokeQuitDidNotStop;
                    std.debug.print("Zigide shell smoke passed\n", .{});
                },
                else => unreachable,
            }
        }

        fn smokeClick(rect: dvui.Rect.Physical) !void {
            if (rect.w <= 0 or rect.h <= 0) return error.SmokeControlNotVisible;
            const win = dvui.currentWindow();
            _ = try win.addEventMouseMotion(.{ .pt = rect.center() });
            _ = try win.addEventMouseButton(.left, .press);
            _ = try win.addEventMouseButton(.left, .release);
        }

        fn readDialog() void {
            var selection: Selection = undefined;
            const io = dvui.App.main_init.?.io;
            dialog.mutex.lockUncancelable(io);
            const ready = dialog.ready;
            if (ready) {
                selection = dialog.result;
                dialog.ready = false;
                dialog.pending = false;
            }
            dialog.mutex.unlock(io);
            if (!ready or hidden or Host.stopped() or previous_choice_prompt or selection.generation != view_generation) return;
            if (selection.failed) return Host.dialogFailed();
            if (selection.size > 0) Host.open(selection.kind, selection.path[0..selection.size]);
        }

        fn pick(kind: Pick, window: *c.SDL_Window) void {
            const io = dvui.App.main_init.?.io;
            dialog.mutex.lockUncancelable(io);
            const pending = dialog.pending;
            if (!pending) {
                dialog.pending = true;
                dialog.result = .{ .kind = kind, .generation = view_generation };
            }
            dialog.mutex.unlock(io);
            if (pending) return;
            switch (kind) {
                .folder => c.SDL_ShowOpenFolderDialog(selected, null, window, null, false),
                .file, .zig, .zls => c.SDL_ShowOpenFileDialog(selected, null, window, null, 0, null, false),
            }
        }

        fn selected(_: ?*anyopaque, files: [*c]const [*c]const u8, _: c_int) callconv(.c) void {
            const io = dvui.App.main_init.?.io;
            dialog.mutex.lockUncancelable(io);
            defer dialog.mutex.unlock(io);
            const selection = &dialog.result;
            selection.failed = files == null;
            if (files != null and files[0] != null) {
                const length = std.mem.indexOfSentinel(u8, 0, @as([*:0]const u8, @ptrCast(files[0])));
                selection.failed = length > selection.path.len;
                if (!selection.failed) {
                    selection.size = length;
                    @memcpy(selection.path[0..length], files[0][0..length]);
                }
            }
            dialog.ready = true;
        }

        fn draw(model: Model, window: *c.SDL_Window) !void {
            const system_dark = (dvui.currentWindow().backend.preferredColorScheme() orelse .dark) == .dark;
            const requested_appearance = (appearance_preview orelse appearance).palette(system_dark);
            if (requested_appearance != displayed_appearance) {
                displayed_appearance = requested_appearance;
                theme.apply(displayed_appearance);
                if (cocoa_window) |native| zigide_set_window_appearance(native, displayed_appearance.dark());
            }
            file_icons = .{ .colorful = model.file_icon_theme == .colorful, .dark = displayed_appearance.dark() };
            const viewport = dvui.windowRect();
            const layout = ui.Layout.computeWorkbench(viewport.w, viewport.h, .{
                .explorer_visible = focus.explorer_visible,
                .panel_visible = focus.panel_visible,
                .sidebar_width = pane_sizes.get(.sidebar),
                .panel_height = pane_sizes.get(.panel),
                .inspector_width = pane_sizes.get(.inspector),
                .panel_maximized = panel_maximized,
                .inspector_visible = focus.inspector_visible,
            });
            const extension_prompt = model.extension_consent != null or model.extension_tasks.len != 0;
            const prompted = model.prompt or model.recovery_prompt != null or model.build_approval != null or extension_prompt;
            const active_changed = model.active != observed_active;
            observed_active = model.active;
            if (active_changed) {
                if (model.active != null) editor_page = .document;
                @memset(&outline_query, 0);
                outline_folded = .initEmpty();
                find_cursor = null;
                if (model.active == null) find_open = false;
                reveal_crumb = null;
            }
            if (active_changed or (previous_choice_prompt and !prompted)) {
                focus.region = if (inspectorDrawerOpen()) .inspector else .editor;
                move_focus = true;
            }
            previous_choice_prompt = prompted;
            anchors = .initFill(null);
            const drawer = layout.inspector != null and viewport.w < ui.inspector_breakpoint;
            // Dividers take pointer events before the panes they overlap.
            var lit: std.EnumSet(ui.Pane) = .initEmpty();
            if (layout.explorer.w > 0) {
                const edge = layout.explorer.x + layout.explorer.w - 1;
                if (splitter(@src(), .sidebar, .{ .x = edge, .y = layout.explorer.y, .w = 1, .h = layout.explorer.h }, 1)) lit.insert(.sidebar);
            }
            if (layout.panel) |rect| if (!panel_maximized) {
                if (splitter(@src(), .panel, .{ .x = rect.x, .y = rect.y, .w = rect.w, .h = 1 }, 3)) lit.insert(.panel);
            };
            if (layout.inspector) |rect| if (!drawer) {
                if (splitter(@src(), .inspector, .{ .x = rect.x, .y = rect.y, .w = 1, .h = rect.h }, 5)) lit.insert(.inspector);
            };
            drawTitle(model, window, layout.title);
            drawActivityRail(layout.rail);
            if (layout.explorer.w > 0) switch (sidebar) {
                .explorer => drawExplorer(model, window, layout.explorer),
                .search => drawSearchSidebar(model, layout.explorer),
                .extensions => drawExtensions(layout.explorer),
            };
            try drawEditor(model, window, layout.editor, !prompted and !palette_open and !new_file_open and appearance_preview == null and !drawer);
            if (layout.panel) |rect| drawPanel(model, rect, !prompted and !palette_open and !new_file_open and appearance_preview == null);
            drawStatus(model, layout.status);
            if (layout.inspector) |rect| drawInspector(model, rect, drawer);
            var lines = lit.iterator();
            while (lines.next()) |pane| {
                const line: ui.Rect = switch (pane) {
                    .sidebar => .{ .x = layout.explorer.x + layout.explorer.w - 1, .y = layout.explorer.y, .w = 1, .h = layout.explorer.h },
                    .panel => .{ .x = layout.panel.?.x, .y = layout.panel.?.y, .w = layout.panel.?.w, .h = 1 },
                    .inspector => .{ .x = layout.inspector.?.x, .y = layout.inspector.?.y, .w = 1, .h = layout.inspector.?.h },
                };
                dvui.parentGet().screenRectScale(dvuiRect(line)).r.fill(.square, .{ .color = fill(theme.colors.accent) });
            }
            if (model.reload_prompt) {
                drawReloadPrompt();
            } else if (model.prompt) {
                drawPrompt();
            } else if (model.recovery_prompt) |message| {
                drawRecoveryPrompt(message);
            } else if (model.build_approval) |approval| {
                drawBuildApproval(approval, model.workspace_path.?);
            } else if (model.extension_consent) |approval| {
                drawExtensionConsent(approval);
            } else if (model.extension_tasks.len != 0) {
                drawExtensionTasks(model.extension_tasks, model.extension_task_source);
            } else if (new_file_open) {
                drawNewFile(model);
            } else if (palette_open) {
                drawPalette(model);
            } else if (appearance_preview) |preview| {
                drawAppearance(preview, system_dark);
            } else if (move_focus) {
                if (anchors.get(focus.region)) |id| {
                    dvui.focusWidget(id, null, null);
                    move_focus = false;
                }
            } else if (dvui.focusedWidgetId()) |id| {
                for (std.enums.values(ui.Region)) |region| {
                    if (anchors.get(region) == id) focus.region = region;
                }
            }
            close_prompt_visible = model.prompt or model.reload_prompt;
            build_prompt_visible = model.build_approval != null;
            extension_prompt_visible = extension_prompt;
            focus_problem = false;
            if (close_editor) |id| {
                close_editor = null;
                Host.request(.{ .document = id });
            }
            if (refresh_explorer) {
                refresh_explorer = false;
                Host.treeRefresh();
                dvui.refresh(null, @src(), null);
            }
        }

        /// A pane divider: a 1 px line with a 7 px target. Drag it, double-click
        /// it to restore the default size, or focus it and use the arrow keys
        /// (Shift for larger steps). Returns whether to draw it highlighted.
        fn splitter(src: std.builtin.SourceLocation, pane: ui.Pane, line: ui.Rect, tab_index: u16) bool {
            const across = pane == .panel;
            const target: ui.Rect = if (across)
                .{ .x = line.x, .y = line.y - 3, .w = line.w, .h = 7 }
            else
                .{ .x = line.x - 3, .y = line.y, .w = 7, .h = line.h };
            var widget = dvui.overlay(src, .{
                .rect = dvuiRect(target),
                .role = .splitter,
                .label = .{ .text = switch (pane) {
                    .sidebar => "Resize sidebar",
                    .panel => "Resize panel",
                    .inspector => "Resize inspector",
                } },
            });
            defer widget.deinit();
            const wd = widget.data();
            const rs = wd.borderRectScale();
            if (pane == .sidebar) smoke_sidebar_splitter = rs.r;
            dvui.tabIndexSet(wd.id, tab_index, rs.r);
            var hovered = false;
            for (dvui.events()) |*event| {
                // DVUI routes events to a capture only if they were queued after it,
                // so a fast drag can deliver its motion and release in the press's frame.
                const held = dvui.captured(wd.id) and event.evt == .mouse and !event.handled;
                if (!held and !dvui.eventMatch(event, .{ .id = wd.id, .r = rs.r })) continue;
                switch (event.evt) {
                    .mouse => |mouse| switch (mouse.action) {
                        .position => {
                            // Claim the position so the pane underneath keeps its own cursor.
                            event.handle(@src(), wd);
                            dvui.cursorSet(if (across) .arrow_n_s else .arrow_w_e);
                            hovered = true;
                        },
                        .focus => {
                            event.handle(@src(), wd);
                            dvui.focusWidget(wd.id, null, event.num);
                        },
                        .press => if (mouse.button == .left) {
                            event.handle(@src(), wd);
                            const now = dvui.frameTimeNS();
                            if (splitter_press.pane == pane and now - splitter_press.time < double_click_ns) {
                                splitter_press = .{};
                                resizePane(pane, pane.default());
                            } else {
                                splitter_press = .{ .pane = pane, .time = now };
                                splitter_drag = .{ .start = pane_sizes.get(pane), .origin = mouse.p };
                                dvui.captureMouse(wd, event.num);
                            }
                        },
                        .motion => if (dvui.captured(wd.id)) {
                            event.handle(@src(), wd);
                            const moved = if (across) mouse.p.y - splitter_drag.origin.y else mouse.p.x - splitter_drag.origin.x;
                            resizePane(pane, pane.dragged(splitter_drag.start, moved / rs.s));
                        },
                        .release => if (mouse.button == .left and dvui.captured(wd.id)) {
                            event.handle(@src(), wd);
                            dvui.captureMouse(null, event.num);
                        },
                        else => {},
                    },
                    .key => |key| if (key.action != .up and dvui.focusedWidgetId() == wd.id) {
                        const direction: f32 = switch (key.code) {
                            .left, .up => -1,
                            .right, .down => 1,
                            else => continue,
                        };
                        if (across != (key.code == .up or key.code == .down)) continue;
                        event.handle(@src(), wd);
                        resizePane(pane, pane.dragged(pane_sizes.get(pane), direction * @as(f32, if (key.mod.shift()) 40 else 10)));
                    },
                    else => {},
                }
            }
            return hovered or dvui.captured(wd.id) or dvui.focusedWidgetId() == wd.id;
        }

        fn resizePane(pane: ui.Pane, size: f32) void {
            if (pane_sizes.get(pane) == size) return;
            pane_sizes.set(pane, size);
            dvui.refresh(null, @src(), null);
        }

        fn drawTitle(model: Model, window: *c.SDL_Window, rect: ui.Rect) void {
            const inset = if (cocoa_window) |native|
                zigide_titlebar_inset(native) * c.SDL_GetWindowPixelDensity(window) / dvui.currentWindow().natural_scale
            else
                12;
            var bar = dvui.box(@src(), .{ .dir = .horizontal }, .{
                .rect = dvuiRect(rect),
                .background = true,
                .color_fill = fill(theme.colors.chrome),
                .border = .{ .h = 1 },
                .padding = .{ .x = inset, .w = 8 },
                .label = .{ .text = "Workbench toolbar" },
                .role = .group,
            });
            defer bar.deinit();
            drawWorkspaceMenu(model, window, rect.w);

            var command_slot = dvui.box(@src(), .{}, .{
                .expand = .horizontal,
                .gravity_y = 0.5,
                .margin = .{ .w = 12 },
                .min_size_content = .height(30),
            });
            const slot_width = command_slot.data().contentRect().w;
            const command_width = @min(slot_width, 540);

            var command: dvui.ButtonWidget = undefined;
            command.init(@src(), .{}, .{
                .tab_index = 1,
                .rect = .{ .x = (slot_width - command_width) / 2, .w = command_width, .h = 30 },
                .padding = .{ .x = 12, .w = 6 },
                .margin = .{},
                .corners = .all(6),
                .border = .all(1),
                .label = .{ .text = "Quick Open, Command P" },
                .color_border = fill(theme.colors.border),
                .color_fill = fill(theme.colors.editor),
            });
            command.processEvents();
            command.drawBackground();
            var search = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both });
            smallGlyph(@src(), .search, theme.colors.muted, 14);
            dvui.labelNoFmt(@src(), if (command_width < 310) "Search workbench" else "Search files, symbols and commands", .{}, .{
                .margin = .{ .x = 8 },
                .gravity_y = 0.5,
                .font = theme.uiFont(.body, 13),
                .color_text = fill(theme.colors.faint),
                .role = .none,
            });
            _ = dvui.spacer(@src(), .{ .expand = .horizontal });
            if (command_width >= 180) titleKeyHint(@src(), "⌘P", .{ .ink = theme.colors.muted, .background = theme.colors.raised, .border = theme.colors.border });
            search.deinit();
            command.drawFocus();
            const open = command.clicked();
            command.deinit();
            command_slot.deinit();
            if (open) openPalette(.files);

            if (model.workspace != null) {
                var tasks = dvui.box(@src(), .{ .dir = .horizontal }, .{
                    .gravity_y = 0.5,
                    .min_size_content = .height(28),
                    .margin = .{ .w = 10 },
                    .border = .all(1),
                    .corners = .all(6),
                    .background = true,
                    .color_fill = fill(theme.colors.raised),
                });
                defer tasks.deinit();
                compactDropdown(@src(), "Zig task", &.{ "build", "test", "run" }, &selected_task, 1, .task);
                const color = if (model.build_running) theme.colors.error_text else theme.colors.on_accent;
                var run_button: dvui.ButtonWidget = undefined;
                run_button.init(@src(), .{}, .{
                    .tab_index = 1,
                    .gravity_y = 0.5,
                    .min_size_content = .height(28),
                    .padding = .{ .x = 9, .w = 9 },
                    .margin = .{},
                    .border = .{},
                    .corners = .{ .tr = .round(5), .br = .round(5) },
                    .label = .{ .text = if (model.build_running) "Cancel Zig task" else "Run selected Zig task" },
                    .color_fill = fill(if (model.build_running) theme.colors.raised else theme.colors.accent),
                    .color_fill_hover = fill(if (model.build_running) theme.colors.error_fill else theme.colors.accent_hover),
                    .color_text = fill(color),
                });
                run_button.processEvents();
                run_button.drawBackground();
                var face = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both, .role = .none });
                smallGlyph(@src(), if (model.build_running) .stop else .play, color, 13);
                dvui.labelNoFmt(@src(), if (model.build_running) "Stop" else "Run", .{}, .{
                    .gravity_y = 0.5,
                    .padding = .{ .x = 5 },
                    .font = theme.uiFont(.heading, 13),
                    .color_text = fill(color),
                    .role = .none,
                });
                if (!model.build_running and rect.w >= ui.run_hint_breakpoint) {
                    // The prototype tints the hint with white so it reads on every accent.
                    titleKeyHint(@src(), ui.task_chords.get(@enumFromInt(selected_task)).keys, .{
                        .ink = color,
                        .background = .{ .r = 255, .g = 255, .b = 255, .a = 41 },
                        .border = .{ .r = 255, .g = 255, .b = 255, .a = 89 },
                    });
                }
                face.deinit();
                run_button.drawFocus();
                const clicked = run_button.clicked();
                run_button.deinit();
                if (clicked) {
                    if (model.build_running) Host.cancelBuild() else runTask(@enumFromInt(selected_task));
                }
            }
            if (chromeIcon(@src(), if (focus.explorer_visible) "Hide Primary Sidebar" else "Show Primary Sidebar", .sidebar, 1)) {
                focus.toggleExplorer();
                move_focus = true;
                dvui.refresh(null, @src(), null);
            }
            if (chromeIcon(@src(), if (focus.panel_visible) "Hide Bottom Panel" else "Show Bottom Panel", .panel, 1)) togglePanel();
            if (chromeIcon(@src(), if (focus.inspector_visible) "Hide Inspector" else "Show Inspector", .inspector, 1)) toggleInspector();
            if (chromeIcon(@src(), format("Choose Color Theme, {s}", .{displayed_appearance.name()}), .appearance, 1)) openAppearance();
        }

        fn drawWorkspaceMenu(model: Model, window: *c.SDL_Window, width: f32) void {
            var menu = dvui.menu(@src(), .horizontal, .{ .gravity_y = 0.5, .margin = .{ .w = 12 } });
            defer menu.deinit();
            var trigger = dvui.menuItem(@src(), .{ .submenu = true }, .{
                .tab_index = 1,
                .min_size_content = .height(30),
                .padding = .{ .x = 4, .w = 8 },
                .corners = .all(6),
                .label = .{ .text = if (model.workspace) |name| format("Workspace menu, {s}", .{name}) else "Workspace menu" },
            });
            const anchor = trigger.activeRect();
            var identity = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_y = 0.5, .role = .none });
            brandMark(@src(), 24, 17);
            shapedLabel(@src(), short(model.workspace orelse "Zigide", if (width < 800) 12 else 20), .{
                .gravity_y = 0.5,
                .padding = .{ .x = 8, .w = 8 },
                .font = theme.uiFont(.heading, 13),
                .role = .none,
            });
            smallGlyph(@src(), .down, theme.colors.faint, 12);
            identity.deinit();
            trigger.deinit();

            if (anchor) |rect| {
                var popup = dvui.floatingMenu(@src(), .{ .from = rect }, .{
                    .label = .{ .text = "Workspace" },
                    .min_size_content = .width(180),
                    .color_fill = fill(theme.colors.raised),
                });
                defer popup.deinit();
                if (model.workspace) |name| {
                    shapedLabel(@src(), name, .{
                        .font = theme.uiFont(.heading, 12),
                        .color_text = fill(theme.colors.muted),
                        .padding = .{ .x = 8, .w = 8, .y = 4, .h = 6 },
                    });
                }
                if (dvui.menuItemLabel(@src(), "Open Folder…", .{}, .{ .expand = .horizontal }) != null) {
                    popup.close();
                    pick(.folder, window);
                }
                if (dvui.menuItemLabel(@src(), "Show Welcome", .{}, .{ .expand = .horizontal }) != null) {
                    popup.close();
                    openWelcome();
                }
            }
        }

        fn openWelcome() void {
            welcome_open = true;
            editor_page = .welcome;
            focus.region = .editor;
            move_focus = true;
            dvui.refresh(null, @src(), null);
        }

        fn closeWelcome() void {
            welcome_open = false;
            if (editor_page == .welcome) editor_page = .document;
            move_focus = true;
            dvui.refresh(null, @src(), null);
        }

        fn runTask(task: ui.ZigTask) void {
            viewed_task = task;
            output_choice = 0;
            showPanel(.tasks);
            Host.beginBuild(task);
        }

        fn taskChord(e: dvui.Event.Key) ?ui.ZigTask {
            if (e.mod.alt() or e.mod.control()) return null;
            const key: @FieldType(ui.TaskChord, "key") = switch (e.code) {
                .enter, .kp_enter => .enter,
                .f5 => .f5,
                else => return null,
            };
            // The integrated terminal keeps unmodified keys such as F5.
            if (!e.mod.command() and focus.region == .panel and panel == .terminal) return null;
            return ui.taskForChord(.{ .key = key, .command = e.mod.command(), .shift = e.mod.shift() });
        }

        /// Handles ⌘↵, ⇧⌘↵ and F5 from the prototype's task bindings.
        fn taskShortcut(task: ui.ZigTask) void {
            const model = Host.model(dvui.currentWindow().arena());
            if (model.workspace == null) return;
            // Like the prototype, a task shortcut stops the running task instead of queueing another.
            if (model.build_running) Host.cancelBuild() else runTask(task);
        }

        fn togglePanel() void {
            focus.togglePanel();
            if (!focus.panel_visible) panel_maximized = false;
            if (focus.region == .editor) move_focus = true;
            dvui.refresh(null, @src(), null);
        }

        fn toggleInspector() void {
            focus.toggleInspector();
            if (!focus.inspector_visible) dvui.focusSubwindow(dvui.currentWindow().data().id, null);
            move_focus = true;
            dvui.refresh(null, @src(), null);
        }

        fn inspectorDrawerOpen() bool {
            return focus.inspector_visible and dvui.windowRect().w < ui.inspector_breakpoint;
        }

        fn showSidebar(target: Sidebar, toggle: bool) void {
            if (toggle and focus.explorer_visible and sidebar == target) {
                focus.toggleExplorer();
            } else {
                sidebar = target;
                focus.explorer_visible = true;
                focus.region = .explorer;
                focus_search = target == .search;
            }
            move_focus = true;
            dvui.refresh(null, @src(), null);
        }

        fn drawActivityRail(rect: ui.Rect) void {
            var rail = regionBox(@src(), "Workbench views", rect, theme.colors.chrome, .{ .y = 6, .h = 6 }, .{ .w = 1 });
            defer rail.deinit();
            if (railButton(@src(), "Explorer", .explorer, focus.explorer_visible and sidebar == .explorer)) showSidebar(.explorer, true);
            if (railButton(@src(), "Search Workspace", .search, focus.explorer_visible and sidebar == .search)) showSidebar(.search, true);
            if (railButton(@src(), "Extensions", .extensions, focus.explorer_visible and sidebar == .extensions)) showSidebar(.extensions, true);
            _ = dvui.spacer(@src(), .{ .expand = .vertical });
            if (railButton(@src(), "Welcome and walkthrough", .book, editor_page == .welcome)) openWelcome();
            if (railButton(@src(), "Open Settings", .settings, settings_open)) openSettings();
        }

        fn sidebarTitle(comptime src: std.builtin.SourceLocation, title: []const u8) *dvui.BoxWidget {
            const bar = dvui.box(src, .{ .dir = .horizontal }, .{
                .expand = .horizontal,
                .padding = .{ .x = 16, .w = 8 },
                .min_size_content = .height(36),
            });
            trackedLabel(@src(), title, 0.08, .{
                .gravity_y = 0.5,
                .padding = .{},
                .font = theme.uiFont(.heading, 11),
                .color_text = fill(theme.colors.muted),
            });
            _ = dvui.spacer(@src(), .{ .expand = .horizontal });
            return bar;
        }

        fn drawExplorer(model: Model, window: *c.SDL_Window, rect: ui.Rect) void {
            const reveal = advanceBreadcrumbReveal(model);
            var box = regionBox(@src(), "Explorer", rect, theme.colors.sidebar, .{}, .{ .w = 1 });
            defer box.deinit();
            {
                var bar = sidebarTitle(@src(), "EXPLORER");
                defer bar.deinit();
                var first: dvui.WidgetData = undefined;
                if (model.workspace == null) {
                    if (workbenchIcon(@src(), "Open Folder…", .folder_open, 1, theme.colors.sidebar, &first)) pick(.folder, window);
                } else {
                    if (sidebarIcon(@src(), "New file", .plus, &first)) openNewFile(model);
                    if (sidebarIcon(@src(), "Collapse folders", .collapse, null)) {
                        Host.treeCollapse();
                        reveal_crumb = null;
                        dvui.refresh(null, @src(), null);
                    }
                    if (sidebarIcon(@src(), "Refresh Explorer", .refresh, null)) refresh_explorer = true;
                }
                anchors.set(.explorer, first.id);
            }
            var scroll = theme.overlayScroll(@src(), .{}, .{ .expand = .both, .color_fill = fill(theme.colors.sidebar) });
            defer scroll.deinit();
            if (model.files.len != 0) drawOpenEditors(model);
            if (model.tree.len != 0) {
                if (model.workspace) |name| sectionLabel(@src(), tryUpper(short(name, 24)));
                for (model.tree) |row| {
                    if (!row.root) {
                        const depth = @min(row.depth, 7);
                        if (row.kind == .blocked) {
                            explorerLabel(@src(), format("{s} (blocked)", .{short(row.name, 27)}), depth, row.identity);
                        } else {
                            var row_data: dvui.WidgetData = undefined;
                            if (fileRow(@src(), row.identity, row.name, row.path, .{
                                .depth = depth,
                                .folder = row.kind == .folder,
                                .expanded = row.expanded,
                                .selected = std.mem.eql(u8, model.active_path, row.path),
                                .data_out = &row_data,
                            })) {
                                if (row.kind == .folder) {
                                    Host.treeToggle(row.id);
                                } else {
                                    Host.treeOpen(row.id);
                                    editor_page = .document;
                                    focus.region = .editor;
                                    move_focus = true;
                                }
                                dvui.refresh(null, @src(), null);
                            }
                            if (Host.smoke() and std.mem.eql(u8, row.path, "examples/نص.zig"))
                                smoke_arabic_file_rect = row_data.borderRectScale().r;
                            if (reveal == row.id) {
                                anchors.set(.explorer, row_data.id);
                                focus.region = .explorer;
                                move_focus = true;
                                dvui.scrollTo(.{ .screen_rect = row_data.borderRectScale().r });
                            }
                        }
                    }
                    if (row.expanded) {
                        const depth = if (row.root) 0 else @min(row.depth + 1, 7);
                        switch (row.state) {
                            .loading => explorerLabel(@src(), "Loading…", depth, row.identity),
                            .ready => if (row.empty) explorerLabel(@src(), "Empty folder", depth, row.identity),
                            .failed => explorerLabel(@src(), "Unable to read folder", depth, row.identity),
                            .limited => explorerLabel(@src(), "Workspace display limit reached", depth, row.identity),
                            .idle => {},
                        }
                    }
                }
            }
        }

        fn drawOpenEditors(model: Model) void {
            var section: dvui.ButtonWidget = undefined;
            section.init(@src(), .{}, .{
                .expand = .horizontal,
                .tab_index = 1,
                .label = .{ .text = if (open_editors_collapsed) "Expand Open Editors" else "Collapse Open Editors" },
                .min_size_content = .height(26),
                .margin = .{},
                .padding = .{ .x = 6, .w = 8 },
                .corners = .square,
                .border = .{},
                .color_fill = fill(theme.colors.sidebar),
                .color_fill_hover = fill(theme.colors.hover),
            });
            section.processEvents();
            section.drawBackground();
            var header = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both, .role = .none });
            smallGlyph(@src(), if (open_editors_collapsed) .right else .down, theme.colors.muted, 12);
            trackedLabel(@src(), "OPEN EDITORS", 0.06, .{
                .font = theme.uiFont(.heading, 11),
                .color_text = fill(theme.colors.muted),
                .gravity_y = 0.5,
                .padding = .{ .x = 4, .w = 6 },
                .role = .none,
            });
            dvui.labelNoFmt(@src(), format("{d}", .{model.files.len}), .{}, .{
                .font = theme.uiFont(.body, 11),
                .color_text = fill(theme.colors.faint),
                .gravity_y = 0.5,
                .padding = .{},
                .role = .none,
            });
            header.deinit();
            section.drawFocus();
            if (section.clicked()) {
                open_editors_collapsed = !open_editors_collapsed;
                dvui.refresh(null, @src(), null);
            }
            section.deinit();

            if (open_editors_collapsed) return;
            for (model.files) |doc| {
                const parent = if (!std.fs.path.isAbsolute(doc.path)) std.fs.path.dirname(doc.path) orelse "" else "";
                const current = editor_page == .document and model.active == doc.id;
                var line = dvui.box(@src(), .{ .dir = .horizontal }, .{
                    .id_extra = @intCast(doc.id),
                    .expand = .horizontal,
                    .min_size_content = .height(theme.tree_row_height),
                    .padding = .{ .w = 4 },
                    .background = true,
                    .color_fill = fill(if (current) theme.colors.hover else theme.colors.sidebar),
                });
                defer line.deinit();
                if (fileRow(@src(), @intCast(doc.id), doc.name, doc.path, .{
                    .detail = parent,
                    .dirty = doc.dirty,
                    .selected = current,
                    .open_editor = true,
                })) {
                    Host.activate(doc.id);
                    editor_page = .document;
                    focus.region = .editor;
                    move_focus = true;
                }
                const close_label = format("Close {s} in Open Editors", .{doc.name});
                if (openEditorClose(@src(), close_label, line.data().borderRectScale().r, doc.dirty, current)) close_editor = doc.id;
            }
            _ = dvui.spacer(@src(), .{ .min_size_content = .height(8) });
        }

        fn openNewFile(model: Model) void {
            if (model.workspace == null) return;
            new_file_open = true;
            new_file_focus = true;
            new_file_workspace = model.workspace_generation;
            new_file_error = null;
            @memset(&new_file_name, 0);
            dvui.refresh(null, @src(), null);
        }

        fn closeNewFile() void {
            new_file_open = false;
            dvui.focusSubwindow(dvui.currentWindow().data().id, null);
            move_focus = true;
            dvui.refresh(null, @src(), null);
        }

        fn drawNewFile(model: Model) void {
            if (model.workspace == null or new_file_workspace != model.workspace_generation) return closeNewFile();
            const parent = if (std.fs.path.isAbsolute(model.active_path)) "" else std.fs.path.dirname(model.active_path) orelse "";
            var modal = dvui.floatingWindow(@src(), .{ .modal = true, .stay_above_parent_window = true }, .{
                .min_size_content = .{ .w = 330, .h = 112 },
                .label = .{ .text = "New file" },
            });
            defer modal.deinit();
            heading("New file");
            shapedLabel(@src(), if (parent.len == 0) model.workspace.? else parent, .{ .color_text = fill(theme.colors.muted) });
            var name = dvui.textEntry(@src(), .{ .text = .{ .buffer = &new_file_name }, .placeholder = "File name" }, .{
                .expand = .horizontal,
                .tab_index = 1,
                .label = .{ .text = "File name" },
            });
            drawShapedQuery(name);
            if (new_file_focus) {
                dvui.focusSubwindow(modal.data().id, null);
                dvui.focusWidget(name.data().id, modal.data().id, null);
                new_file_focus = false;
            }
            const entered = name.enter_pressed;
            const filename = name.textGet();
            name.deinit();
            if (new_file_error) |message| statusLabel(@src(), message);
            var actions = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
            defer actions.deinit();
            _ = dvui.spacer(@src(), .{ .expand = .horizontal });
            if (dvui.button(@src(), "Cancel", .{}, .{ .tab_index = 2 })) {
                closeNewFile();
            } else if (dvui.button(@src(), "Create File", .{}, .{ .tab_index = 2 }) or entered) {
                new_file_error = Host.treeCreate(parent, filename);
                if (new_file_error == null) {
                    editor_page = .document;
                    refresh_explorer = true;
                    focus.region = .editor;
                    closeNewFile();
                } else {
                    new_file_focus = true;
                    dvui.refresh(null, @src(), null);
                }
            }
        }

        fn drawWelcome(model: Model, window: *c.SDL_Window, width: f32) void {
            if (welcome_workspace != model.workspace_generation) {
                welcome_workspace = model.workspace_generation;
                walkthrough_step = 0;
            }
            var scroll = theme.overlayScroll(@src(), .{}, .{
                .expand = .both,
                .background = true,
                .color_fill = fill(theme.colors.editor),
                .corners = .square,
            });
            defer scroll.deinit();
            const page_width = @min(width, 1040);
            const wide = page_width >= 620;
            const inset = (width - page_width) / 2 + if (wide) @as(f32, 32) else 16;
            var content = dvui.box(@src(), .{}, .{
                .expand = .horizontal,
                .padding = .{ .x = inset, .w = inset, .y = if (wide) 32 else 16, .h = 64 },
                .label = .{ .text = "Welcome" },
                .role = .group,
            });
            defer content.deinit();
            var hero = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .padding = .{ .h = 24 } });
            brandMark(@src(), 56, 34);
            var title = dvui.box(@src(), .{}, .{ .padding = .{ .x = 16 }, .gravity_y = 0.5 });
            dvui.labelNoFmt(@src(), "Zigide", .{}, .{ .font = theme.uiFont(.heading, 30), .padding = .{} });
            dvui.labelNoFmt(@src(), "A small, local-first IDE for Zig, written in Zig.", .{}, .{
                .font = theme.uiFont(.body, 15),
                .color_text = fill(theme.colors.muted),
                .padding = .{ .y = 4 },
            });
            title.deinit();
            hero.deinit();
            var columns = dvui.box(@src(), .{ .dir = if (wide) .horizontal else .vertical }, .{ .expand = .horizontal });
            defer columns.deinit();
            {
                var start = dvui.box(@src(), .{}, .{
                    .expand = if (wide) .none else .horizontal,
                    .min_size_content = if (wide) .width(@min(320, (page_width - 96) * 0.48)) else .{},
                    .margin = if (wide) .{ .w = 32 } else .{ .h = 16 },
                });
                defer start.deinit();
                welcomeSection(@src(), "START");
                var first: dvui.WidgetData = undefined;
                if (welcomeLink(@src(), "Open Folder…", .folder_open, "", &first)) pick(.folder, window);
                anchors.set(.editor, first.id);
                var toolchain_link: dvui.WidgetData = undefined;
                if (welcomeLink(@src(), "Set Up Zig and ZLS", .settings, "", &toolchain_link)) openToolchainSettings();
                if (Host.smoke()) smoke_toolchain_link = toolchain_link.borderRectScale().r;
                if (model.workspace != null) {
                    if (welcomeLink(@src(), "New File…", .plus, "", null)) openNewFile(model);
                    if (welcomeLink(@src(), "Go to File…", .document, "⌘P", null)) openPalette(.files);
                }
                if (welcomeLink(@src(), "Show All Commands", .command, "⇧⌘P", null)) openPalette(.commands);
                if (welcomeLink(@src(), "Keyboard Shortcuts", .keyboard, "", null)) openShortcuts();
                if (model.workspace) |name| {
                    welcomeSection(@src(), "RECENT");
                    if (welcomeLink(@src(), name, .folder, "Current", null)) showSidebar(.explorer, false);
                }
                welcomeSection(@src(), "APPEARANCE");
                drawWelcomeThemes();
                drawWelcomeFileIcons(model.file_icon_theme);
            }
            drawWalkthrough(model);
        }

        fn drawWelcomeThemes() void {
            const choices = [_][2]theme.Choice{ .{ .daylight, .paper }, .{ .ember, .midnight } };
            for (choices, 0..) |pair, index| {
                var row = dvui.box(@src(), .{ .dir = .horizontal, .equal_space = true }, .{
                    .id_extra = index,
                    .expand = .horizontal,
                    .margin = .{ .h = 4 },
                });
                defer row.deinit();
                for (pair) |choice| {
                    const colors = theme.palettes.get(choice.palette(false));
                    var card: dvui.ButtonWidget = undefined;
                    card.init(@src(), .{}, .{
                        .id_extra = @intFromEnum(choice),
                        .tab_index = 2,
                        .expand = .horizontal,
                        .label = .{ .text = choice.name() },
                        .margin = .{ .w = 4 },
                        .padding = .all(6),
                        .corners = .all(8),
                        .border = .all(1),
                        .color_border = fill(if (appearance == choice) theme.colors.accent else theme.colors.border),
                        .color_fill = fill(theme.colors.chrome),
                        .color_fill_hover = fill(theme.colors.hover),
                    });
                    defer card.deinit();
                    card.processEvents();
                    card.drawBackground();
                    if (card.data().accesskit_node()) |node| dvui.AccessKit.nodeSetSelected(node, appearance == choice);
                    var content = dvui.box(@src(), .{}, .{ .expand = .horizontal, .role = .none });
                    var mock = dvui.overlay(@src(), .{
                        .min_size_content = .height(52),
                        .expand = .horizontal,
                        .role = .none,
                    });
                    const view = mock.data().contentRectScale();
                    view.r.fill(.round(4 * view.s), .{ .color = fill(colors.editor) });
                    const top = 8 * view.s;
                    const rail = @min(view.r.w, 18 * view.s);
                    dvui.Rect.Physical.fill(.{ .x = view.r.x, .y = view.r.y, .w = view.r.w, .h = top }, .square, .{ .color = fill(colors.chrome) });
                    dvui.Rect.Physical.fill(.{ .x = view.r.x, .y = view.r.y + top, .w = rail, .h = @max(0, view.r.h - top) }, .square, .{ .color = fill(colors.sidebar) });
                    const code_width = @max(0, view.r.w - rail - 12 * view.s);
                    for ([_]dvui.Color{ colors.code_keyword, colors.info, colors.code_string }, [_]f32{ 0.70, 0.40, 0.58 }, 0..) |color, fraction, line| {
                        dvui.Rect.Physical.fill(.{
                            .x = view.r.x + rail + 6 * view.s,
                            .y = view.r.y + (18 + @as(f32, @floatFromInt(line)) * 8) * view.s,
                            .w = fraction * code_width,
                            .h = 3 * view.s,
                        }, .round(view.s), .{ .color = fill(color) });
                    }
                    mock.deinit();
                    var name_row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .padding = .{ .y = 5 }, .role = .none });
                    dvui.labelNoFmt(@src(), choice.name(), .{}, .{
                        .font = theme.uiFont(.heading, 12),
                        .padding = .{},
                        .role = .none,
                    });
                    _ = dvui.spacer(@src(), .{ .expand = .horizontal });
                    dvui.labelNoFmt(@src(), if (choice.palette(false).dark()) "Dark" else "Light", .{}, .{
                        .font = theme.uiFont(.body, 11),
                        .color_text = fill(theme.colors.muted),
                        .padding = .{},
                        .role = .none,
                    });
                    name_row.deinit();
                    content.deinit();
                    card.drawFocus();
                    if (card.clicked()) {
                        appearance = choice;
                        dvui.refresh(null, @src(), null);
                    }
                }
            }
            var follow_system = appearance == .system;
            if (dvui.checkbox(@src(), &follow_system, "Match system", .{ .tab_index = 2 })) {
                appearance = if (follow_system) .system else if (displayed_appearance.dark()) .ember else .daylight;
                dvui.refresh(null, @src(), null);
            }
        }

        fn drawWelcomeFileIcons(current: settings.FileIconTheme) void {
            var controls = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .padding = .{ .y = 4 } });
            statusLabel(@src(), "File icons");
            _ = dvui.spacer(@src(), .{ .expand = .horizontal });
            for (std.enums.values(settings.FileIconTheme)) |choice| {
                var data: dvui.WidgetData = undefined;
                if (dvui.button(@src(), iconThemeName(choice), .{}, .{
                    .id_extra = @intFromEnum(choice),
                    .label = .{ .text = format("{s} file icons", .{iconThemeName(choice)}) },
                    .tab_index = 2,
                    .gravity_y = 0.5,
                    .data_out = &data,
                    .font = theme.uiFont(.body, 12),
                    .color_fill = fill(if (current == choice) theme.colors.accent_soft else theme.colors.chrome),
                }) and current != choice) {
                    welcome_icons_error = Host.writeSetting(.user, .file_icon_theme, .{ .file_icon_theme = choice });
                    dvui.refresh(null, @src(), null);
                }
                if (data.accesskit_node()) |node| dvui.AccessKit.nodeSetSelected(node, current == choice);
            }
            controls.deinit();
            if (welcome_icons_error) |message| statusLabel(@src(), message);
        }

        fn drawWalkthrough(model: Model) void {
            const steps: std.EnumArray(WalkthroughStep, struct { title: []const u8, detail: []const u8 }) = .init(.{
                .build = .{ .title = "Run a build", .detail = "Press Run or use the build shortcut." },
                .problems = .{ .title = "Open the error", .detail = "Open a diagnostic from Problems." },
                .fix = .{ .title = "Fix the error", .detail = "Edit the source at the diagnostic and save." },
                .rebuild = .{ .title = "Build again", .detail = "A clean build clears the build diagnostics." },
                .definition = .{ .title = "Go to a definition", .detail = "With ZLS running, place the cursor on a symbol." },
                .references = .{ .title = "Find all references", .detail = "Locations appear in the References panel." },
                .search = .{ .title = "Search Arabic text", .detail = "Find اختبار العرض in the Arabic sample." },
                .settings = .{ .title = "Change a setting", .detail = "Try a different editor font size." },
            });
            var card = dvui.box(@src(), .{}, .{
                .expand = .horizontal,
                .padding = .{ .x = 16, .w = 16, .y = 14, .h = 16 },
                .border = .all(1),
                .corners = .all(14),
                .background = true,
                .color_fill = fill(theme.colors.raised),
                .label = .{ .text = "Try the Zig work loop" },
                .role = .group,
            });
            defer card.deinit();
            var head = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .padding = .{ .h = 8 } });
            dvui.labelNoFmt(@src(), "Try the Zig work loop", .{}, .{ .font = theme.uiFont(.heading, 15), .padding = .{} });
            _ = dvui.spacer(@src(), .{ .expand = .horizontal });
            statusLabel(@src(), format("{d} of {d}", .{ walkthrough_step, steps.values.len }));
            head.deinit();
            var progress = dvui.overlay(@src(), .{ .expand = .horizontal, .min_size_content = .height(4), .margin = .{ .h = 10 }, .role = .none });
            const bounds = progress.data().contentRectScale();
            bounds.r.fill(.round(2 * bounds.s), .{ .color = fill(theme.colors.sunken) });
            var complete = bounds.r;
            complete.w *= @as(f32, @floatFromInt(walkthrough_step)) / @as(f32, @floatFromInt(steps.values.len));
            if (complete.w > 0) complete.fill(.round(2 * bounds.s), .{ .color = fill(theme.colors.accent) });
            progress.deinit();
            for (std.enums.values(WalkthroughStep)) |step| {
                const index = @intFromEnum(step);
                const next = index == walkthrough_step;
                const entry = steps.get(step);
                var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
                    .id_extra = index,
                    .expand = .horizontal,
                    .padding = .all(8),
                    .corners = .all(6),
                    .background = next,
                    .color_fill = fill(theme.colors.accent_soft),
                });
                defer row.deinit();
                var marker = dvui.overlay(@src(), .{
                    .min_size_content = .{ .w = 20, .h = 20 },
                    .gravity_y = 0.5,
                    .border = .all(1),
                    .corners = .all(10),
                    .color_border = fill(if (index < walkthrough_step) theme.colors.success else theme.colors.border_strong),
                    .background = index < walkthrough_step,
                    .color_fill = fill(theme.colors.success),
                    .role = .none,
                });
                marker.drawBackground();
                if (index < walkthrough_step) {
                    const view = marker.data().contentRectScale();
                    icons.draw(.{ .r = view.r.insetAll(3 * view.s), .s = view.s }, .check, fill(theme.colors.editor));
                }
                marker.deinit();
                var detail = dvui.box(@src(), .{}, .{ .expand = .horizontal, .padding = .{ .x = 8, .w = 6 } });
                dvui.labelNoFmt(@src(), entry.title, .{}, .{ .font = theme.uiFont(.heading, 13), .padding = .{} });
                const detail_options: dvui.Options = .{
                    .expand = .horizontal,
                    .font = theme.uiFont(.body, 12),
                    .padding = .{},
                    .background = false,
                    .color_text = fill(theme.colors.muted),
                };
                if (shaping.needsShaping(entry.detail)) {
                    shapedLabel(@src(), entry.detail, detail_options);
                } else {
                    const layout = dvui.textLayout(@src(), .{}, detail_options);
                    layout.addText(entry.detail, detail_options);
                    layout.deinit();
                }
                detail.deinit();
                const enabled = switch (step) {
                    .definition => model.language.can_go_to_definition,
                    .references => model.language.can_find_references,
                    .settings => true,
                    else => model.workspace != null,
                };
                if (next and enabled and statusButton(@src(), "Do it", entry.title, 2, null)) {
                    walkthrough_step += 1;
                    switch (step) {
                        .build, .rebuild => runTask(.build),
                        .problems => {
                            showPanel(.problems);
                            focus_problem = true;
                            move_focus = true;
                        },
                        .fix => {
                            showPanel(.problems);
                            const problems = Host.problems(dvui.currentWindow().arena(), .{}, null);
                            for (problems.rows) |problem| {
                                if (problem.location != .available or !Host.goToProblem(problem.diagnostic)) continue;
                                editor_page = .document;
                                revealFromInspector();
                                break;
                            }
                        },
                        .definition, .references => {
                            editor_page = .document;
                            Host.workAction(if (step == .definition) .definition else .references);
                        },
                        .search => {
                            const query = "اختبار العرض";
                            @memset(&search_query, 0);
                            @memcpy(search_query[0..query.len], query);
                            showSidebar(.search, false);
                            scheduleSearch(query);
                        },
                        .settings => openSettings(),
                    }
                    dvui.refresh(null, @src(), null);
                } else if (next and !enabled and (step == .definition or step == .references) and
                    statusButton(@src(), "ZLS…", "Open Language Server", 2, null))
                {
                    Host.workAction(.language);
                }
            }
        }

        fn openShortcuts() void {
            shortcuts_open = true;
            editor_page = .shortcuts;
            focus.region = .editor;
            move_focus = true;
            dvui.refresh(null, @src(), null);
        }

        fn closeShortcuts() void {
            shortcuts_open = false;
            if (editor_page == .shortcuts) editor_page = if (welcome_open) .welcome else .document;
            move_focus = true;
            dvui.refresh(null, @src(), null);
        }

        fn drawShortcuts() void {
            var page = theme.overlayScroll(@src(), .{}, .{
                .expand = .both,
                .padding = .{ .x = 32, .w = 32, .y = 22, .h = 16 },
                .label = .{ .text = "Keyboard Shortcuts" },
            });
            defer page.deinit();
            var header = dvui.box(@src(), .{ .dir = .horizontal }, .{
                .expand = .horizontal,
                .border = .{ .h = 1 },
                .padding = .{ .h = 10 },
            });
            dvui.labelNoFmt(@src(), "Keyboard Shortcuts", .{}, .{ .font = theme.uiFont(.heading, 20), .padding = .{} });
            _ = dvui.spacer(@src(), .{ .expand = .horizontal });
            var data: dvui.WidgetData = undefined;
            if (Host.hasKeybindingsFile()) {
                if (statusButton(@src(), "Open JSON", "Open keybindings JSON", 2, &data) and Host.openKeybindings()) {
                    closeShortcuts();
                    editor_page = .document;
                }
            } else {
                dvui.labelNoFmt(@src(), "Built-in shortcuts", .{}, .{ .data_out = &data, .font = theme.uiFont(.body, 12), .color_text = fill(theme.colors.muted) });
            }
            anchors.set(.editor, data.id);
            header.deinit();
            const shortcuts = [_]struct { name: []const u8, keys: []const u8 }{
                .{ .name = "Go to File", .keys = "⌘P" },
                .{ .name = "Show All Commands", .keys = "⇧⌘P" },
                .{ .name = "Find in File", .keys = "⌘F" },
                .{ .name = "Find in Files", .keys = "⇧⌘F" },
                .{ .name = "Build Workspace", .keys = "⌘B" },
                .{ .name = "Run zig build", .keys = ui.task_chords.get(.build).keys },
                .{ .name = "Run zig build test", .keys = ui.task_chords.get(.@"test").keys },
                .{ .name = "Run zig build run", .keys = ui.task_chords.get(.run).keys },
                .{ .name = "Problems", .keys = "⇧⌘M" },
                .{ .name = "Explorer", .keys = "⇧⌘E" },
                .{ .name = "Extensions", .keys = "⇧⌘X" },
                .{ .name = "Close Editor", .keys = "⌘W" },
                .{ .name = "Next Workbench Region", .keys = "F6" },
                .{ .name = "Previous Workbench Region", .keys = "⇧F6" },
            };
            for (shortcuts, 0..) |shortcut, index| {
                var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
                    .id_extra = index,
                    .expand = .horizontal,
                    .min_size_content = .height(28),
                    .padding = .{ .x = 8, .w = 8 },
                    .background = index % 2 == 0,
                    .color_fill = fill(theme.colors.chrome),
                });
                dvui.labelNoFmt(@src(), shortcut.name, .{}, .{ .gravity_y = 0.5, .font = theme.uiFont(.body, 13) });
                _ = dvui.spacer(@src(), .{ .expand = .horizontal });
                keyPill(@src(), shortcut.keys);
                row.deinit();
            }
        }

        fn drawEditor(model: Model, window: *c.SDL_Window, rect: ui.Rect, allow_input: bool) !void {
            var box = regionBox(@src(), "Editor", rect, theme.colors.editor, .{}, .{});
            defer box.deinit();
            drawEditorTabs(model, window);
            switch (editor_page) {
                .welcome => return drawWelcome(model, window, rect.w),
                .settings => return drawSettings(model, window, rect.w, allow_input),
                .shortcuts => return drawShortcuts(),
                .document => {},
            }
            if (Host.cursor()) |current| {
                // Explorer rows and tabs can activate a document after the frame model was captured.
                if (model.active != current.id) {
                    dvui.refresh(null, @src(), null);
                    return;
                }
                const language = editor_ui.Language.fromPath(model.active_path);
                drawEditorToolbar(model, current, rect.w, language.usesZls());
                if (find_open) drawEditorFind(current);
                var body = dvui.box(@src(), .{}, .{ .expand = .both, .padding = .{ .y = 3 } });
                defer body.deinit();
                var font = dvui.Font.theme(.mono);
                font.size = model.font_size;
                const editor_id = try editor_ui.draw(Host, &editor, current, font, model.tab_size, language, allow_input, model.minimap, model.language.hover, model.word_wrap);
                if (find_open and find_needs_focus and find_field != null and allow_input) {
                    find_needs_focus = false;
                    focus.region = .editor;
                    anchors.set(.editor, find_field.?);
                    move_focus = true;
                } else anchors.set(.editor, editor_id);
            } else dvui.labelNoFmt(@src(), "Open a file to start editing", .{}, .{
                .gravity_x = 0.5,
                .gravity_y = 0.5,
                .font = theme.uiFont(.heading, 16),
                .color_text = fill(theme.colors.muted),
            });
        }

        fn drawEditorToolbar(model: Model, current: Cursor, width: f32, is_zig: bool) void {
            const path = model.active_path;
            var bar = dvui.box(@src(), .{ .dir = .horizontal }, .{
                .expand = .horizontal,
                .min_size_content = .{ .h = 30 },
                .padding = .{ .x = 12, .w = 8 },
                .label = .{ .text = "Editor toolbar" },
                .role = .group,
            });
            defer bar.deinit();
            const actions_width: f32 = if (is_zig) 76 else 50;
            var crumbs = dvui.scrollArea(@src(), .{ .horizontal = .auto, .horizontal_bar = .hide, .vertical = .none }, .{
                .expand = .both,
                .min_size_content = .width(@max(0, width - actions_width - 20)),
                .background = false,
                .label = .{ .text = "Breadcrumbs" },
                .role = .group,
            });
            var path_items = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .vertical });
            const local = if (std.fs.path.isAbsolute(path)) std.fs.path.basename(path) else path;
            var parts = std.mem.splitScalar(u8, local, '/');
            var index: usize = 0;
            var length: usize = 0;
            while (parts.next()) |part| : (index += 1) {
                length += part.len + @intFromBool(index != 0);
                var item = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = index, .gravity_y = 0.5 });
                defer item.deinit();
                if (index != 0) smallGlyph(@src(), .right, theme.colors.faint, 10);
                const file = parts.peek() == null;
                var crumb: dvui.ButtonWidget = undefined;
                crumb.init(@src(), .{}, .{
                    .tab_index = 2,
                    .gravity_y = 0.5,
                    .padding = .{ .x = 4, .w = 4 },
                    .margin = .{},
                    .corners = .all(4),
                    .border = .{},
                    .min_size_content = .height(22),
                    .color_fill = fill(theme.colors.editor),
                    .color_fill_hover = fill(theme.colors.hover),
                    .label = .{ .text = if (file) format("Show symbols in {s}", .{part}) else format("Reveal {s} in Explorer", .{local[0..length]}) },
                });
                crumb.processEvents();
                crumb.drawBackground();
                var face = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both, .role = .none });
                if (file) {
                    fileGlyph(@src(), model.active_path, 14);
                    _ = dvui.spacer(@src(), .{ .min_size_content = .width(4) });
                }
                shapedLabelWithDirection(@src(), part, .{
                    .gravity_y = 0.5,
                    .padding = .{},
                    .font = theme.uiFont(.body, 12),
                    .color_text = fill(if (file) theme.colors.text else theme.colors.muted),
                    .role = .none,
                }, .file_name);
                face.deinit();
                crumb.drawFocus();
                const clicked = crumb.clicked();
                crumb.deinit();
                if (clicked) {
                    if (file) {
                        openPalette(.document_symbols);
                    } else {
                        reveal_crumb = .{ .document = current.id, .length = length };
                        focus.explorer_visible = true;
                        dvui.refresh(null, @src(), null);
                    }
                }
            }
            path_items.deinit();
            crumbs.deinit();
            const can_format = Host.canFormatDocument();
            if ((is_zig or can_format) and editorIcon(@src(), "Format Document", .format, can_format, null)) Host.workAction(.format);
            if (editorIcon(@src(), "Find in Document (Command F)", .search, true, null)) openEditorFind();
            const dirty = if (model.status) |status| status.dirty else false;
            if (editorIcon(@src(), "Save Document (Command S)", .save, dirty, if (Host.smoke()) &smoke_save_control_rect else null)) Host.command(.save);
        }

        fn advanceBreadcrumbReveal(model: Model) ?usize {
            const reveal = reveal_crumb orelse return null;
            if (model.active != reveal.document or reveal.length > model.active_path.len) {
                reveal_crumb = null;
                return null;
            }
            const target = model.active_path[0..reveal.length];
            var loading = false;
            for (model.tree) |row| {
                if (row.kind != .folder or !std.mem.startsWith(u8, target, row.path)) continue;
                const complete = target.len == row.path.len;
                if (!complete and !row.root and target[row.path.len] != '/') continue;
                if (!row.expanded) Host.treeToggle(row.id);
                if (complete) {
                    reveal_crumb = null;
                    return row.id;
                }
                if (!row.expanded or row.state == .loading) loading = true;
            }
            if (!loading) reveal_crumb = null;
            return null;
        }

        fn foundEditorQueryFocus() bool {
            return find_field != null and dvui.focusedWidgetId() == find_field;
        }

        fn openEditorFind() void {
            find_open = true;
            find_needs_focus = true;
            dvui.refresh(null, @src(), null);
        }

        fn closeEditorFind() void {
            find_open = false;
            find_field = null;
            find_previous = false;
            focus.region = .editor;
            move_focus = true;
            dvui.refresh(null, @src(), null);
        }

        fn drawEditorFind(current: Cursor) void {
            var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
                .gravity_x = 1,
                .margin = .{ .w = 10, .h = 2 },
                .padding = .{ .x = 6, .w = 4, .y = 3, .h = 3 },
                .corners = .all(6),
                .border = .all(1),
                .background = true,
                .color_fill = fill(theme.colors.panel),
                .label = .{ .text = "Find in Document" },
                .role = .group,
            });
            defer row.deinit();
            const old_query = find_query;
            var entry = compactQuery(@src(), &find_query, 155, "Find in document", "Find in document", 2);
            const query = entry.textGet();
            const changed = !std.mem.eql(u8, query, std.mem.sliceTo(&old_query, 0));
            const forward = entry.enter_pressed;
            find_field = entry.data().id;
            entry.deinit();
            if (changed or !std.meta.eql(find_cursor, @as(?Cursor, current))) {
                find_cursor = current;
                var origin = current;
                if (changed) {
                    origin.anchor = @min(current.anchor, current.caret);
                    origin.caret = origin.anchor;
                }
                find_results = if (query.len == 0) .{} else Host.findDocument(origin, query, dvui.currentWindow().arena());
            }
            const results = find_results orelse ui.FindResults{};
            const previous = find_previous;
            find_previous = false;
            var match_status: dvui.WidgetData = undefined;
            dvui.labelNoFmt(@src(), if (query.len == 0) "" else if (find_results == null) "Find unavailable" else if (results.count == 0) "No matches" else if (results.current) |match| format("{d} of {d}", .{ match.number, results.count }) else format("{d} matches", .{results.count}), .{}, .{
                .gravity_y = 0.5,
                .data_out = &match_status,
                .min_size_content = .width(68),
                .padding = .{ .x = 6, .w = 6 },
                .font = theme.uiFont(.body, 12),
                .color_text = fill(theme.colors.muted),
                .role = .status,
            });
            if (match_status.accesskit_node()) |node| dvui.AccessKit.nodeSetLive(node, dvui.AccessKit.Live.polite);
            const previous_clicked = editorIcon(@src(), "Previous Match (Shift Return)", .previous, results.count != 0, null);
            const next_clicked = editorIcon(@src(), "Next Match (Return)", .next, results.count != 0, null);
            if (editorIcon(@src(), "Close Find (Escape)", .close, true, null)) {
                closeEditorFind();
                return;
            }
            const match = if (previous or previous_clicked) results.previous else if (forward or next_clicked or (changed and results.current == null)) results.next else null;
            if (match) |found| {
                Host.select(current, found.start, found.end);
                editor.reveal = true;
                dvui.refresh(null, @src(), null);
            }
        }

        fn drawEditorTabs(model: Model, window: *c.SDL_Window) void {
            var bar = dvui.box(@src(), .{ .dir = .horizontal }, .{
                .expand = .horizontal,
                .min_size_content = .{ .h = 36 },
                .background = true,
                .color_fill = fill(theme.colors.chrome),
                .border = .{ .h = 1 },
            });
            defer bar.deinit();
            var active: ?File = null;
            if (model.files.len != 0 or welcome_open or settings_open or shortcuts_open) {
                var tabs = dvui.tabs(@src(), .{}, .{
                    .expand = .both,
                    .tab_index = 2,
                    .background = false,
                    .label = .{ .text = "Open editors" },
                });
                defer tabs.deinit();
                for (model.files) |doc| {
                    const active_tab = editor_page == .document and model.active == doc.id;
                    if (active_tab) active = doc;
                    const state = if (doc.external) ", changed on disk" else if (doc.dirty) ", unsaved" else "";
                    var tab = tabs.addTab(active_tab, .{ .process_events = false }, .{
                        .id_extra = @intCast(doc.id),
                        .padding = .{ .x = 12, .y = if (active_tab) 0 else 2, .w = 6 },
                        .margin = .{},
                        .corners = .square,
                        .border = if (active_tab) .{ .y = 2 } else .{ .w = 1 },
                        .min_size_content = .height(34),
                        .color_fill = fill(if (active_tab) theme.colors.editor else theme.colors.chrome),
                        .color_border = fill(if (active_tab) theme.colors.accent else theme.colors.border),
                        .label = .{ .text = format("{s}{s}", .{ doc.name, state }) },
                    });
                    defer tab.deinit();
                    const caption = short(doc.name, 27);
                    var face = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_y = 0.5 });
                    fileGlyph(@src(), doc.path, file_icon_size);
                    shapedLabelWithDirection(@src(), caption, tab.data().options.strip().override(.{
                        .role = .none,
                        .gravity_y = 0.5,
                        .padding = .{ .x = 6, .w = 2 },
                        .font = theme.uiFont(.body, 13),
                        .color_text = fill(if (active_tab) theme.colors.text else theme.colors.muted),
                    }), .file_name);
                    if (closeTabButton(@src(), format("Close {s}{s}", .{ doc.name, state }), tab, active_tab, doc.dirty or doc.external, doc.external)) {
                        close_editor = doc.id;
                    }
                    face.deinit();
                    tab.processEvents();
                    if (tab.clicked()) {
                        Host.activate(doc.id);
                        editor_page = .document;
                        focus.region = .editor;
                        move_focus = true;
                    }
                }
                if (welcome_open and pageTab(tabs, .welcome, "Welcome", .book, editor_page == .welcome)) {
                    editor_page = .welcome;
                    focus.region = .editor;
                    move_focus = true;
                }
                if (settings_open and pageTab(tabs, .settings, "Settings", .settings, editor_page == .settings)) {
                    editor_page = .settings;
                    focus.region = .editor;
                    move_focus = true;
                }
                if (shortcuts_open and pageTab(tabs, .shortcuts, "Keyboard Shortcuts", .keyboard, editor_page == .shortcuts)) openShortcuts();
            } else _ = dvui.spacer(@src(), .{ .expand = .horizontal });
            if (active) |doc| {
                if (doc.external and dvui.button(@src(), "Reload…", .{}, .{ .tab_index = 2, .gravity_y = 0.5, .label = .{ .text = "Reload From Disk" } }))
                    Host.request(.{ .reload = doc.id });
            }
            var open_file: dvui.WidgetData = undefined;
            if (workbenchIcon(@src(), "Open File…", .document, 2, theme.colors.chrome, &open_file)) pick(.file, window);
            anchors.set(.editor, open_file.id);
        }

        fn pageTab(tabs: *dvui.TabsWidget, page: EditorPage, title: []const u8, icon: Icon, active: bool) bool {
            var tab = tabs.addTab(active, .{ .process_events = false }, .{
                .id_extra = std.math.maxInt(usize) - @as(usize, @intFromEnum(page)),
                .label = .{ .text = title },
                .padding = .{ .x = 12, .y = if (active) 0 else 2, .w = 6 },
                .margin = .{},
                .corners = .square,
                .border = if (active) .{ .y = 2 } else .{ .w = 1 },
                .min_size_content = .height(34),
                .color_fill = fill(if (active) theme.colors.editor else theme.colors.chrome),
                .color_border = fill(if (active) theme.colors.accent else theme.colors.border),
            });
            defer tab.deinit();
            var face = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_y = 0.5, .role = .none });
            const tint = if (active) theme.colors.text else theme.colors.muted;
            smallGlyph(@src(), icon, tint, 14);
            dvui.labelNoFmt(@src(), title, .{}, .{
                .padding = .{ .x = 6, .w = 2 },
                .font = theme.uiFont(.body, 13),
                .color_text = fill(tint),
                .gravity_y = 0.5,
                .role = .none,
            });
            const close = closeTabButton(@src(), format("Close {s}", .{title}), tab, active, false, false);
            face.deinit();
            tab.processEvents();
            if (close) {
                switch (page) {
                    .welcome => closeWelcome(),
                    .settings => closeSettings(),
                    .shortcuts => closeShortcuts(),
                    .document => unreachable,
                }
                return false;
            }
            return tab.clicked();
        }

        fn drawPanel(model: Model, rect: ui.Rect, allow_input: bool) void {
            if (viewed_workspace != model.workspace_generation) {
                viewed_workspace = model.workspace_generation;
                show_task_stream = false;
                viewed_task = .build;
                problem_owner = 0;
                problem_severities = .initFull();
                @memset(&problem_query, 0);
            }
            var box = regionBox(@src(), "Workspace Tools", rect, theme.colors.panel, .{}, .{ .y = 1 });
            defer box.deinit();
            const captions: std.EnumArray(Panel, []const u8) = .init(.{
                .problems = if (model.problem_count == 0) "Problems" else format("Problems {d}", .{model.problem_count}),
                .output = "Output",
                .tasks = "Tasks",
                .terminal = "Terminal",
                .references = "References",
                .language = "Language Server",
            });
            const has_problem_tools = panel == .problems and model.workspace != null;
            const inline_filters = has_problem_tools and rect.w >= 720;
            var header = dvui.box(@src(), .{ .dir = .horizontal }, .{
                .expand = .horizontal,
                .background = true,
                .color_fill = fill(theme.colors.panel),
                .border = .{ .h = 1 },
                .padding = .{ .x = 4, .w = 4 },
                .min_size_content = .height(35),
            });
            var tabs = dvui.tabs(@src(), .{}, .{
                .expand = .horizontal,
                .tab_index = 3,
                .background = false,
                .label = .{ .text = "Workspace views" },
            });
            for (std.enums.values(Panel)) |target| {
                if (target == .language and panel != .language) continue;
                const caption = captions.get(target);
                const active = panel == target;
                var tab = tabs.addTab(active, .{}, .{
                    .corners = .{},
                    .gravity_y = 0.5,
                    .margin = .{},
                    .padding = .{ .x = if (rect.w < 840) 5 else 7, .w = if (rect.w < 840) 5 else 7 },
                    .min_size_content = .height(33),
                    .border = .{ .h = 2 },
                    .color_fill = fill(theme.colors.panel),
                    .color_text = fill(if (active) theme.colors.text else theme.colors.muted),
                    .color_border = fill(if (active) theme.colors.accent else theme.colors.panel),
                    .label = .{ .text = caption },
                });
                defer tab.deinit();
                if (tab.clicked()) showPanel(target);
                if (panel == target) anchors.set(.panel, tab.data().id);
                var face = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_y = 0.5, .role = .none });
                const compact_caption = switch (target) {
                    .problems => "Problems",
                    .references => if (rect.w < 530) "Refs" else caption,
                    .language => if (rect.w < 840) model.language.server_name else caption,
                    else => caption,
                };
                trackedLabel(@src(), tryUpper(compact_caption), 0.05, tab.data().options.strip().override(.{
                    .role = .none,
                    .gravity_y = 0.5,
                    .padding = .{},
                    .font = theme.uiFont(.heading, 11),
                }));
                if (target == .problems and model.problem_count != 0) dvui.labelNoFmt(@src(), format("{d}", .{model.problem_count}), .{}, .{
                    .gravity_y = 0.5,
                    .margin = .{ .x = 5 },
                    .padding = .{ .x = 4, .w = 4, .y = 1, .h = 1 },
                    .corners = .all(9),
                    .background = true,
                    .color_fill = fill(if (model.problem_severities.get(.err) > 0) theme.colors.error_fill else if (active) theme.colors.accent_soft else theme.colors.sunken),
                    .color_text = fill(if (model.problem_severities.get(.err) > 0) theme.colors.error_text else if (active) theme.colors.accent_text else theme.colors.muted),
                    .font = theme.uiFont(.heading, 10),
                    .role = .none,
                });
                face.deinit();
            }
            tabs.deinit();
            if (inline_filters) drawProblemTools(model, std.math.clamp(rect.w - 600, 110, 220));
            if (panel == .tasks) {
                if (model.build_running and workbenchIcon(@src(), "Stop Zig Task", .stop, 3, theme.colors.panel, null)) Host.cancelBuild();
                if (Host.hasFinishedTasks() and workbenchIcon(@src(), "Clear Finished Runs", .trash, 3, theme.colors.panel, null)) Host.clearFinishedTasks();
            }
            if (panel == .terminal and model.workspace != null) {
                if (allow_input and terminal_workspace != model.workspace_generation and !Host.terminalActive()) {
                    terminal_workspace = model.workspace_generation;
                    if (!Host.terminalInfo().open) Host.startTerminal();
                }
                const info = Host.terminalInfo();
                if (info.open) {
                    statusLabel(@src(), if (rect.w >= 840) format("{s} · {s}", .{ info.shell, model.workspace.? }) else info.shell);
                }
                if (!Host.terminalActive() and workbenchIcon(@src(), "New Terminal", .plus, 3, theme.colors.panel, null)) {
                    Host.startTerminal();
                    terminal_view.scrollback = 0;
                    move_focus = true;
                }
                if (info.open and workbenchIcon(@src(), "Close Terminal Session", .trash, 3, theme.colors.panel, null)) {
                    Host.closeTerminal();
                    terminal_view.scrollback = 0;
                }
            }
            if (panel == .output) compactDropdown(@src(), "Output channel", &.{ "Task", "Language Servers", "Extensions", "Application" }, &output_choice, 3, .standard);
            if (workbenchIcon(@src(), if (panel_maximized) "Restore Panel Size" else "Maximize Panel", if (panel_maximized) .restore else .maximize, 3, theme.colors.panel, null)) {
                panel_maximized = !panel_maximized;
                dvui.refresh(null, @src(), null);
            }
            if (workbenchIcon(@src(), "Close Bottom Panel", .close, 3, theme.colors.panel, null)) togglePanel();
            header.deinit();

            var body = dvui.box(@src(), .{ .dir = .vertical }, .{
                .expand = .both,
                .padding = if (panel == .tasks) .{} else .{ .x = 7, .w = 7, .y = 4, .h = 4 },
                .role = .tab_panel,
                .label = .{ .text = captions.get(panel) },
            });
            defer body.deinit();
            if (has_problem_tools and !inline_filters) drawProblemTools(model, std.math.clamp(rect.w - 190, 90, 220));
            if (((panel == .problems and model.build_running) or (panel == .output and output_choice == 0)) and model.workspace != null) {
                var build = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
                var status_data: dvui.WidgetData = undefined;
                dvui.labelNoFmt(@src(), model.build_status, .{}, .{ .color_text = fill(theme.colors.text), .data_out = &status_data, .role = .status });
                if (status_data.accesskit_node()) |node| {
                    dvui.AccessKit.nodeSetLive(node, dvui.AccessKit.Live.polite);
                    dvui.AccessKit.nodeSetLiveAtomic(node);
                }
                if (model.build_running and dvui.button(@src(), "Cancel Build", .{}, .{ .tab_index = 3 })) Host.cancelBuild();
                if (panel == .output and model.problem_count != 0 and dvui.button(@src(), "Show Problems", .{}, .{ .tab_index = 3 })) {
                    showPanel(.problems);
                    focus_problem = true;
                    move_focus = true;
                }
                build.deinit();
            }
            switch (panel) {
                .problems => drawProblems(model),
                .output => drawOutput(model),
                .tasks => drawTasks(model, rect.w),
                .terminal => if (model.workspace != null) {
                    if (terminal_ui.draw(Host, &terminal_view, theme.task_console.get(displayed_appearance), allow_input)) |id| anchors.set(.panel, id);
                } else label("Open a workspace to start a terminal."),
                .references => drawReferences(model.language),
                .language => drawLanguage(model),
            }
        }

        fn drawProblemTools(model: Model, query_width: f32) void {
            var controls = dvui.box(@src(), .{ .dir = .horizontal }, .{
                .gravity_y = 0.5,
                .padding = .{ .w = 4 },
                .label = .{ .text = "Problems filters" },
                .role = .group,
            });
            defer controls.deinit();
            var query = compactQuery(@src(), &problem_query, query_width, "Filter problems by text or path", if (query_width < 160) "Filter problems" else "Filter (e.g. text, main.zig)", 3);
            if (Host.smoke()) {
                smoke_problem_field = query.data().id;
                smoke_problem_field_rect = query.data().borderRectScale().r;
            }
            query.deinit();
            const severities = model.problem_severities;
            severityButton(@src(), .err, "Errors", .error_circle, theme.colors.error_text, severities.get(.err));
            severityButton(@src(), .warning, "Warnings", .problems, theme.colors.warning, severities.get(.warning));
            severityButton(@src(), .information, "Notes", .info, theme.colors.info, severities.get(.information) + severities.get(.hint));
            const sources: []const []const u8 = &.{ "All sources", "Zig Build", "ZLS", "Extensions", "clangd", "rust-analyzer", "gopls", "SQLLens" };
            compactDropdown(@src(), format("Diagnostic source filter: {s}", .{sources[problem_owner]}), sources, &problem_owner, 3, .source);
        }

        fn severityButton(src: std.builtin.SourceLocation, severity: ui_mod.diagnostics.Severity, name: []const u8, icon: Icon, color: dvui.Color, count: usize) void {
            const active = problem_severities.contains(severity);
            var button: dvui.ButtonWidget = undefined;
            button.init(src, .{}, .{
                .label = .{ .text = format("Show {s}, {d}", .{ name, count }) },
                .role = .check_box,
                .tab_index = 3,
                .gravity_y = 0.5,
                .min_size_content = .height(22),
                .margin = .{ .x = 2 },
                .padding = .{ .x = 4, .w = 4 },
                .corners = .all(4),
                .border = .all(1),
                .color_fill = fill(if (active) theme.colors.raised else theme.colors.panel),
                .color_fill_hover = fill(theme.colors.hover),
                .color_border = fill(if (active) theme.colors.border else theme.colors.panel),
            });
            button.processEvents();
            button.drawBackground();
            if (button.data().accesskit_node()) |node| {
                dvui.AccessKit.nodeSetToggled(node, if (active) dvui.AccessKit.Toggled.ak_true else dvui.AccessKit.Toggled.ak_false);
            }
            var contents = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both, .role = .none });
            smallGlyph(@src(), icon, if (active) color else theme.colors.faint, 14);
            dvui.labelNoFmt(@src(), format("{d}", .{count}), .{}, .{
                .gravity_y = 0.5,
                .padding = .{ .x = 3 },
                .font = theme.uiFont(.body, 12),
                .color_text = fill(if (active) theme.colors.text else theme.colors.muted),
                .role = .none,
            });
            contents.deinit();
            button.drawFocus();
            if (button.clicked()) {
                problem_severities.setPresent(severity, !active);
                if (severity == .information) problem_severities.setPresent(.hint, !active);
            }
            const hit = button.data().borderRectScale().r;
            if (Host.smoke() and severity == .err) smoke_error_control_rect = hit;
            button.deinit();
            dvui.tooltip(src, .{ .active_rect = hit, .position = .vertical }, "Show {s}", .{name}, .{ .id_extra = 1 });
        }

        fn drawTasks(model: Model, width: f32) void {
            if (model.workspace == null) return label("Open a workspace to task_result Zig tasks.");
            const arena = dvui.currentWindow().arena();
            var split = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both });
            defer split.deinit();
            var list = theme.overlayScroll(@src(), .{}, .{
                .expand = .vertical,
                .min_size_content = .width(std.math.clamp(width * 0.38, 164, 260)),
                .border = .{ .w = 1 },
                .padding = .all(4),
                .background = true,
                .color_fill = fill(theme.colors.panel),
                .label = .{ .text = "Zig tasks" },
                .role = .group,
            });
            for (std.enums.values(ui.ZigTask)) |task| {
                drawTaskRow(task, Host.taskRun(arena, task, false), model.build_running);
            }
            list.deinit();
            const terminal = theme.task_console.get(displayed_appearance);
            const task_result = Host.taskRun(arena, viewed_task, true);
            var console = theme.overlayScroll(@src(), .{ .horizontal = .auto }, .{
                .id_extra = @intFromEnum(viewed_task),
                .expand = .both,
                .padding = .{ .x = 12, .w = 12, .y = 10, .h = 8 },
                .background = true,
                .color_fill = fill(terminal.background),
                .label = .{ .text = format("Zig {s} output", .{viewed_task.name()}) },
                .role = .group,
            });
            defer console.deinit();
            if (task_result.elapsed_ms != null) {
                dvui.labelNoFmt(@src(), format("$ {s}", .{taskCommand(viewed_task)}), .{}, .{
                    .font = theme.uiFont(.mono, 12),
                    .color_text = fill(terminal.link),
                    .padding = .{ .h = 5 },
                });
            }
            const problems = if (task_result.link_diagnostics)
                Host.problems(arena, .{ .owner = .build }, null).rows
            else
                &.{};
            for (task_result.lines, 0..) |line, index| {
                const text = ui_mod.work_loop.displayBuildLine(arena, line.bytes) catch break;
                if (taskDiagnostic(model.workspace_path orelse "", problems, line.bytes)) |problem| {
                    if (namedButton(@src(), text, .{
                        .id_extra = index,
                        .tab_index = 3,
                        .expand = .horizontal,
                        .label = .{ .text = format("Go to diagnostic: {s}", .{text}) },
                        .font = theme.uiFont(.mono, 12),
                        .color_fill = fill(terminal.background),
                        .color_fill_hover = fill(terminal.background),
                        .color_text = fill(terminal.link),
                        .padding = .{ .h = 2 },
                        .border = .{},
                        .margin = .{},
                    }) and Host.goToProblem(problem)) {
                        editor_page = .document;
                        revealFromInspector();
                    }
                } else shapedLabel(@src(), text, .{
                    .id_extra = index,
                    .font = theme.uiFont(.mono, 12),
                    .color_text = fill(if (std.mem.indexOf(u8, text, "error:") != null) terminal.err else terminal.text),
                    .padding = .{ .h = 2 },
                });
            }
            if (task_result.incomplete) statusLabel(@src(), "Some task output was omitted.");
            var status: dvui.WidgetData = undefined;
            shapedLabel(@src(), if (task_result.phase == .idle) "Run a Zig task to see its output here." else task_result.status, .{
                .role = .status,
                .data_out = &status,
                .font = theme.uiFont(.mono, 12),
                .color_text = fill(terminal.muted),
                .padding = .{ .y = 4 },
            });
            if (status.accesskit_node()) |node| dvui.AccessKit.nodeSetLive(node, dvui.AccessKit.Live.polite);
        }

        fn taskDiagnostic(root: []const u8, problems: []const ProblemRow, line: []const u8) ?ui_mod.diagnostics.Diagnostic {
            if (problems.len == 0) return null;
            const parsed = ui_mod.work_loop.diagnostic(root, line) orelse return null;
            for (problems) |problem| {
                const candidate = problem.diagnostic;
                if (problem.location == .available and parsed.entry.line == candidate.entry.line and
                    parsed.entry.column == candidate.entry.column and parsed.entry.severity == candidate.entry.severity and
                    std.mem.eql(u8, parsed.path, candidate.path) and std.mem.eql(u8, parsed.entry.message, candidate.entry.message))
                    return candidate;
            }
            return null;
        }

        fn taskCommand(task: ui.ZigTask) []const u8 {
            return switch (task) {
                .build => "zig build",
                .@"test" => "zig build test",
                .run => "zig build run",
            };
        }

        fn drawTaskRow(task: ui.ZigTask, task_result: ui_mod.work_loop.TaskRun, busy: bool) void {
            const key = @intFromEnum(task);
            const command = taskCommand(task);
            const current = viewed_task == task;
            const background = if (current) theme.colors.accent_soft else theme.colors.panel;
            var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
                .id_extra = key,
                .expand = .horizontal,
                .background = true,
                .color_fill = fill(background),
                .corners = .all(5),
                .margin = .{ .h = 2 },
                .padding = .{ .w = 3 },
            });
            defer row.deinit();
            var entry: dvui.ButtonWidget = undefined;
            const duration = if (task_result.elapsed_ms) |ms| if (ms < 1000)
                format("{d} ms", .{ms})
            else
                format("{d:.1} s", .{@as(f64, @floatFromInt(ms)) / 1000}) else "";
            entry.init(@src(), .{}, .{
                .expand = .horizontal,
                .tab_index = 3,
                .min_size_content = .height(43),
                .label = .{ .text = format("{s} · {s} {s}", .{ task.name(), task_result.status, duration }) },
                .color_fill = fill(background),
                .color_fill_hover = fill(theme.colors.hover),
                .border = .{},
                .margin = .{},
                .padding = .{ .x = 6, .w = 5 },
            });
            entry.processEvents();
            entry.drawBackground();
            if (entry.data().accesskit_node()) |node| dvui.AccessKit.nodeSetSelected(node, current);
            var contents = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both, .role = .none });
            const mark: struct { icon: Icon, color: dvui.Color } = switch (task_result.phase) {
                .idle => .{ .icon = .play, .color = theme.colors.faint },
                .running, .stopping => .{ .icon = .stop, .color = theme.colors.accent_text },
                .passed => .{ .icon = .check, .color = theme.colors.success },
                .failed, .timed_out => .{ .icon = .error_circle, .color = theme.colors.error_text },
                .cancelled => .{ .icon = .close, .color = theme.colors.muted },
            };
            smallGlyph(@src(), mark.icon, mark.color, 15);
            var labels = dvui.box(@src(), .{}, .{ .gravity_y = 0.5, .margin = .{ .x = 7 }, .role = .none });
            dvui.labelNoFmt(@src(), task.name(), .{}, .{
                .padding = .{},
                .font = theme.uiFont(.heading, 13),
                .color_text = fill(theme.colors.text),
                .role = .none,
            });
            dvui.labelNoFmt(@src(), command, .{}, .{
                .padding = .{},
                .font = theme.uiFont(.mono, 11),
                .color_text = fill(theme.colors.muted),
                .role = .none,
            });
            labels.deinit();
            _ = dvui.spacer(@src(), .{ .expand = .horizontal });
            if (duration.len != 0) dvui.labelNoFmt(@src(), duration, .{}, .{
                .padding = .{},
                .gravity_y = 0.5,
                .font = theme.uiFont(.mono, 10),
                .color_text = fill(theme.colors.muted),
                .role = .none,
            });
            contents.deinit();
            entry.drawFocus();
            if (entry.clicked()) viewed_task = task;
            entry.deinit();
            if (!busy and workbenchIcon(@src(), format("Run {s}", .{command}), .play, 3, background, null)) {
                selected_task = key;
                runTask(task);
            }
        }

        fn drawReferences(server: LanguageModel) void {
            if (!server.references) return label("Find References shows symbol locations here.");
            if (server.pending) {
                if (dvui.button(@src(), "Cancel Request", .{}, .{ .tab_index = 3 })) Host.dismissLanguage();
            }
            if (server.probe_status.len != 0) label(server.probe_status);
            if (server.rows.len != 0) drawLanguageRows(server.rows, "", false);
        }

        fn drawLanguage(model: Model) void {
            if (model.workspace == null and !model.language.busy) {
                label("Open a workspace to use a language server.");
                return;
            }
            const server = model.language;
            const showing_results = server.pending or server.rows.len != 0 or server.workspace_symbols;
            var controls = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
            var data: dvui.WidgetData = undefined;
            dvui.labelNoFmt(@src(), server.status, .{}, .{ .color_text = fill(theme.colors.text), .gravity_y = 0.5, .role = .status, .data_out = &data });
            if (data.accesskit_node()) |node| dvui.AccessKit.nodeSetLive(node, dvui.AccessKit.Live.polite);
            if (!server.busy) {
                if (server.uses_zig_tools and dvui.button(@src(), "Toolchain Settings", .{}, .{ .tab_index = 3 })) openToolchainSettings();
                if (dvui.button(@src(), format("Start {s}", .{server.server_name}), .{}, .{ .tab_index = 3 })) Host.startLanguage();
            }
            if (server.can_stop and dvui.button(@src(), format("Stop {s}", .{server.server_name}), .{}, .{ .tab_index = 3 })) Host.stopLanguage();
            if (!showing_results and server.document_symbols and dvui.button(@src(), "Document Symbols", .{}, .{ .tab_index = 3 })) {
                focus_language_results = true;
                Host.documentSymbols();
            }
            if (server.pending and dvui.button(@src(), "Cancel Request", .{}, .{ .tab_index = 3 })) Host.dismissLanguage();
            if (!server.pending and showing_results and dvui.button(@src(), "Clear Results", .{}, .{ .tab_index = 3 })) Host.clearLanguageResults();
            controls.deinit();
            if (!showing_results) {
                if (server.executable) |path| {
                    const identity = if (server.version) |version| format("{s} · {s}", .{ version, path }) else path;
                    shapedLabel(@src(), short(identity, 100), .{ .color_text = fill(theme.colors.text), .label = .{ .text = identity } });
                }
                if (server.uses_zig_tools and !server.busy and model.workspace != null) shapedLabel(@src(), "ZLS may run this workspace’s Zig build configuration.", .{ .color_text = fill(theme.colors.text) });
                if (server.activity.len != 0) shapedLabel(@src(), server.activity, .{ .color_text = fill(theme.colors.text) });
            }
            if (server.probe_status.len != 0) {
                var status_data: dvui.WidgetData = undefined;
                dvui.labelNoFmt(@src(), server.probe_status, .{}, .{ .color_text = fill(theme.colors.text), .data_out = &status_data, .role = .status });
                if (status_data.accesskit_node()) |node| dvui.AccessKit.nodeSetLive(node, dvui.AccessKit.Live.polite);
            }
            if (server.workspace_symbols) {
                var controls_row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
                var query = dvui.textEntry(@src(), .{ .text = .{ .buffer = &symbol_query }, .placeholder = "Workspace symbol name" }, .{
                    .expand = .horizontal,
                    .tab_index = 3,
                    .label = .{ .text = "Workspace symbol name" },
                });
                if (focus_language_results) focusLanguage(query.data().id);
                const submit = query.enter_pressed;
                const text = query.textGet();
                query.deinit();
                if (dvui.button(@src(), "Find Symbols", .{}, .{ .tab_index = 3 }) or submit) Host.workspaceSymbols(text);
                controls_row.deinit();
            }
            if (server.rows.len == 0) return;
            var filter_text: []const u8 = "";
            var accept_first = false;
            if (server.completion) {
                var query = dvui.textEntry(@src(), .{ .text = .{ .buffer = &completion_filter }, .placeholder = "Filter completions" }, .{
                    .expand = .horizontal,
                    .tab_index = 3,
                    .label = .{ .text = "Filter completions" },
                });
                if (focus_language_results) focusLanguage(query.data().id);
                filter_text = query.textGet();
                accept_first = query.enter_pressed;
                query.deinit();
            }
            drawLanguageRows(server.rows, filter_text, accept_first);
        }

        fn drawLanguageRows(rows: []const LanguageRow, filter_text: []const u8, accept_first: bool) void {
            var list = theme.overlayScroll(@src(), .{}, .{ .expand = .both });
            defer list.deinit();
            var matched = false;
            for (rows) |row| {
                if (filter_text.len != 0 and std.ascii.indexOfIgnoreCase(row.title, filter_text) == null) continue;
                var row_data: dvui.WidgetData = undefined;
                const row_clicked = namedButton(@src(), short(row.title, 110), .{
                    .id_extra = row.index,
                    .expand = .horizontal,
                    .tab_index = 3,
                    .label = .{ .text = row.title },
                    .data_out = &row_data,
                });
                if (focus_language_results) focusLanguage(row_data.id);
                if ((row_clicked or (accept_first and !matched)) and Host.chooseLanguageResult(row.index)) {
                    panel_maximized = false;
                    editor.reveal = true;
                    focus.region = .editor;
                    move_focus = true;
                }
                matched = true;
            }
            if (!matched) label("No matching completions");
        }

        fn focusLanguage(id: dvui.Id) void {
            anchors.set(.panel, id);
            focus_language_results = false;
            focus.region = .panel;
            move_focus = true;
        }

        fn showPanel(target: Panel) void {
            if (inspectorDrawerOpen()) toggleInspector();
            if (target == .terminal and panel != .terminal) terminal_workspace = null;
            panel = target;
            focus.panel_visible = true;
            focus.region = .panel;
            if (target == .terminal) move_focus = true;
            dvui.refresh(null, @src(), null);
        }

        fn drawSearchSidebar(model: Model, rect: ui.Rect) void {
            var box = regionBox(@src(), "Search", rect, theme.colors.sidebar, .{}, .{ .w = 1 });
            defer box.deinit();
            var title = sidebarTitle(@src(), "SEARCH");
            title.deinit();
            var body = dvui.box(@src(), .{}, .{ .expand = .both, .padding = .{ .x = 12, .w = 12 } });
            defer body.deinit();

            var switched = false;
            {
                var modes = dvui.box(@src(), .{ .dir = .horizontal }, .{
                    .padding = .all(2),
                    .margin = .{ .h = 8 },
                    .corners = .all(6),
                    .background = true,
                    .color_fill = fill(theme.colors.sunken),
                    .label = .{ .text = "Search mode" },
                    .role = .group,
                });
                defer modes.deinit();
                for ([_]ui_mod.work_loop.SearchMode{ .text, .filenames }) |mode| {
                    if (searchSegment(mode) and search_mode != mode) {
                        search_mode = mode;
                        switched = true;
                    }
                }
            }
            var controls = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
            var query = dvui.textEntry(@src(), .{ .text = .{ .buffer = &search_query }, .placeholder = "Search" }, .{
                .label = .{ .text = "Find in workspace" },
                .expand = .horizontal,
                .tab_index = 1,
            });
            anchors.set(.explorer, query.data().id);
            if (focus_search) {
                focus.region = .explorer;
                move_focus = true;
                focus_search = false;
            }
            drawShapedQuery(query);
            const text = query.textGet();
            const changed = switched or query.text_changed or search_workspace != model.workspace_generation or model.search_needs_refresh;
            search_workspace = model.workspace_generation;
            query.deinit();
            const cancelled = !changed and model.search_running and sidebarIcon(@src(), "Cancel Search", .stop, null);
            controls.deinit();
            if (changed) scheduleSearch(text);
            if (model.workspace == null) {
                statusLabel(@src(), "Open a workspace to search.");
                return;
            }
            if (text.len == 0) {
                const names = search_mode == .filenames;
                var empty = dvui.box(@src(), .{}, .{ .expand = .horizontal, .padding = .{ .y = 32, .h = 32, .x = 12, .w = 12 } });
                defer empty.deinit();
                var icon_box = dvui.box(@src(), .{}, .{ .gravity_x = 0.5, .margin = .{ .h = 6 } });
                smallGlyph(@src(), .search, theme.colors.muted, 24);
                icon_box.deinit();
                dvui.labelNoFmt(@src(), if (names) "Find files by name" else "Search the workspace", .{}, .{
                    .gravity_x = 0.5,
                    .font = theme.uiFont(.heading, 13),
                    .color_text = fill(theme.colors.muted),
                });
                centeredParagraph(@src(), if (names)
                    "Exact names rank first, then prefixes, then substrings."
                else
                    "Matches stream in as files are read. Arabic and other UTF-8 text is searched exactly.", @min(280, rect.w - 48));
                return;
            }
            if (cancelled) {
                Host.cancelSearch();
                return;
            }
            if (search_due) |due| {
                if (dvui.frameTimeNS() >= due) {
                    search_due = null;
                    Host.find(text, search_mode);
                    dvui.refresh(null, @src(), null);
                }
                statusLabel(@src(), if (search_mode == .filenames) "Searching file names…" else "Searching saved contents…");
                return;
            }
            statusLabel(@src(), model.search_status);
            drawLocations(model.matches);
        }

        /// One segment of the prototype's Text / File names control.
        fn searchSegment(mode: ui_mod.work_loop.SearchMode) bool {
            const chosen = search_mode == mode;
            const caption = if (mode == .filenames) "File names" else "Text";
            var segment: dvui.ButtonWidget = undefined;
            segment.init(@src(), .{}, .{
                .id_extra = @intFromEnum(mode),
                .tab_index = 1,
                .min_size_content = .height(22),
                .padding = .{ .x = 12, .w = 12 },
                .margin = .{},
                .border = .{},
                .corners = .all(4),
                .background = true,
                .color_fill = fill(if (chosen) theme.colors.raised else theme.colors.sunken),
                .color_fill_hover = fill(if (chosen) theme.colors.raised else theme.colors.hover),
                .label = .{ .text = format("{s} search{s}", .{ caption, if (chosen) ", selected" else "" }) },
            });
            segment.processEvents();
            segment.drawBackground();
            dvui.labelNoFmt(@src(), caption, .{}, .{
                .gravity_y = 0.5,
                .padding = .{},
                .font = theme.uiFont(.heading, 12),
                .color_text = fill(if (chosen) theme.colors.text else theme.colors.muted),
                .role = .none,
            });
            segment.drawFocus();
            defer segment.deinit();
            return segment.clicked();
        }

        fn scheduleSearch(text: []const u8) void {
            Host.clearSearch();
            search_due = if (text.len == 0) null else dvui.frameTimeNS() + 160 * std.time.ns_per_ms;
            dvui.refresh(null, @src(), null);
        }

        fn drawExtensions(rect: ui.Rect) void {
            var box = regionBox(@src(), "Extensions", rect, theme.colors.sidebar, .{}, .{ .w = 1 });
            defer box.deinit();
            var title = sidebarTitle(@src(), "EXTENSIONS");
            var logs: dvui.WidgetData = undefined;
            if (sidebarIcon(@src(), "Show Extension Output", .output, &logs)) {
                output_choice = 2;
                showPanel(.output);
            }
            anchors.set(.explorer, logs.id);
            title.deinit();

            var scroll = theme.overlayScroll(@src(), .{}, .{ .expand = .both, .padding = .{ .x = 8, .w = 8 } });
            defer scroll.deinit();
            const extensions = Host.extensionRows(dvui.currentWindow().arena());
            if (extensions.len == 0) statusLabel(@src(), "No local extensions found.");
            for (extensions, 0..) |extension, index| {
                var card = dvui.box(@src(), .{}, .{
                    .id_extra = index,
                    .expand = .horizontal,
                    .padding = .all(8),
                    .margin = .{ .h = 6 },
                    .corners = .all(5),
                    .border = .all(1),
                    .label = .{ .text = extension.name },
                    .role = .group,
                });
                defer card.deinit();
                shapedLabel(@src(), short(extension.name, 25), .{ .font = theme.uiFont(.heading, 13) });
                if (extension.id.len != 0) shapedLabel(@src(), short(extension.id, 29), .{
                    .font = theme.uiFont(.mono, 11),
                    .color_text = fill(theme.colors.muted),
                });
                statusLabel(@src(), if (extension.version.len == 0) extension.status else format("{s}  ·  {s}", .{ extension.version, extension.status }));
            }
        }

        fn drawLocations(locations: []const ui_mod.work_loop.Location) void {
            if (locations.len == 0) return;
            var scroll = theme.overlayScroll(@src(), .{}, .{ .expand = .both });
            defer scroll.deinit();
            for (locations, 0..) |location, i| {
                const basename = short(std.fs.path.basename(location.path), 23);
                const caption = if (location.filename) basename else format("{s}:{d}", .{ basename, location.line });
                const detail = short(if (location.filename) std.fs.path.dirname(location.path) orelse "" else location.preview, 29);
                const name = if (location.filename) format("Open {s}", .{location.path}) else format("Open {s}, line {d}, byte {d}, {s}", .{ location.path, location.line, location.column, location.preview });
                if (namedButtonWithFile(@src(), caption, .{ .id_extra = i, .expand = .horizontal, .tab_index = 1, .label = .{ .text = name } }, location.path, detail)) {
                    if (Host.goTo(location)) {
                        editor_page = .document;
                        editor.reveal = true;
                        focus.region = .editor;
                        move_focus = true;
                    }
                }
            }
        }

        fn drawProblems(model: Model) void {
            if (model.workspace == null) return label("Open a workspace to see diagnostics.");
            const result = Host.problems(dvui.currentWindow().arena(), .{
                .owner = if (problem_owner == 0) null else @enumFromInt(problem_owner - 1),
                .severities = problem_severities,
                .query = std.mem.sliceTo(&problem_query, 0),
            }, null);
            const status = if (result.failed) "Some diagnostics could not be collected" else if (result.loading) "Waiting for build diagnostics…" else if (result.limited) "Showing a limited diagnostic list" else if (result.rows.len == 0) (if (model.problem_count > 0) "No problems match the filters" else "No problems") else "";
            if (status.len != 0) {
                var data: dvui.WidgetData = undefined;
                dvui.labelNoFmt(@src(), status, .{}, .{ .color_text = fill(theme.colors.text), .role = .status, .data_out = &data });
                if (data.accesskit_node()) |node| dvui.AccessKit.nodeSetLive(node, dvui.AccessKit.Live.polite);
            }
            if (result.rows.len == 0) return;
            var scroll = theme.overlayScroll(@src(), .{}, .{ .expand = .both });
            defer scroll.deinit();
            var focus_first = focus_problem;
            var previous_path: ?[]const u8 = null;
            for (result.rows) |row| {
                const item = row.diagnostic;
                const source = if (row.owner == .extension and item.entry.source.len != 0) item.entry.source else ui_mod.diagnostics.ownerName(row.owner);
                const id: usize = @truncate(row.id);
                if (previous_path == null or !std.mem.eql(u8, previous_path.?, item.path)) {
                    previous_path = item.path;
                    var file = dvui.box(@src(), .{ .dir = .horizontal }, .{
                        .id_extra = id,
                        .expand = .horizontal,
                        .background = true,
                        .color_fill = fill(theme.colors.raised),
                        .padding = .{ .x = 5, .w = 5, .y = 3, .h = 3 },
                    });
                    smallGlyph(@src(), .down, theme.colors.muted, 12);
                    fileGlyph(@src(), item.path, file_icon_size);
                    shapedLabelWithDirection(@src(), if (item.path.len == 0) "Workspace" else item.path, .{
                        .margin = .{ .x = 5 },
                        .gravity_y = 0.5,
                        .font = theme.uiFont(.heading, 12),
                    }, .file_name);
                    file.deinit();
                }
                const reason: []const u8 = switch (row.location) {
                    .available => "",
                    .stale => " · Location changed",
                    .unavailable => " · Location unavailable",
                    .unverified => " · Location unverified by server",
                };
                const position = if (item.path.len == 0) "" else if (item.entry.line) |line|
                    format(" · {s}:{d}:{d}", .{ item.path, line, item.entry.column orelse 1 })
                else
                    format(" · {s}", .{item.path});
                const heading_text = format("{s} · {s}{s}{s}", .{
                    ui_mod.diagnostics.severityName(item.entry.severity), source, position, reason,
                });
                const code = if (item.entry.code.len == 0) "" else format(" [{s}]", .{item.entry.code});
                const name = format("{s}{s} · {s}", .{ heading_text, code, item.entry.message });
                if (row.location != .available) {
                    shapedLabel(@src(), short(name, 120), .{ .id_extra = id, .label = .{ .text = name }, .color_text = fill(theme.colors.text) });
                    continue;
                }
                var entry: dvui.ButtonWidget = undefined;
                entry.init(@src(), .{}, .{
                    .id_extra = id,
                    .expand = .horizontal,
                    .tab_index = 3,
                    .label = .{ .text = name },
                    .color_fill = fill(theme.colors.panel),
                    .border = .{},
                    .margin = .{},
                    .padding = .{ .x = 20, .w = 5 },
                    .min_size_content = .height(theme.tree_row_height),
                });
                entry.processEvents();
                entry.drawBackground();
                var details = dvui.overlay(@src(), .{ .expand = .both, .role = .none });
                const caption_source = short(source, 22);
                const location = if (item.entry.line) |line| format("{s}  {d}:{d}", .{ caption_source, line, item.entry.column orelse 1 }) else caption_source;
                const location_font = theme.uiFont(.mono, 11);
                // Give the location its own column so long messages cannot push it offscreen.
                const bounds = details.data().contentRect().justSize();
                const location_width = location_font.textSize(location).w + 12;
                const message_column = @max(0, bounds.w - location_width);
                var lead = dvui.box(@src(), .{ .dir = .horizontal }, .{
                    .rect = .{ .w = message_column, .h = bounds.h },
                    .role = .none,
                });
                const previous_clip = dvui.clip(lead.data().contentRectScale().r);
                const tint: dvui.Color = switch (item.entry.severity) {
                    .err => theme.colors.error_text,
                    .warning => theme.colors.warning,
                    else => theme.colors.muted,
                };
                const severity_icon: Icon = switch (item.entry.severity) {
                    .err => .error_circle,
                    .warning => .problems,
                    else => .info,
                };
                smallGlyph(@src(), severity_icon, tint, 14);
                const message_font = theme.uiFont(.body, 13);
                const message_width = @max(0, message_column - 22);
                var visible_end: usize = 0;
                _ = message_font.textSizeEx(item.entry.message, .{ .max_width = message_width, .end_idx = &visible_end });
                const message = if (visible_end == item.entry.message.len) item.entry.message else limit: {
                    _ = message_font.textSizeEx(item.entry.message, .{ .max_width = @max(0, message_width - message_font.textSize("…").w), .end_idx = &visible_end });
                    break :limit short(item.entry.message, visible_end);
                };
                shapedLabel(@src(), message, .{
                    .gravity_y = 0.5,
                    .padding = .{ .x = 6 },
                    .font = message_font,
                    .role = .none,
                });
                dvui.clipSet(previous_clip);
                lead.deinit();
                shapedLabel(@src(), location, .{
                    .gravity_x = 1,
                    .gravity_y = 0.5,
                    .padding = .{},
                    .font = location_font,
                    .color_text = fill(theme.colors.muted),
                    .role = .none,
                });
                details.deinit();
                entry.drawFocus();
                if (entry.clicked() and Host.goToProblem(item)) {
                    panel_maximized = false;
                    editor.reveal = true;
                    focus.region = .editor;
                    move_focus = true;
                }
                if (focus_first) {
                    anchors.set(.panel, entry.data().id);
                    focus_first = false;
                }
                entry.deinit();
            }
        }

        fn drawOutput(model: Model) void {
            if (model.message orelse palette_message) |message| {
                var messages = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
                label(message);
                if (dvui.button(@src(), "Clear Message", .{}, .{ .tab_index = 3 })) {
                    Host.clearMessage();
                    palette_message = null;
                }
                messages.deinit();
            }
            if (model.extension_notice) |notice| shapedLabel(@src(), extensionNotice(notice), .{ .role = .status });
            var controls = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
            const channel: ui_mod.output.Channel = @enumFromInt(output_choice);
            if (channel == .task and model.workspace != null) {
                if (dvui.button(@src(), if (show_task_stream) "Hide Raw Task Output" else "Show Raw Task Output", .{}, .{ .tab_index = 3 })) show_task_stream = !show_task_stream;
            }
            controls.deinit();
            if (channel == .task and show_task_stream and (model.build_lines.len != 0 or model.output_truncated)) {
                drawTaskStream(model);
            } else {
                const records = Host.output(dvui.currentWindow().arena(), channel);
                var logs = theme.overlayScroll(@src(), .{}, .{ .expand = .both, .color_fill = fill(theme.colors.sunken) });
                defer logs.deinit();
                if (records.lines.len == 0) shapedLabel(@src(), "No output in this channel", .{ .color_text = fill(theme.colors.text) });
                if (records.dropped != 0) shapedLabel(@src(), format("{d} older entries omitted", .{records.dropped}), .{ .color_text = fill(theme.colors.text) });
                for (records.lines, 0..) |line, index| shapedLabel(@src(), line, .{ .id_extra = index, .color_text = fill(theme.colors.text), .font = theme.uiFont(.mono, 12) });
                if (records.clipped) shapedLabel(@src(), "Some entries were clipped", .{ .color_text = fill(theme.colors.text) });
            }
            if (model.recoveries.len != 0) {
                var scroll = theme.overlayScroll(@src(), .{}, .{ .expand = .both });
                defer scroll.deinit();
                for (model.recoveries) |record| {
                    if (dvui.button(@src(), format("Review recovery for {s}", .{short(record.name, 48)}), .{}, .{ .id_extra = record.index, .tab_index = 3 })) {
                        Host.inspectRecovery(record.index);
                    }
                }
            }
        }

        fn drawTaskStream(model: Model) void {
            var logs = theme.overlayScroll(@src(), .{}, .{ .expand = .both, .color_fill = fill(theme.colors.sunken) });
            defer logs.deinit();
            var previous: ?ui_mod.TaskOutput.Stream = null;
            for (model.build_lines, 0..) |line, index| {
                if (previous != line.stream) {
                    const title = if (line.stream == .stdout) "Standard output" else "Standard error";
                    shapedLabel(@src(), title, .{ .id_extra = index, .font = theme.uiFont(.mono, 12), .color_text = fill(theme.colors.accent_text) });
                    previous = line.stream;
                }
                const text = ui_mod.work_loop.displayBuildLine(dvui.currentWindow().arena(), line.bytes) catch break;
                shapedLabel(@src(), text, .{ .id_extra = index, .font = theme.uiFont(.mono, 12), .color_text = fill(theme.colors.text) });
            }
            if (model.output_truncated) label("Some task output was omitted.");
        }

        fn drawInspector(model: Model, rect: ui.Rect, drawer: bool) void {
            if (!drawer) {
                var region = regionBox(@src(), "Inspector", rect, theme.colors.sidebar, .{}, .{ .x = 1 });
                defer region.deinit();
                drawInspectorBody(model);
                return;
            }
            var placement = dvuiRect(rect);
            var floating = dvui.floatingWindow(@src(), .{
                .modal = true,
                .modal_alpha = 28,
                .stay_above_parent_window = true,
                .rect = &placement,
                .resize = .none,
                .window_avoid = .none,
            }, .{
                .label = .{ .text = "Inspector" },
                .padding = .{},
                .margin = .{},
                .corners = .{},
                .color_fill = fill(theme.colors.sidebar),
            });
            defer floating.deinit();
            drawInspectorBody(model);
            if (move_focus and focus.region == .inspector and focus.inspector_visible and !palette_open) {
                if (anchors.get(.inspector)) |id| {
                    dvui.focusSubwindow(floating.data().id, null);
                    dvui.focusWidget(id, floating.data().id, null);
                    move_focus = false;
                }
            }
        }

        fn drawInspectorBody(model: Model) void {
            var scroll = theme.overlayScroll(@src(), .{}, .{ .expand = .both, .padding = .{ .h = 8 } });
            defer scroll.deinit();
            const view = Host.outline();
            if (outline_revision != view.revision) {
                outline_revision = view.revision;
                outline_folded = .initEmpty();
            }
            const symbols = view.symbols;
            var title = dvui.box(@src(), .{ .dir = .horizontal }, .{
                .expand = .horizontal,
                .padding = .{ .x = 11, .w = 4, .y = 4 },
                .min_size_content = .height(32),
            });
            trackedLabel(@src(), "OUTLINE", 0.08, .{
                .gravity_y = 0.5,
                .font = theme.uiFont(.heading, 11),
                .color_text = fill(theme.colors.muted),
                .padding = .{},
                .label = .{ .text = "Outline" },
            });
            if (symbols.len != 0) {
                dvui.labelNoFmt(@src(), format("{d}", .{symbols.len}), .{}, .{
                    .gravity_y = 0.5,
                    .margin = .{ .x = 6 },
                    .padding = .{ .x = 5, .w = 5, .y = 1, .h = 1 },
                    .corners = .all(8),
                    .background = true,
                    .color_fill = fill(theme.colors.raised),
                    .color_text = fill(theme.colors.muted),
                    .font = theme.uiFont(.mono, 10),
                    .label = .{ .text = format("{d} symbols", .{symbols.len}) },
                });
            }
            _ = dvui.spacer(@src(), .{ .expand = .horizontal });
            const has_children = for (symbols) |symbol| {
                if (symbol.depth > 0) break true;
            } else false;
            if (has_children) {
                const folded = outline_folded.count() != 0;
                if (workbenchIcon(@src(), if (folded) "Expand All Symbols" else "Collapse All Symbols", .collapse, 5, theme.colors.sidebar, null)) {
                    if (folded) {
                        outline_folded = .initEmpty();
                    } else {
                        for (symbols[1..], 0..) |symbol, i| {
                            if (symbol.depth > symbols[i].depth) outline_folded.set(i);
                        }
                    }
                }
            }
            var close_data: dvui.WidgetData = undefined;
            if (workbenchIcon(@src(), "Close Inspector", .close, 5, theme.colors.sidebar, &close_data)) toggleInspector();
            anchors.set(.inspector, close_data.id);
            title.deinit();

            if (!view.available or symbols.len == 0) {
                var hint = dvui.box(@src(), .{}, .{ .padding = .{ .x = 11, .w = 11, .y = 4, .h = 8 } });
                statusLabel(@src(), if (model.active_path.len == 0)
                    "Open a Zig file to see its symbols."
                else if (!view.available)
                    "No outline for this file type."
                else if (view.limited)
                    "Outline unavailable for this buffer."
                else
                    "No symbols in this file.");
                hint.deinit();
            } else drawOutline(view);

            if (model.active_path.len == 0) return;
            var facts = dvui.box(@src(), .{}, .{ .expand = .horizontal, .padding = .{ .x = 11, .w = 11, .y = 6 } });
            defer facts.deinit();
            if (model.language.hover.len != 0) {
                inspectorHeading(@src(), "Symbol at Cursor");
                shapedLabel(@src(), short(model.language.hover, 320), .{ .font = theme.uiFont(.mono, 12), .max_size_content = .size(.{ .w = 250, .h = 80 }) });
            }
            drawFileProblems(model.active_path);
            if (model.status) |status| {
                inspectorHeading(@src(), "File");
                inspectorFact(@src(), "Path", model.active_path, .file_name);
                inspectorFact(@src(), "Size", format("{d} bytes · {d} lines", .{ model.file_bytes, model.line_count }), .natural);
                inspectorFact(@src(), "Encoding", format("{s} · {s}", .{ status.encoding, status.endings }), .natural);
                inspectorFact(@src(), "State", if (status.external) "Changed on disk" else if (status.dirty) "Unsaved changes" else "Saved", .natural);
            }
        }

        fn drawOutline(view: OutlineView) void {
            var query: []const u8 = "";
            if (view.symbols.len > 6) {
                var search = dvui.box(@src(), .{}, .{ .expand = .horizontal, .padding = .{ .x = 11, .w = 11, .h = 6 } });
                var entry = dvui.textEntry(@src(), .{ .text = .{ .buffer = &outline_query }, .placeholder = "Filter symbols" }, .{
                    .expand = .horizontal,
                    .tab_index = 5,
                    .font = theme.uiFont(.body, 12),
                    .padding = .{ .x = 6, .w = 6, .y = 3, .h = 3 },
                    .label = .{ .text = "Filter outline" },
                });
                drawShapedQuery(entry);
                query = std.mem.trim(u8, entry.textGet(), " \t");
                entry.deinit();
                search.deinit();
            }
            const symbols = view.symbols;
            var visible: std.StaticBitSet(outline.max_symbols) = .initEmpty();
            var current: ?usize = null;
            if (query.len == 0) {
                var folded: ?usize = null;
                for (symbols, 0..) |symbol, i| {
                    if (folded) |depth| if (symbol.depth > depth) continue;
                    folded = if (outline_folded.isSet(i)) symbol.depth else null;
                    visible.set(i);
                }
            } else {
                var ancestor: usize = 0;
                var i = symbols.len;
                while (i != 0) {
                    i -= 1;
                    const symbol = symbols[i];
                    if (symbol.depth < ancestor or std.ascii.indexOfIgnoreCase(symbol.name, query) != null) {
                        visible.set(i);
                        ancestor = symbol.depth;
                    }
                }
            }
            var shown = visible.iterator(.{});
            while (shown.next()) |i| {
                const symbol = symbols[i];
                if (view.caret >= symbol.decl_start and view.caret <= symbol.decl_end) current = i;
            }
            shown = visible.iterator(.{});
            while (shown.next()) |i| {
                const children = i + 1 < symbols.len and symbols[i + 1].depth > symbols[i].depth;
                drawOutlineRow(symbols[i], i, current == i, children, query.len == 0);
            }
            if (visible.count() == 0) statusLabel(@src(), "No matching symbols");
            if (view.limited) statusLabel(@src(), "Additional symbols were omitted.");
        }

        fn drawOutlineRow(symbol: outline.Symbol, index: usize, current: bool, children: bool, can_fold: bool) void {
            const background = if (current) theme.colors.accent_soft else theme.colors.sidebar;
            var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
                .id_extra = index,
                .expand = .horizontal,
                .min_size_content = .height(26),
                .padding = .{ .x = 4 + @as(f32, @floatFromInt(symbol.depth)) * 14 },
                .background = true,
                .color_fill = fill(background),
            });
            defer row.deinit();
            const folded = outline_folded.isSet(index);
            if (children and can_fold) {
                if (glyphButton(@src(), if (folded) .right else .down, .{
                    .label = .{ .text = format("{s} {s}", .{ if (folded) "Expand" else "Collapse", symbol.name }) },
                    .tab_index = 5,
                    .gravity_y = 0.5,
                    .min_size_content = .{ .w = 11, .h = 11 },
                    .padding = .all(2.5),
                    .border = .{},
                    .margin = .{},
                    .color_fill = fill(background),
                })) outline_folded.toggle(index);
            } else _ = dvui.spacer(@src(), .{ .min_size_content = .width(16) });
            const line = Host.outlineLine(symbol.name_start);
            // Kind colors follow the prototype's .symbol-badge rules.
            const badge: struct { text: []const u8, name: []const u8, color: dvui.Color } = switch (symbol.kind) {
                .function => .{ .text = "ƒ", .name = "Function", .color = theme.colors.code_function },
                .structure => .{ .text = "S", .name = "Struct", .color = theme.colors.code_type },
                .union_type => .{ .text = "U", .name = "Union", .color = theme.colors.code_type },
                .enumeration => .{ .text = "E", .name = "Enum", .color = theme.colors.code_type },
                .field => .{ .text = "F", .name = "Field", .color = theme.colors.info },
                .member => .{ .text = "e", .name = "Enum member", .color = theme.colors.info },
                .constant => .{ .text = "C", .name = "Constant", .color = theme.colors.code_number },
                .variable => .{ .text = "V", .name = "Variable", .color = theme.colors.code_number },
                .@"test" => .{ .text = "T", .name = "Test", .color = theme.colors.success },
            };
            var item: dvui.ButtonWidget = undefined;
            item.init(@src(), .{}, .{
                .expand = .both,
                .tab_index = 5,
                .padding = .{ .x = 2, .w = 11 },
                .label = .{ .text = format("{s} {s}, line {d}", .{ badge.name, symbol.name, line }) },
                .border = .{},
                .margin = .{},
                .color_fill = fill(background),
                .color_fill_hover = fill(theme.colors.hover),
            });
            item.processEvents();
            item.drawBackground();
            var parts = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both, .role = .none });
            // Center the letter in its square; gravity would move the badge itself.
            dvui.labelNoFmt(@src(), badge.text, .{ .align_x = 0.5, .align_y = 0.5 }, .{
                .gravity_y = 0.5,
                .min_size_content = .{ .w = 16, .h = 16 },
                .font = theme.uiFont(.mono, 10),
                .color_text = fill(badge.color),
                .color_fill = fill(badge.color.opacity(0.16)),
                .background = true,
                .corners = .all(3),
                .padding = .{},
                .role = .none,
            });
            shapedLabel(@src(), short(symbol.name, @max(8, 24 -| symbol.depth * 2)), .{
                .margin = .{ .x = 6 },
                .gravity_y = 0.5,
                .font = theme.uiFont(.mono, 12),
                .role = .none,
            });
            _ = dvui.spacer(@src(), .{ .expand = .horizontal });
            dvui.labelNoFmt(@src(), format("{d}", .{line}), .{}, .{
                .gravity_y = 0.5,
                .font = theme.uiFont(.mono, 11),
                .color_text = fill(theme.colors.faint),
                .padding = .{},
                .role = .none,
            });
            parts.deinit();
            item.drawFocus();
            const chosen = item.clicked();
            item.deinit();
            if (chosen and Host.goToOutline(symbol)) revealFromInspector();
        }

        fn drawFileProblems(path: []const u8) void {
            const result = Host.problems(dvui.currentWindow().arena(), .{}, path);
            inspectorHeading(@src(), if (result.rows.len == 0) "Problems in File" else format("Problems in File  {d}", .{result.rows.len}));
            if (result.rows.len == 0) {
                statusLabel(@src(), if (result.loading) "Waiting for diagnostics…" else "No problems");
                return;
            }
            for (result.rows) |row| {
                const item = row.diagnostic.entry;
                const id: usize = @truncate(row.id);
                const position = if (item.line) |line| format(" · {d}:{d}", .{ line, item.column orelse 1 }) else "";
                const text = format("{s}{s}", .{ item.message, position });
                const accessible = format("{s} · {s}", .{ ui_mod.diagnostics.severityName(item.severity), text });
                if (row.location == .available) {
                    if (namedButton(@src(), short(text, 34), .{
                        .id_extra = id,
                        .expand = .horizontal,
                        .tab_index = 5,
                        .label = .{ .text = accessible },
                        .color_fill = fill(theme.colors.sidebar),
                        .border = .{},
                    }) and Host.goToProblem(row.diagnostic)) revealFromInspector();
                } else shapedLabel(@src(), short(text, 34), .{
                    .id_extra = id,
                    .label = .{ .text = format("{s} · Location unavailable", .{accessible}) },
                });
            }
        }

        fn revealFromInspector() void {
            if (inspectorDrawerOpen()) toggleInspector();
            panel_maximized = false;
            focus.region = .editor;
            editor.reveal = true;
            move_focus = true;
        }

        fn drawStatus(model: Model, rect: ui.Rect) void {
            var box = dvui.box(@src(), .{ .dir = .horizontal }, .{
                .rect = dvuiRect(rect),
                .background = true,
                .color_fill = fill(theme.colors.chrome),
                .border = .{ .y = 1 },
                .padding = .{ .x = 6, .w = 6 },
                .label = .{ .text = "Status" },
                .role = .group,
            });
            defer box.deinit();
            const spacious = rect.w >= 850;
            if (model.workspace != null) {
                const trusted = if (model.workspace_trusted) "Trusted" else "Restricted";
                var trust = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_y = 0.5 });
                smallGlyph(@src(), .shield, if (model.workspace_trusted) theme.colors.muted else theme.colors.accent_text, 13);
                statusLabel(@src(), trusted);
                trust.deinit();
                const errors = model.problem_severities.get(.err);
                const warnings = model.problem_severities.get(.warning);
                const notes = model.problem_severities.get(.information) + model.problem_severities.get(.hint);
                var data: dvui.WidgetData = undefined;
                if (statusProblemsButton(errors, warnings, notes, &data)) {
                    showPanel(.problems);
                    focus_problem = true;
                    move_focus = true;
                }
                anchors.set(.status, data.id);
                if (statusButton(@src(), short(model.build_status, if (spacious) 31 else 17), format("Show Tasks: {s}", .{model.build_status}), 4, null)) {
                    showPanel(.tasks);
                    move_focus = true;
                }
                if (statusButton(@src(), model.language.status_label, format("Open Language Server: {s}", .{model.language.status}), 4, null)) {
                    showPanel(.language);
                    move_focus = true;
                }
            } else if (anchorButton(@src(), .status, if (focus.panel_visible) "Hide Panel" else "Show Panel", 4)) {
                togglePanel();
            }
            if (model.message orelse (if (model.extension_notice) |notice| extensionNotice(notice) else null)) |message| {
                var data: dvui.WidgetData = undefined;
                const caption = if (spacious) short(message, 43) else "Notification";
                shapedLabel(@src(), caption, .{
                    .label = .{ .text = message },
                    .role = .status,
                    .data_out = &data,
                    .gravity_y = 0.5,
                    .font = theme.uiFont(.body, 12),
                    .color_text = fill(theme.colors.accent_text),
                });
                if (data.accesskit_node()) |node| dvui.AccessKit.nodeSetLive(node, dvui.AccessKit.Live.polite);
                if (chromeIcon(@src(), "Dismiss Notification", .close, 4)) Host.clearMessage();
            }
            _ = dvui.spacer(@src(), .{ .expand = .horizontal });
            if (model.status) |status| {
                const location = format("Ln {d}, byte {d}", .{ status.line, status.byte_column });
                const selection_note = if (status.selected_bytes == 0) "" else format(" · {d} bytes selected", .{status.selected_bytes});
                if (statusButton(@src(), location, format("Go to Line: {s}{s}", .{ location, selection_note }), 4, null)) openPalette(.line);
                if (spacious and statusButton(@src(), format("Tab Size: {d}", .{model.tab_size}), "Open Settings for Editor Tab Size", 4, null))
                    openSettings();
                statusLabel(@src(), status.encoding);
                statusLabel(@src(), status.endings);
                if (editor_ui.Language.fromPath(model.active_path).name() orelse model.document_language) |language| statusLabel(@src(), language);
                if (status.external or status.dirty) statusLabel(@src(), if (status.external) "Changed on disk" else "Unsaved");
            }
        }

        fn openSettings() void {
            closeAppearance(false);
            if (inspectorDrawerOpen()) toggleInspector();
            if (!settings_open) {
                settings_message = null;
                settings_baselines = .initFill(null);
                settings_category = .editor;
                @memset(&settings_query, 0);
            }
            settings_open = true;
            editor_page = .settings;
            settings_needs_focus = true;
            focus.region = .editor;
            dvui.refresh(null, @src(), null);
        }

        fn openToolchainSettings() void {
            openSettings();
            settings_scope = .user;
            settings_category = .language_server;
            const category = settings_category.title();
            @memset(&settings_query, 0);
            @memcpy(settings_query[0..category.len], category);
        }

        fn closeSettings() void {
            if (!settings_open) return;
            settings_open = false;
            if (editor_page == .settings) editor_page = if (welcome_open and observed_active == null) .welcome else .document;
            move_focus = true;
            dvui.refresh(null, @src(), null);
        }

        fn drawSettings(model: Model, window: *c.SDL_Window, width: f32, allow_input: bool) void {
            const wide = width >= 650;
            const page_width = @min(width, 1080);
            const inset = if (wide) @as(f32, 32) else 16;
            var page = dvui.box(@src(), .{}, .{
                .expand = .both,
                .padding = .{ .x = inset + (width - page_width) / 2, .w = inset + (width - page_width) / 2 },
                .label = .{ .text = "Settings page" },
                .role = .group,
            });
            defer page.deinit();

            var header = dvui.box(@src(), .{}, .{
                .expand = .horizontal,
                .padding = .{ .y = 22, .h = 12 },
                .border = .{ .h = 1 },
            });
            dvui.labelNoFmt(@src(), "Settings", .{}, .{ .font = theme.uiFont(.heading, 20), .padding = .{} });
            var file_bar = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
            const view = Host.settingsView(settings_scope);
            const file_problem = view.file.read_error != null or view.file.diagnostics.len != 0;
            const editable = view.file.path != null and !file_problem;
            const paths = if (page_width >= 620)
                "User  ~/Library/Application Support/Zigide/settings.json   ·   Workspace  .zigide-settings.json"
            else if (settings_scope == .user)
                "User  settings.json"
            else
                "Workspace  .zigide-settings.json";
            dvui.labelNoFmt(@src(), paths, .{}, .{
                .gravity_y = 0.5,
                .font = theme.uiFont(.mono, 11),
                .color_text = fill(theme.colors.muted),
                .padding = .{ .y = 4 },
            });
            _ = dvui.spacer(@src(), .{ .expand = .horizontal });
            if (view.file.path != null and (view.file.stamp != null or file_problem) and
                statusButton(@src(), "Open JSON", "Open settings JSON in editor", 6, null))
            {
                if (Host.openSettingsFile(settings_scope)) closeSettings() else settings_message = "Could not open the settings file.";
            }
            file_bar.deinit();
            var tools_row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .padding = .{ .y = 6 } });
            if (wide) _ = dvui.spacer(@src(), .{ .expand = .horizontal });
            var query = compactQuery(@src(), &settings_query, @min(260, @max(90, page_width - inset * 2 - 125)), "Search settings", "Search settings", 2);
            anchors.set(.editor, query.data().id);
            if (settings_needs_focus and allow_input) {
                focus.region = .editor;
                move_focus = true;
                settings_needs_focus = false;
            }
            const search = std.mem.trim(u8, query.textGet(), " \t");
            query.deinit();
            drawSettingsScope();
            tools_row.deinit();
            header.deinit();

            const notice = if (file_problem)
                "Review the settings JSON before editing."
            else if (view.file.path == null)
                "Open a workspace to edit workspace settings."
            else
                settings_message;
            if (notice) |message| {
                var data: dvui.WidgetData = undefined;
                dvui.labelNoFmt(@src(), message, .{}, .{ .role = .status, .data_out = &data, .color_text = fill(theme.colors.accent_text) });
                if (data.accesskit_node()) |node| dvui.AccessKit.nodeSetLive(node, dvui.AccessKit.Live.polite);
            }

            var counts: std.EnumArray(SettingsCategory, usize) = .initFill(0);
            for (setting_rows) |row| if (row.matches(search)) {
                counts.getPtr(row.category).* += 1;
            };
            var layout = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both, .padding = .{ .y = 12 } });
            defer layout.deinit();
            var jump: ?SettingsCategory = null;
            if (wide) {
                var categories = dvui.box(@src(), .{}, .{
                    .min_size_content = .width(180),
                    .margin = .{ .w = 24 },
                    .label = .{ .text = "Setting categories" },
                    .role = .group,
                });
                for (std.enums.values(SettingsCategory)) |category| {
                    if (categoryButton(category, counts.get(category)) and counts.get(category) != 0) {
                        settings_category = category;
                        jump = category;
                    }
                }
                categories.deinit();
            }
            var content = theme.overlayScroll(@src(), .{}, .{
                .expand = .both,
                .background = true,
                .color_fill = fill(theme.colors.editor),
            });
            defer content.deinit();
            const viewport = content.data().contentRectScale().r;
            const row_width = page_width - inset * 2 - (if (wide) @as(f32, 204) else 0);
            var shown: ?SettingsCategory = null;
            for (setting_rows, 0..) |row, index| {
                if (!row.matches(search)) continue;
                if (shown != row.category) {
                    var heading_data: dvui.WidgetData = undefined;
                    dvui.labelNoFmt(@src(), row.category.title(), .{}, .{
                        .id_extra = @intFromEnum(row.category),
                        .expand = .horizontal,
                        .font = theme.uiFont(.heading, 15),
                        .padding = .{ .x = 10, .y = if (shown == null) 3 else 14, .h = 5 },
                        .data_out = &heading_data,
                    });
                    if (jump == row.category) {
                        var destination = heading_data.borderRectScale().r;
                        destination.h = viewport.h;
                        dvui.scrollTo(.{ .screen_rect = destination });
                    }
                    shown = row.category;
                }
                drawSetting(model, window, view, row, index, editable, row_width);
            }
            if (shown == null) statusLabel(@src(), "No matching settings.");
        }

        fn drawSettingsScope() void {
            var segment = dvui.box(@src(), .{ .dir = .horizontal }, .{
                .gravity_y = 0.5,
                .margin = .{ .x = 8 },
                .padding = .all(2),
                .background = true,
                .color_fill = fill(theme.colors.sunken),
                .corners = .all(6),
                .label = .{ .text = "Settings scope" },
                .role = .group,
            });
            defer segment.deinit();
            for (std.enums.values(settings.Layer)) |layer| {
                const name = if (layer == .user) "User" else "Workspace";
                const current = settings_scope == layer;
                var data: dvui.WidgetData = undefined;
                if (dvui.button(@src(), name, .{}, .{
                    .id_extra = @intFromEnum(layer),
                    .tab_index = 2,
                    .gravity_y = 0.5,
                    .label = .{ .text = format("{s} settings", .{name}) },
                    .data_out = &data,
                    .font = theme.uiFont(.body, 12),
                    .margin = .{},
                    .padding = .{ .x = 7, .w = 7, .y = 4, .h = 4 },
                    .border = .{},
                    .corners = .all(4),
                    .color_fill = fill(if (current) theme.colors.raised else theme.colors.sunken),
                    .color_text = fill(if (current) theme.colors.text else theme.colors.muted),
                }) and !current) {
                    settings_scope = layer;
                    settings_message = null;
                    settings_baselines = .initFill(null);
                }
                if (data.accesskit_node()) |node| dvui.AccessKit.nodeSetSelected(node, current);
            }
        }

        fn categoryButton(category: SettingsCategory, count: usize) bool {
            const current = settings_category == category;
            var button: dvui.ButtonWidget = undefined;
            button.init(@src(), .{}, .{
                .id_extra = @intFromEnum(category),
                .expand = .horizontal,
                .min_size_content = .height(28),
                .label = .{ .text = format("{s}, {d} settings", .{ category.title(), count }) },
                .tab_index = 2,
                .margin = .{ .h = 2 },
                .padding = .{ .x = 8, .w = 8 },
                .border = .{},
                .corners = .all(5),
                .color_fill = fill(if (current) theme.colors.accent_soft else theme.colors.editor),
                .color_fill_hover = fill(theme.colors.hover),
            });
            defer button.deinit();
            button.processEvents();
            button.drawBackground();
            if (button.data().accesskit_node()) |node| dvui.AccessKit.nodeSetSelected(node, current);
            var face = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both, .role = .none });
            dvui.labelNoFmt(@src(), category.title(), .{}, .{
                .font = theme.uiFont(if (current) .heading else .body, 12),
                .gravity_y = 0.5,
                .padding = .{},
                .color_text = fill(if (current) theme.colors.text else theme.colors.muted),
                .role = .none,
            });
            _ = dvui.spacer(@src(), .{ .expand = .horizontal });
            dvui.labelNoFmt(@src(), format("{d}", .{count}), .{}, .{
                .gravity_y = 0.5,
                .font = theme.uiFont(.mono, 10),
                .padding = .{ .x = 5, .w = 5, .y = 1, .h = 1 },
                .color_text = fill(theme.colors.muted),
                .color_fill = fill(theme.colors.raised),
                .background = true,
                .corners = .all(8),
                .role = .none,
            });
            face.deinit();
            button.drawFocus();
            return button.clicked();
        }

        fn drawSetting(model: Model, window: *c.SDL_Window, view: SettingsView, setting: SettingRow, index: usize, editable: bool, width: f32) void {
            const key: ?settings.Key = if (setting.control == .config) setting.control.config else null;
            const override = if (key) |config| view.overrides.get(config) else null;
            const effective = if (key) |config| view.effective.get(config) else null;
            const is_planned = setting.control == .planned;
            const allowed = settings_scope == .user or (key != null and settings.descriptors.get(key.?).scope == .workspace);
            const columns = width >= 370;
            var row = dvui.box(@src(), .{ .dir = if (columns) .horizontal else .vertical }, .{
                .id_extra = index * 2 + @intFromEnum(settings_scope),
                .expand = .horizontal,
                .padding = .{ .x = 12, .w = 10, .y = 9, .h = 9 },
                .corners = .{ .tr = .round(5), .br = .round(5) },
                .border = if (override != null) .{ .x = 2 } else .{},
                .color_border = fill(theme.colors.accent),
            });
            defer row.deinit();
            if (row.data().borderRectScale().r.contains(dvui.currentWindow().mouse_pt))
                row.data().borderRectScale().r.fill(.round(5), .{ .color = fill(theme.colors.hover) });
            var description = dvui.box(@src(), .{}, .{ .expand = .horizontal, .margin = .{ .w = 16 } });
            var heading_row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
            if (width >= 445) {
                dvui.labelNoFmt(@src(), setting.category.title(), .{}, .{
                    .font = theme.uiFont(.body, 12),
                    .padding = .{ .w = 6 },
                    .color_text = fill(theme.colors.muted),
                });
            }
            dvui.labelNoFmt(@src(), setting.title, .{}, .{
                .font = theme.uiFont(.heading, 13),
                .padding = .{},
                .color_text = fill(if (is_planned) theme.colors.muted else theme.colors.text),
            });
            heading_row.deinit();
            dvui.labelNoFmt(@src(), setting.key(), .{}, .{
                .font = theme.uiFont(.mono, 11),
                .padding = .{ .y = 3, .h = 4 },
                .color_text = fill(theme.colors.faint),
            });
            var detail = dvui.textLayout(@src(), .{}, .{
                .expand = .horizontal,
                .font = theme.uiFont(.body, 12),
                .padding = .{},
                .color_text = fill(theme.colors.muted),
            });
            detail.addText(setting.detail, .{});
            detail.deinit();
            const note = if (!allowed and !is_planned)
                "Available in User settings."
            else if (settings_scope == .user and effective != null and effective.?.source == .workspace)
                "Overridden by Workspace settings."
            else
                "";
            if (note.len != 0) dvui.labelNoFmt(@src(), note, .{}, .{
                .font = theme.uiFont(.body, 11),
                .padding = .{ .y = 3 },
                .color_text = fill(theme.colors.warning),
            });
            description.deinit();

            var controls = dvui.box(@src(), .{ .dir = .horizontal }, .{
                .expand = if (columns) .none else .horizontal,
                .min_size_content = if (columns) .width(std.math.clamp(width * 0.32, 135, 260)) else .{},
                .padding = .{ .y = if (columns) 2 else 6 },
            });
            defer controls.deinit();
            switch (setting.control) {
                .config => |config| drawSettingControl(config, setting.title, override orelse effective.?.value, editable and allowed, override != null),
                .planned => statusLabel(@src(), "Planned"),
                .theme => {
                    if (!allowed) return statusLabel(@src(), appearance.name());
                    var choice: usize = @intFromEnum(appearance);
                    compactDropdown(@src(), "Color Theme", &.{ "Match System", "Daylight (light)", "Paper (light)", "Ember (dark)", "Midnight (dark)" }, &choice, 6, .standard);
                    if (choice != @intFromEnum(appearance)) appearance = @enumFromInt(choice);
                },
                .tool => |kind| {
                    const tool = if (kind == .zig) model.zig else model.zls;
                    var group = dvui.box(@src(), .{}, .{ .expand = .horizontal });
                    defer group.deinit();
                    const phase = switch (tool.status) {
                        .checking => "Checking…",
                        .missing => "Missing",
                        .incompatible => "Incompatible",
                        .unusable => "Could not verify",
                        .ready => "Ready",
                    };
                    statusLabel(@src(), if (tool.version) |version| format("{s} · {s}", .{ phase, version }) else phase);
                    if (tool.path) |path| dvui.labelNoFmt(@src(), short(path, 38), .{}, .{
                        .label = .{ .text = path },
                        .font = theme.uiFont(.mono, 11),
                        .color_text = fill(theme.colors.muted),
                    });
                    if (allowed and model.tool_settings_available and !model.language.busy and !model.build_running and model.build_approval == null) {
                        var actions = dvui.box(@src(), .{ .dir = .horizontal }, .{});
                        defer actions.deinit();
                        if (statusButton(@src(), "Choose…", setting.title, 6, null)) pick(if (kind == .zig) .zig else .zls, window);
                        if (tool.manual and statusButton(@src(), "Use Automatic", "Clear the saved executable", 6, null)) Host.changeTool(kind, null);
                        if (kind == .zls and statusButton(@src(), "Recheck", "Recheck Zig and ZLS versions", 6, null)) Host.recheckTools();
                    }
                },
            }
        }

        fn drawSettingControl(key: settings.Key, title: []const u8, value: settings.Value, editable: bool, modified: bool) void {
            const descriptor = settings.descriptors.get(key);
            if (!editable) {
                const shown = switch (value) {
                    .integer => |number| format("{d}", .{number}),
                    .boolean => |flag| if (flag) "On" else "Off",
                    .file_icon_theme => |choice| iconThemeName(choice),
                };
                statusLabel(@src(), shown);
                return;
            }
            switch (value) {
                .integer => |number| {
                    const baseline = settings_baselines.getPtr(key);
                    const draft = settings_drafts.getPtr(key);
                    if (baseline.* == null or baseline.*.? != number) {
                        baseline.* = number;
                        draft.* = number;
                    }
                    const range = descriptor.range.?;
                    const result = dvui.textEntryNumber(@src(), i64, .{ .min = range.min, .max = range.max, .value = draft }, .{
                        .label = .{ .text = title },
                        .tab_index = 6,
                        .gravity_y = 0.5,
                        .min_size_content = .{ .w = 49 },
                        .max_size_content = .size(.{ .w = 76, .h = 24 }),
                        .font = theme.uiFont(.mono, 12),
                    });
                    const apply = statusButton(@src(), "Apply", format("Apply {s}", .{title}), 6, null);
                    if (apply or result.enter_pressed) {
                        switch (result.value) {
                            .Valid => |selected_value| saveSetting(key, .{ .integer = selected_value }),
                            else => settings_message = "Enter a whole number within the allowed range.",
                        }
                    }
                },
                .boolean => |flag| {
                    var enabled = flag;
                    if (dvui.checkbox(@src(), &enabled, if (enabled) "On" else "Off", .{
                        .label = .{ .text = title },
                        .gravity_y = 0.5,
                        .tab_index = 6,
                    })) saveSetting(key, .{ .boolean = enabled });
                },
                .file_icon_theme => |active| {
                    for (std.enums.values(settings.FileIconTheme)) |choice| {
                        var data: dvui.WidgetData = undefined;
                        const current_choice = choice == active;
                        const name = iconThemeName(choice);
                        if (dvui.button(@src(), name, .{}, .{
                            .id_extra = @intFromEnum(choice),
                            .label = .{ .text = format("{s} file icons", .{name}) },
                            .tab_index = 6,
                            .gravity_y = 0.5,
                            .data_out = &data,
                            .color_fill = fill(if (current_choice) theme.colors.accent_soft else theme.colors.chrome),
                            .color_text = fill(if (current_choice) theme.colors.accent_text else theme.colors.muted),
                        }) and !current_choice) saveSetting(key, .{ .file_icon_theme = choice });
                        if (data.accesskit_node()) |node| dvui.AccessKit.nodeSetSelected(node, current_choice);
                    }
                },
            }
            if (modified and statusButton(@src(), "Reset", format("Reset {s} to inherited value", .{title}), 6, null))
                saveSetting(key, null);
        }

        fn saveSetting(key: settings.Key, value: ?settings.Value) void {
            settings_message = Host.writeSetting(settings_scope, key, value) orelse "Settings saved.";
            dvui.refresh(null, @src(), null);
        }

        fn openAppearance() void {
            if (inspectorDrawerOpen()) toggleInspector();
            appearance_preview = appearance;
            appearance_needs_focus = true;
            dvui.refresh(null, @src(), null);
        }

        fn closeAppearance(apply: bool) void {
            const preview = appearance_preview orelse return;
            if (apply) appearance = preview;
            appearance_preview = null;
            dvui.focusSubwindow(dvui.currentWindow().data().id, null);
            move_focus = true;
            dvui.refresh(null, @src(), null);
        }

        fn appearanceKey(key: dvui.enums.Key) bool {
            const preview = appearance_preview orelse return false;
            const choices = std.enums.values(theme.Choice);
            const at: usize = @intFromEnum(preview);
            switch (key) {
                .escape => closeAppearance(false),
                .up, .down => {
                    const step = if (key == .up) choices.len - 1 else 1;
                    appearance_preview = choices[(at + step) % choices.len];
                    appearance_needs_focus = true;
                    dvui.refresh(null, @src(), null);
                },
                else => return false,
            }
            return true;
        }

        fn drawAppearance(preview: theme.Choice, system_dark: bool) void {
            const viewport = dvui.windowRect();
            const width = @min(theme.palette_width, viewport.w - 32);
            var placement: dvui.Rect = .{
                .x = (viewport.w - width) / 2,
                .y = viewport.h * 0.10,
                .w = width,
                .h = 308,
            };
            var dialog_box = dvui.floatingWindow(@src(), .{
                .modal = true,
                .modal_alpha = 32,
                .stay_above_parent_window = true,
                .rect = &placement,
                .resize = .none,
                .window_avoid = .none,
            }, .{
                .corners = .all(10),
                .padding = .{ .x = 8, .w = 8, .y = 5, .h = 5 },
                .label = .{ .text = "Color Theme" },
            });
            defer dialog_box.deinit();
            var header = dvui.box(@src(), .{ .dir = .horizontal }, .{
                .expand = .horizontal,
                .padding = .{ .x = 5, .w = 5, .h = 4 },
                .border = .{ .h = 1 },
            });
            heading("Color Theme");
            _ = dvui.spacer(@src(), .{ .expand = .horizontal });
            if (chromeIcon(@src(), "Cancel Theme Preview", .close, 1)) closeAppearance(false);
            header.deinit();

            const motion = dvui.mouseTotalMotion();
            for (std.enums.values(theme.Choice)) |choice| {
                if (choice == .daylight) sectionLabel(@src(), "LIGHT THEMES");
                if (choice == .ember) sectionLabel(@src(), "DARK THEMES");
                const colors = theme.palettes.get(choice.palette(system_dark));
                var row: dvui.ButtonWidget = undefined;
                row.init(@src(), .{}, .{
                    .id_extra = @intFromEnum(choice),
                    .tab_index = 1,
                    .expand = .horizontal,
                    .label = .{ .text = if (choice == appearance) format("{s}, current theme", .{choice.name()}) else choice.name() },
                    .color_fill = fill(if (choice == preview) theme.colors.accent_soft else theme.colors.raised),
                    .color_fill_hover = fill(theme.colors.hover),
                    .padding = .{ .x = 6, .w = 8, .y = 4, .h = 4 },
                    .margin = .{},
                    .border = .{},
                });
                row.processEvents();
                row.drawBackground();
                var contents = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both, .role = .none });
                var swatch = dvui.box(@src(), .{ .dir = .horizontal }, .{
                    .border = .all(1),
                    .color_border = fill(colors.border_strong),
                    .margin = .{ .w = 8 },
                    .gravity_y = 0.5,
                    .role = .none,
                });
                for ([_]dvui.Color{ colors.sidebar, colors.editor, colors.accent }, 0..) |color, index| {
                    _ = dvui.spacer(@src(), .{
                        .id_extra = index,
                        .min_size_content = .{ .w = 12, .h = 13 },
                        .background = true,
                        .color_fill = fill(color),
                        .role = .none,
                    });
                }
                swatch.deinit();
                dvui.labelNoFmt(@src(), choice.name(), .{}, .{
                    .gravity_y = 0.5,
                    .font = theme.uiFont(.body, 13),
                    .role = .none,
                });
                const description = switch (choice) {
                    .system => format("Currently {s}", .{choice.palette(system_dark).name()}),
                    .daylight => "White surfaces and a blue accent",
                    .paper => "Warm paper and a copper accent",
                    .ember => "Warm charcoal and a copper accent",
                    .midnight => "Blue-gray slate and a soft blue accent",
                };
                if (width > 360) dvui.labelNoFmt(@src(), description, .{}, .{
                    .gravity_y = 0.5,
                    .margin = .{ .x = 8 },
                    .font = theme.uiFont(.body, 12),
                    .color_text = fill(theme.colors.muted),
                    .role = .none,
                });
                _ = dvui.spacer(@src(), .{ .expand = .horizontal });
                if (choice == appearance) smallGlyph(@src(), .check, theme.colors.accent_text, 14);
                contents.deinit();
                if (appearance_needs_focus and choice == preview and appearance_preview != null) {
                    dvui.focusSubwindow(dialog_box.data().id, null);
                    dvui.focusWidget(row.data().id, dialog_box.data().id, null);
                    appearance_needs_focus = false;
                }
                row.drawFocus();
                if (appearance_preview != null) {
                    if (row.clicked()) {
                        appearance_preview = choice;
                        closeAppearance(true);
                    } else if (row.hovered() and (motion.x != 0 or motion.y != 0) and appearance_preview != choice) {
                        appearance_preview = choice;
                        appearance_needs_focus = true;
                        dvui.refresh(null, @src(), null);
                    }
                }
                row.deinit();
            }
            dvui.labelNoFmt(@src(), "Up / Down  Preview     Return  Apply     Esc  Cancel", .{}, .{
                .expand = .horizontal,
                .border = .{ .y = 1 },
                .padding = .{ .y = 7 },
                .font = theme.uiFont(.body, 11),
                .color_text = fill(theme.colors.muted),
            });
        }

        fn openPalette(mode: PaletteMode) void {
            closeAppearance(false);
            closeSettings();
            palette_selection = 0;
            palette_previous_mode = null;
            palette_feedback = null;
            palette_rows_height = 350;
            palette_open = true;
            palette_message = null;
            setPaletteMode(mode);
        }

        fn setPaletteMode(mode: PaletteMode) void {
            @memset(&palette_query, 0);
            @memcpy(palette_query[0..mode.prefix().len], mode.prefix());
            palette_previous_mode = null;
            palette_focus = true;
            palette_selection = 0;
            dvui.refresh(null, @src(), null);
        }

        fn closePalette() void {
            palette_open = false;
            palette_pending = null;
            Host.closeQuickOpen();
            if (palette_symbol_scope != null) Host.clearLanguageResults();
            palette_symbol_scope = null;
            dvui.focusSubwindow(dvui.currentWindow().data().id, null);
            move_focus = true;
        }

        fn drawPalette(model: Model) void {
            const view = dvui.windowRect();
            const width = @min(theme.palette_width, view.w - 32);
            var placement: dvui.Rect = .{
                .x = (view.w - width) / 2,
                .y = view.h * 0.10,
                .w = width,
                .h = @min(view.h * 0.72, palette_rows_height + 109),
            };
            dvui.windowRectPixels().fill(.square, .{ .color = .{ .color = .{ .r = 0, .g = 0, .b = 0, .a = 35 } } });
            var modal = dvui.floatingWindow(@src(), .{
                .modal = true,
                .modal_alpha = 0,
                .stay_above_parent_window = true,
                .rect = &placement,
                .resize = .none,
                .window_avoid = .none,
            }, .{
                .corners = .all(14),
                .padding = .{},
                .label = .{ .text = "Command Palette" },
            });
            defer modal.deinit();
            if (palette_pending) |*pending| {
                dvui.labelNoFmt(@src(), "Running command…", .{}, .{ .role = .status });
                if (dvui.button(@src(), "Cancel", .{}, .{})) {
                    palette_message = "Command cancelled";
                } else if (pending.presented) {
                    palette_message = Host.paletteRun(pending.command) orelse if (Host.extensionActionPending()) null else "Command completed";
                } else {
                    pending.presented = true;
                    dvui.refresh(null, @src(), null);
                    return;
                }
                closePalette();
                dvui.refresh(null, @src(), null);
                return;
            }
            var step: i2 = 0;
            for (dvui.events()) |*event| {
                if (event.handled or event.evt != .key or event.evt.key.action == .up) continue;
                switch (event.evt.key.code) {
                    .up => step = -1,
                    .down => step = 1,
                    else => continue,
                }
                event.handled = true;
            }
            var enter = false;
            var edited = false;
            var mode = PaletteMode.parse(paletteText());
            {
                var field = dvui.box(@src(), .{ .dir = .horizontal }, .{
                    .expand = .horizontal,
                    .min_size_content = .height(47),
                    .padding = .{ .x = 14, .w = 10 },
                    .border = .{ .h = 1 },
                });
                defer field.deinit();
                smallGlyph(@src(), .search, theme.colors.faint, 15);
                // The prototype's query field has no outline; the caret shows focus.
                var unringed = dvui.themeGet();
                unringed.focus = .{ .r = 0, .g = 0, .b = 0, .a = 0 };
                var query = dvui.textEntry(@src(), .{ .text = .{ .buffer = &palette_query }, .placeholder = "Search files, symbols and commands" }, .{
                    .expand = .horizontal,
                    .gravity_y = 0.5,
                    .font = theme.uiFont(.body, 15),
                    .margin = .{ .x = 6, .w = 6 },
                    .border = .{},
                    .background = false,
                    .theme = &unringed,
                    .tab_index = 1,
                    .label = .{ .text = "Quick Open query" },
                });
                if (palette_focus or dvui.focusedSubwindowId() != modal.data().id) {
                    dvui.focusSubwindow(modal.data().id, null);
                    dvui.focusWidget(query.data().id, modal.data().id, null);
                    if (palette_focus) query.textLayout.selection.moveCursor(query.textGet().len, false);
                    palette_focus = !query.data().visible();
                }
                enter = query.enter_pressed;
                edited = query.text_changed;
                mode = PaletteMode.parse(query.textGet());
                drawShapedQuery(query);
                query.deinit();
                statusLabel(@src(), mode.caption());
            }
            if (drawPaletteModes(mode, width)) |changed| {
                setPaletteMode(changed);
                mode = changed;
                edited = true;
                enter = false;
            }
            const search_text = std.mem.trim(u8, paletteText()[mode.prefix().len..], " \t");
            const mode_changed = palette_previous_mode != mode;
            const changed = mode_changed or edited;
            if (changed) {
                palette_previous_mode = mode;
                palette_selection = 0;
                palette_feedback = null;
                if (mode_changed or mode == .files) Host.closeQuickOpen();
                if (mode_changed and palette_symbol_scope != null) {
                    Host.clearLanguageResults();
                    palette_symbol_scope = null;
                }
                switch (mode) {
                    .files => if (search_text.len != 0 and model.workspace != null) Host.quickOpen(search_text),
                    .document_symbols => if (mode_changed) requestPaletteSymbols(.document, ""),
                    .workspace_symbols => if (search_text.len != 0) requestPaletteSymbols(.workspace, search_text) else if (palette_symbol_scope != null) {
                        Host.clearLanguageResults();
                        palette_symbol_scope = null;
                    },
                    .commands, .line => {},
                }
            }
            const a = dvui.currentWindow().arena();
            const items = paletteItems(a, model, mode, search_text, changed) catch &.{};
            var total_height: f32 = if (items.len == 0) 42 else 12;
            for (items) |item| total_height += theme.palette_row_height + (if (item.section != null) @as(f32, 27) else 0);
            if (palette_rows_height != total_height) {
                palette_rows_height = total_height;
                dvui.refresh(null, @src(), null);
            }
            var picked: ?PaletteAction = null;
            {
                var list = theme.overlayScroll(@src(), .{}, .{
                    .expand = .both,
                    .padding = .{ .x = 6, .w = 6, .y = 4 },
                    .color_fill = fill(theme.colors.raised),
                    .label = .{ .text = "Quick Open results" },
                });
                defer list.deinit();
                if (items.len == 0) {
                    dvui.labelNoFmt(@src(), palette_feedback orelse emptyPalette(model, mode, search_text, changed), .{}, .{
                        .font = theme.uiFont(.body, 13),
                        .color_text = fill(theme.colors.muted),
                        .role = .status,
                    });
                } else {
                    palette_selection = @min(if (step < 0) palette_selection -| 1 else palette_selection + @intFromBool(step > 0), items.len - 1);
                    while (items[palette_selection].action == null) {
                        if (step < 0 and palette_selection > 0) palette_selection -= 1 else if (step >= 0 and palette_selection + 1 < items.len) palette_selection += 1 else break;
                    }
                    if (enter) picked = items[palette_selection].action;
                    for (items, 0..) |item, index| {
                        if (item.section) |title| sectionLabelIndexed(@src(), title, index);
                        if (paletteRow(@src(), item, index, index == palette_selection, step != 0)) picked = item.action;
                    }
                }
            }
            var footer = dvui.box(@src(), .{ .dir = .horizontal }, .{
                .expand = .horizontal,
                .min_size_content = .height(29),
                .padding = .{ .x = 16, .w = 16 },
                .border = .{ .y = 1 },
                .label = .{ .text = "Up and Down navigate, Return opens, Escape closes" },
            });
            defer footer.deinit();
            smallGlyph(@src(), .previous, theme.colors.faint, 11);
            smallGlyph(@src(), .next, theme.colors.faint, 11);
            paletteHint(@src(), "Navigate");
            smallGlyph(@src(), .enter, theme.colors.faint, 11);
            paletteHint(@src(), "Open");
            paletteHint(@src(), "Esc");
            paletteHint(@src(), "Close");
            if (picked) |action| activatePaletteItem(action);
        }

        fn paletteHint(src: std.builtin.SourceLocation, text: []const u8) void {
            dvui.labelNoFmt(src, text, .{}, .{
                .id_extra = std.hash.Wyhash.hash(0, text),
                .gravity_y = 0.5,
                .padding = .{ .x = 3, .w = if (std.mem.eql(u8, text, "Esc")) 0 else 13 },
                .font = theme.uiFont(.body, 11),
                .color_text = fill(theme.colors.faint),
                .role = .none,
            });
        }

        fn paletteText() []const u8 {
            return palette_query[0 .. std.mem.indexOfScalar(u8, &palette_query, 0) orelse palette_query.len];
        }

        fn requestPaletteSymbols(scope: SymbolScope, text: []const u8) void {
            palette_feedback = Host.quickSymbols(scope, text);
            palette_symbol_scope = if (palette_feedback == null) scope else null;
        }

        fn paletteItems(a: std.mem.Allocator, model: Model, mode: PaletteMode, query: []const u8, changed: bool) ![]const PaletteItem {
            var items: std.ArrayList(PaletteItem) = .empty;
            switch (mode) {
                .files => {
                    const active_index = for (model.files, 0..) |doc, i| {
                        if (doc.id == model.active) break i;
                    } else 0;
                    for (0..model.files.len) |i| {
                        const doc = model.files[if (i == 0) active_index else if (i <= active_index) i - 1 else i];
                        if (query.len != 0 and std.ascii.indexOfIgnoreCase(doc.path, query) == null) continue;
                        try items.append(a, .{
                            .title = doc.name,
                            .detail = if (!std.fs.path.isAbsolute(doc.path)) std.fs.path.dirname(doc.path) orelse "" else "",
                            .section = if (items.items.len == 0) "OPEN EDITORS" else null,
                            .file_path = doc.path,
                            .action = .{ .document = doc.id },
                        });
                        if (items.items.len == 60) return items.items;
                    }
                    const opened = items.items.len;
                    if (query.len == 0) {
                        for (model.tree) |row| {
                            if (row.kind != .file or openPath(model.files, row.path)) continue;
                            try items.append(a, filePaletteItem(.{ .path = row.path, .line = 1, .column = 1, .preview = "", .filename = true }, items.items.len == opened));
                            if (items.items.len == 60) break;
                        }
                    } else if (!changed) {
                        for (model.quick_matches) |location| {
                            if (openPath(model.files, location.path)) continue;
                            try items.append(a, filePaletteItem(location, items.items.len == opened));
                            if (items.items.len == 60) break;
                        }
                    }
                },
                .commands => for (Host.paletteEntries(a, query)) |entry| {
                    try items.append(a, .{
                        .title = entry.command.title,
                        .detail = entry.disabled orelse "",
                        .action = if (entry.disabled == null) .{ .command = entry.command.registration } else null,
                    });
                },
                .document_symbols, .workspace_symbols => {
                    const scope: SymbolScope = if (mode == .document_symbols) .document else .workspace;
                    if (palette_symbol_scope == scope and model.language.symbol_scope == scope and
                        !(scope == .workspace and changed))
                    {
                        for (model.language.rows) |row| {
                            if (scope == .document and std.ascii.indexOfIgnoreCase(row.title, query) == null) continue;
                            try items.append(a, .{ .title = row.title, .action = .{ .symbol = row.index } });
                        }
                    }
                },
                .line => if (std.fmt.parseUnsigned(usize, query, 10)) |line| {
                    if (line != 0 and line <= model.line_count)
                        try items.append(a, .{ .title = format("Go to line {d}", .{line}), .action = .{ .line = line } });
                } else |_| {},
            }
            return items.items;
        }

        fn activatePaletteItem(action: PaletteAction) void {
            const success = switch (action) {
                .command => |command| {
                    palette_pending = .{ .command = command };
                    dvui.refresh(null, @src(), null);
                    return;
                },
                .document => |id| activated: {
                    Host.activate(id);
                    break :activated true;
                },
                .file => |location| Host.goTo(location),
                .symbol => |index| Host.chooseLanguageResult(index),
                .line => |number| Host.goToLine(number),
            };
            if (success) {
                editor_page = .document;
                editor.reveal = true;
                focus.region = .editor;
            }
            closePalette();
            dvui.refresh(null, @src(), null);
        }

        fn drawPrompt() void {
            var modal = dvui.floatingWindow(@src(), .{ .modal = true, .stay_above_parent_window = true }, .{ .min_size_content = .{ .w = 320, .h = 114 }, .label = .{ .text = "Unsaved changes" } });
            defer modal.deinit();
            heading("Save changes before closing?");
            label("Unsaved documents will be lost if you discard them.");
            var bar = dvui.box(@src(), .{ .dir = .horizontal }, .{});
            defer bar.deinit();
            if (dvui.button(@src(), "Cancel", .{}, .{ .tab_index = 0 })) Host.confirm(.cancel);
            if (dvui.button(@src(), "Discard", .{}, .{ .tab_index = 1 })) Host.confirm(.discard);
            if (dvui.button(@src(), "Save", .{}, .{ .tab_index = 2 })) Host.confirm(.save);
        }

        fn drawReloadPrompt() void {
            var modal = dvui.floatingWindow(@src(), .{ .modal = true, .stay_above_parent_window = true }, .{
                .min_size_content = .{ .w = 365, .h = 114 },
                .label = .{ .text = "Reload From Disk" },
            });
            defer modal.deinit();
            heading("Reload this document from disk?");
            label("Reload replaces the contents of the editor.");
            var buttons = dvui.box(@src(), .{ .dir = .horizontal }, .{});
            defer buttons.deinit();
            if (dvui.button(@src(), "Cancel", .{}, .{ .tab_index = 0 })) Host.confirm(.cancel);
            if (dvui.button(@src(), "Reload", .{}, .{ .tab_index = 1 })) Host.confirm(.discard);
        }

        fn drawRecoveryPrompt(message: []const u8) void {
            var modal = dvui.floatingWindow(@src(), .{ .modal = true, .stay_above_parent_window = true }, .{ .min_size_content = .{ .w = 405, .h = 114 }, .label = .{ .text = "Recover unsaved changes" } });
            defer modal.deinit();
            heading("Recover unsaved changes");
            label(message);
            var bar = dvui.box(@src(), .{ .dir = .horizontal }, .{});
            defer bar.deinit();
            if (dvui.button(@src(), "Cancel", .{}, .{ .tab_index = 0 })) Host.resolveRecovery(.cancel);
            if (dvui.button(@src(), "Discard Snapshot", .{}, .{ .tab_index = 1 })) Host.resolveRecovery(.discard);
            if (dvui.button(@src(), "Restore to Editor", .{}, .{ .tab_index = 2 })) Host.resolveRecovery(.save);
        }

        fn drawBuildApproval(approval: BuildApproval, root: []const u8) void {
            const title = if (approval.extension_task != null) "Confirm Extension Build" else if (approval.trust_required) "Confirm Workspace Build" else "Unsaved Workspace Files";
            var modal = dvui.floatingWindow(@src(), .{ .modal = true, .stay_above_parent_window = true }, .{
                .min_size_content = .{ .w = 510, .h = if (approval.trust_required or approval.extension_task != null) 170 else 108 },
                .label = .{ .text = title },
            });
            defer modal.deinit();
            dvui.labelNoFmt(@src(), title, .{}, .{ .font = .theme(.heading) });
            if (approval.extension_task) |id| shapedLabel(@src(), format("Requested by  {s}", .{id}), .{});
            if (approval.trust_required or approval.extension_task != null) {
                shapedLabel(@src(), format("Executable  {s}", .{approval.executable}), .{});
                shapedLabel(@src(), format("Working directory  {s}", .{root}), .{});
                const step = if (approval.task == .build) "" else format(" {s}", .{@tagName(approval.task)});
                dvui.labelNoFmt(@src(), format("Arguments  build -j2{s}", .{step}), .{}, .{});
                const timeout = if (approval.timeout_seconds == 0) "No build timeout" else format("Timeout  {d} seconds", .{approval.timeout_seconds});
                dvui.labelNoFmt(@src(), timeout, .{}, .{});
                dvui.labelNoFmt(@src(), "The Zig task can run workspace code with your account.", .{}, .{});
            }
            if (approval.unsaved != 0) {
                const message = if (approval.unsaved == 1) "One workspace file has unsaved edits." else format("{d} workspace files have unsaved edits.", .{approval.unsaved});
                dvui.labelNoFmt(@src(), message, .{}, .{});
            }
            var buttons = dvui.box(@src(), .{ .dir = .horizontal }, .{});
            defer buttons.deinit();
            var cancel_data: dvui.WidgetData = undefined;
            if (dvui.button(@src(), "Cancel", .{}, .{ .tab_index = 1, .data_out = &cancel_data })) Host.confirmBuild(.cancel);
            const saved = if (approval.unsaved == 0) format("Run Zig {s}", .{approval.task.name()}) else format("{s} Saved Files", .{approval.task.name()});
            if (dvui.button(@src(), saved, .{}, .{ .tab_index = 2 })) Host.confirmBuild(.saved);
            if (approval.unsaved != 0 and dvui.button(@src(), format("Save and {s}", .{approval.task.name()}), .{}, .{ .tab_index = 3 })) Host.confirmBuild(.save);
            if (!build_prompt_visible or dvui.focusedSubwindowId() != modal.data().id) {
                dvui.focusSubwindow(modal.data().id, null);
                dvui.focusWidget(cancel_data.id, modal.data().id, null);
            }
        }

        fn drawExtensionConsent(approval: ui_mod.extensions.Consent) void {
            const title = "Run Trusted Local Extension";
            var modal = dvui.floatingWindow(@src(), .{ .modal = true, .stay_above_parent_window = true }, .{
                .min_size_content = .{ .w = 530, .h = 180 },
                .label = .{ .text = title },
            });
            defer modal.deinit();
            dvui.labelNoFmt(@src(), title, .{}, .{ .font = .theme(.heading) });
            shapedLabel(@src(), format("{s} · {s} {s}", .{ approval.name, approval.id, approval.version }), .{});
            shapedLabel(@src(), format("Executable  {s}", .{approval.executable}), .{});
            shapedLabel(@src(), format("Workspace  {s}", .{approval.workspace_name}), .{});
            label("The executable runs with your account’s OS permissions.");
            for (approval.permissions, 0..) |permission, index| {
                shapedLabel(@src(), ui_mod.extensions.permissionLabel(permission), .{ .id_extra = index });
            }
            var buttons = dvui.box(@src(), .{ .dir = .horizontal }, .{});
            defer buttons.deinit();
            var cancel_data: dvui.WidgetData = undefined;
            if (dvui.button(@src(), "Cancel", .{}, .{ .tab_index = 1, .data_out = &cancel_data })) Host.confirmExtension(false);
            if (dvui.button(@src(), "Trust and Run", .{}, .{ .tab_index = 2 })) Host.confirmExtension(true);
            if (!extension_prompt_visible or dvui.focusedSubwindowId() != modal.data().id) {
                dvui.focusSubwindow(modal.data().id, null);
                dvui.focusWidget(cancel_data.id, modal.data().id, null);
            }
        }

        fn drawExtensionTasks(tasks: []const ui_mod.extensions.TaskOffer, source: ?[]const u8) void {
            var modal = dvui.floatingWindow(@src(), .{ .modal = true, .stay_above_parent_window = true }, .{
                .min_size_content = .{ .w = 400, .h = 180 },
                .label = .{ .text = "Extension Tasks" },
            });
            defer modal.deinit();
            heading("Extension Tasks");
            if (source) |id| shapedLabel(@src(), id, .{});
            var rows = theme.overlayScroll(@src(), .{}, .{ .expand = .both });
            defer rows.deinit();
            for (tasks, 0..) |item, index| {
                if (!namedButton(@src(), item.label, .{
                    .id_extra = index,
                    .tab_index = @intCast(index + 1),
                    .expand = .horizontal,
                    .label = .{ .text = item.label },
                })) continue;
                Host.selectExtensionTask(index);
                return;
            }
            if (dvui.button(@src(), "Cancel", .{}, .{ .tab_index = 17 })) Host.dismissExtensionTasks();
        }

        fn extensionNotice(notice: ui_mod.extensions.Notice) []const u8 {
            const severity = switch (notice.severity) {
                .information => "Information",
                .warning => "Warning",
                .@"error" => "Error",
            };
            return format("{s} · {s} · {s}", .{ notice.owner, severity, notice.text });
        }

        fn anchorButton(src: std.builtin.SourceLocation, region: ui.Region, caption: []const u8, index: u16) bool {
            var button: dvui.ButtonWidget = undefined;
            button.init(src, .{}, .{
                .tab_index = index,
                .label = .{ .text = caption },
                .gravity_y = 0.5,
                .padding = if (region == .status) .{ .x = 5, .w = 5, .y = 2, .h = 2 } else null,
                .margin = if (region == .status) .{} else null,
            });
            defer button.deinit();
            anchors.set(region, button.data().id);
            button.processEvents();
            button.drawBackground();
            dvui.labelNoFmt(@src(), caption, .{}, .{ .gravity_y = 0.5, .role = .none, .padding = .{} });
            button.drawFocus();
            return button.clicked();
        }
    };
}

// macOS's default double-click interval.
const double_click_ns = 500 * std.time.ns_per_ms;

fn dvuiRect(rect: ui.Rect) dvui.Rect {
    return .{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h };
}

fn fill(value: dvui.Color) dvui.ColorOrGradient {
    return .{ .color = value };
}

fn regionBox(src: std.builtin.SourceLocation, title: []const u8, rect: ui.Rect, surface: dvui.Color, padding: dvui.Rect, border: dvui.Rect) *dvui.BoxWidget {
    return dvui.box(src, .{ .dir = .vertical }, .{
        .rect = dvuiRect(rect),
        .padding = padding,
        .border = border,
        .background = true,
        .color_fill = fill(surface),
        .label = .{ .text = title },
        .role = .group,
    });
}

fn label(text: []const u8) void {
    dvui.labelNoFmt(@src(), text, .{}, .{});
}

fn statusLabel(src: std.builtin.SourceLocation, text: []const u8) void {
    shapedLabel(src, text, .{
        .gravity_y = 0.5,
        .padding = .{ .x = 6, .w = 6 },
        .font = theme.uiFont(.body, 12),
        .color_text = fill(theme.colors.muted),
    });
}

fn statusProblemsButton(errors: usize, warnings: usize, notes: usize, data: *dvui.WidgetData) bool {
    var button: dvui.ButtonWidget = undefined;
    button.init(@src(), .{}, .{
        .label = .{ .text = format("Show Problems: {d} errors, {d} warnings, {d} notes", .{ errors, warnings, notes }) },
        .data_out = data,
        .tab_index = 4,
        .gravity_y = 0.5,
        .padding = .{ .x = 5, .w = 5, .y = 3, .h = 3 },
        .margin = .{},
        .border = .{},
        .corners = .all(4),
        .color_fill = fill(theme.colors.chrome),
        .color_fill_hover = fill(theme.colors.hover),
    });
    defer button.deinit();
    button.processEvents();
    button.drawBackground();
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both, .role = .none });
    for ([_]usize{ errors, warnings, notes }, [_]Icon{ .error_circle, .problems, .info }, [_]dvui.Color{ theme.colors.error_text, theme.colors.warning, theme.colors.info }, 0..) |count, icon, color, index| {
        var pair = dvui.box(@src(), .{ .dir = .horizontal }, .{
            .id_extra = index,
            .gravity_y = 0.5,
            .padding = .{ .w = if (index < 2) 5 else 0 },
            .role = .none,
        });
        smallGlyph(@src(), icon, if (count > 0) color else theme.colors.muted, 12);
        dvui.labelNoFmt(@src(), format("{d}", .{count}), .{}, .{
            .gravity_y = 0.5,
            .padding = .{ .x = 2 },
            .font = theme.uiFont(.body, 11),
            .color_text = fill(theme.colors.muted),
            .role = .none,
        });
        pair.deinit();
    }
    row.deinit();
    button.drawFocus();
    return button.clicked();
}

fn statusButton(src: std.builtin.SourceLocation, caption: []const u8, title: []const u8, index: u16, data_out: ?*dvui.WidgetData) bool {
    return dvui.button(src, caption, .{}, .{
        .label = .{ .text = title },
        .data_out = data_out,
        .tab_index = index,
        .gravity_y = 0.5,
        .font = theme.uiFont(.body, 12),
        .padding = .{ .x = 5, .w = 5, .y = 4, .h = 4 },
        .margin = .{},
        .border = .{},
        .color_fill = fill(theme.colors.chrome),
        .color_text = fill(theme.colors.muted),
    });
}

fn inspectorHeading(src: std.builtin.SourceLocation, text: []const u8) void {
    trackedLabel(src, tryUpper(text), 0.06, .{
        .expand = .horizontal,
        .font = theme.uiFont(.heading, 11),
        .color_text = fill(theme.colors.muted),
        .padding = .{ .y = 8, .h = 5 },
        .border = .{ .y = 1 },
        .label = .{ .text = text },
    });
}

fn inspectorFact(src: std.builtin.SourceLocation, caption: []const u8, value: []const u8, direction: LabelDirection) void {
    var row = dvui.box(src, .{ .dir = .horizontal }, .{ .expand = .horizontal });
    defer row.deinit();
    dvui.labelNoFmt(@src(), caption, .{}, .{
        .min_size_content = .{ .w = 61 },
        .font = theme.uiFont(.body, 12),
        .color_text = fill(theme.colors.muted),
        .role = .none,
    });
    shapedLabelWithDirection(@src(), value, .{
        .font = theme.uiFont(if (direction == .file_name) .mono else .body, 12),
        .label = .{ .text = format("{s}: {s}", .{ caption, value }) },
    }, direction);
}

fn tryUpper(text: []const u8) []const u8 {
    return std.ascii.allocUpperString(dvui.currentWindow().arena(), text) catch text;
}

fn sectionLabel(src: std.builtin.SourceLocation, text: []const u8) void {
    sectionLabelIndexed(src, text, 0);
}

fn sectionLabelIndexed(src: std.builtin.SourceLocation, text: []const u8, id: usize) void {
    const options: dvui.Options = .{
        .id_extra = id,
        .padding = .{ .x = 14, .y = 7, .h = 4 },
        .font = theme.uiFont(.heading, 11),
        .color_text = fill(theme.colors.muted),
    };
    if (shaping.needsShaping(text)) return shapedLabelWithDirection(src, text, options, .file_name);
    trackedLabel(src, text, 0.06, options);
}

fn drawPaletteModes(active: PaletteMode, width: f32) ?PaletteMode {
    var bar = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .expand = .horizontal,
        .min_size_content = .height(31),
        .padding = .{ .x = 9, .w = 6 },
        .label = .{ .text = "Quick Open modes" },
        .role = .group,
    });
    defer bar.deinit();
    for (std.enums.values(PaletteMode), 0..) |mode, index| {
        const current = active == mode;
        const caption = if (width < 540) switch (mode) {
            .files => "Files",
            .commands => "Commands",
            .document_symbols => "File symbols",
            .workspace_symbols => "Workspace symbols",
            .line => "Line",
        } else mode.caption();
        var data: dvui.WidgetData = undefined;
        const clicked = dvui.button(@src(), caption, .{}, .{
            .data_out = &data,
            .id_extra = index,
            .tab_index = 2,
            .gravity_y = 0.5,
            .padding = .{ .x = 7, .w = 7, .y = 3, .h = 3 },
            .margin = .{ .x = 2, .w = 2 },
            .font = theme.uiFont(.body, 11),
            .corners = .all(12),
            .color_fill = fill(if (current) theme.colors.accent_soft else theme.colors.raised),
            .color_text = fill(if (current) theme.colors.accent_text else theme.colors.muted),
            .color_border = fill(if (current) theme.colors.accent else theme.colors.border),
            .border = .all(1),
        });
        if (data.accesskit_node()) |node| dvui.AccessKit.nodeSetSelected(node, current);
        if (clicked) return mode;
    }
    return null;
}

fn openPath(files: []const File, path: []const u8) bool {
    for (files) |file| if (std.mem.eql(u8, file.path, path)) return true;
    return false;
}

fn filePaletteItem(location: ui_mod.work_loop.Location, first: bool) PaletteItem {
    return .{
        .title = std.fs.path.basename(location.path),
        .detail = std.fs.path.dirname(location.path) orelse "",
        .section = if (first) "WORKSPACE FILES" else null,
        .file_path = location.path,
        .action = .{ .file = location },
    };
}

fn emptyPalette(model: Model, mode: PaletteMode, query: []const u8, changed: bool) []const u8 {
    return switch (mode) {
        .files => if (model.workspace == null) "Open a workspace to search for files." else if (changed and query.len != 0)
            "Searching filenames…"
        else if (query.len == 0) "No files to show." else model.quick_status,
        .commands => "No matching commands.",
        .document_symbols => if (changed or model.language.pending) "Waiting for document symbols…" else "No matching document symbols.",
        .workspace_symbols => if (query.len == 0) "Enter a workspace symbol name." else if (changed or model.language.pending)
            "Searching workspace symbols…"
        else
            "No matching workspace symbols.",
        .line => if (model.active == null) "Open a file to go to a line." else format("Enter a line from 1 to {d}.", .{model.line_count}),
    };
}

fn drawShapedQuery(query: *dvui.TextEntryWidget) void {
    const text = query.textGet();
    if (!shaping.needsShaping(text)) return;
    const field = query.data().contentRectScale();
    const focused = dvui.focusedWidgetId() == query.data().id;
    const selection = query.textLayout.selectionGet(text.len);
    const size = query.data().options.fontGet().size / theme.cap_height_fraction;
    const shaped = shaping.Line.fileName(text, size * field.s) catch return;
    defer shaped.deinit();
    // Keep DVUI's text entry for editing and AX value. Use Core Text for the
    // visible query so that mixed-direction search terms compose like paths.
    const clip = dvui.clip(field.r);
    defer dvui.clipSet(clip);
    field.r.fill(.square, .{ .color = fill(theme.colors.sunken) });
    const caret = shaped.caret(selection.cursor);
    const inset = 4 * field.s;
    const scroll = @max(0, caret - field.r.w + 2 * inset);
    var text_rect = field;
    text_rect.r.x += inset - scroll;
    if (!selection.empty()) {
        const ranges = shaped.boxes(dvui.currentWindow().arena(), selection.start, selection.end) catch &.{};
        for (ranges) |range| {
            const rect: dvui.Rect.Physical = .{ .x = text_rect.r.x + range.left + 2, .y = field.r.y + inset, .w = range.right - range.left, .h = field.r.h - 2 * inset };
            rect.fill(.square, .{ .color = fill(theme.colors.selection) });
        }
    }
    shaped.draw(text_rect, theme.colors.text) catch return;
    if (focused) {
        const caret_rect: dvui.Rect.Physical = .{ .x = text_rect.r.x + caret + 2, .y = field.r.y + inset, .w = field.s, .h = field.r.h - 2 * inset };
        caret_rect.fill(.square, .{ .color = fill(theme.colors.accent) });
        dvui.wantTextInput(caret_rect.toNatural());
    }
}

fn paletteRow(src: std.builtin.SourceLocation, item: PaletteItem, index: usize, selected: bool, keyboard_move: bool) bool {
    const disabled = item.action == null;
    const title = if (item.detail.len == 0) item.title else format("{s}, {s}", .{ item.title, item.detail });
    var button: dvui.ButtonWidget = undefined;
    button.init(src, .{}, .{
        .id_extra = index,
        .expand = .horizontal,
        .min_size_content = .height(theme.palette_row_height),
        .padding = .{ .x = 8, .w = 6 },
        .margin = .{},
        .tab_index = if (disabled) 0 else 3,
        .label = .{ .text = title },
        .role = if (disabled) .group else .button,
        .color_fill = fill(if (selected and !disabled) theme.colors.accent_soft else theme.colors.raised),
        .color_fill_hover = fill(if (selected) theme.colors.accent_soft else theme.colors.hover),
    });
    defer button.deinit();
    if (!disabled) button.processEvents();
    button.drawBackground();
    if (button.data().accesskit_node()) |node| {
        dvui.AccessKit.nodeSetSelected(node, selected);
        if (disabled) dvui.AccessKit.nodeSetDisabled(node);
    }
    if (selected and keyboard_move) dvui.scrollTo(.{ .screen_rect = button.data().rectScale().r });
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both });
    defer row.deinit();
    if (item.file_path) |path| fileGlyph(@src(), path, file_icon_size);
    shapedLabelWithDirection(@src(), short(item.title, 73), .{
        .role = .none,
        .padding = .{ .x = if (item.file_path != null) 7 else 0, .w = 7 },
        .font = theme.uiFont(.body, 13),
        .color_text = fill(if (disabled) theme.colors.muted else theme.colors.text),
        .gravity_y = 0.5,
    }, if (item.file_path != null) .file_name else .natural);
    if (item.detail.len != 0) shapedLabelWithDirection(@src(), short(item.detail, 70), .{
        .role = .none,
        .padding = .{},
        .font = theme.uiFont(.body, 11),
        .color_text = fill(theme.colors.muted),
        .gravity_y = 0.5,
    }, if (item.file_path != null) .file_name else .natural);
    button.drawFocus();
    return button.clicked();
}

const FileRowOptions = struct {
    detail: []const u8 = "",
    dirty: bool = false,
    depth: u8 = 0,
    folder: bool = false,
    expanded: bool = false,
    selected: bool = false,
    data_out: ?*dvui.WidgetData = null,
    open_editor: bool = false,
};

fn fileRow(src: std.builtin.SourceLocation, id: usize, name: []const u8, path: []const u8, opts: FileRowOptions) bool {
    const action = if (opts.folder) (if (opts.expanded) "Collapse" else "Expand") else "Open";
    const accessibility = format("{s} {s}{s}{s}{s}", .{
        action, name, if (opts.detail.len != 0) ", " else "", opts.detail, if (opts.dirty) ", unsaved" else "",
    });
    var button: dvui.ButtonWidget = undefined;
    button.init(src, .{}, .{
        .id_extra = id,
        .data_out = opts.data_out,
        .expand = .horizontal,
        .tab_index = 1,
        .min_size_content = .height(theme.tree_row_height),
        .margin = .{},
        .padding = .{ .x = if (opts.open_editor) 22 else 6 + @as(f32, @floatFromInt(opts.depth)) * 12, .w = 4 },
        .corners = .square,
        .color_fill = fill(if (!opts.selected) theme.colors.sidebar else if (opts.open_editor) theme.colors.hover else theme.colors.accent_soft),
        .color_fill_hover = fill(if (opts.selected and !opts.open_editor) theme.colors.accent_soft else theme.colors.hover),
        .label = .{ .text = accessibility },
    });
    defer button.deinit();
    button.processEvents();
    button.drawBackground();
    if (opts.selected and !opts.open_editor) {
        const bounds = button.data().borderRectScale();
        dvui.Rect.Physical.fill(.{ .x = bounds.r.x, .y = bounds.r.y, .w = 2 * bounds.s, .h = bounds.r.h }, .square, .{ .color = fill(theme.colors.accent) });
    }
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both });
    defer row.deinit();
    if (opts.folder) {
        smallGlyph(@src(), if (opts.expanded) .down else .right, theme.colors.faint, 12);
        var widget = dvui.overlay(@src(), .{ .min_size_content = .{ .w = file_icon_size, .h = file_icon_size }, .gravity_y = 0.5, .role = .none });
        icons.drawFolder(widget.data().contentRectScale(), name, opts.expanded, file_icons.colorful, file_icons.dark);
        widget.deinit();
    } else {
        if (!opts.open_editor) _ = dvui.spacer(@src(), .{ .min_size_content = .width(12) });
        fileGlyph(@src(), path, file_icon_size);
    }
    const caption = short(name, if (opts.open_editor) 25 else 33);
    shapedLabelWithDirection(@src(), caption, .{
        .role = .none,
        .padding = .{ .x = 6, .w = 4 },
        .font = theme.uiFont(.body, 12),
        .color_text = fill(theme.colors.text),
        .gravity_y = 0.5,
    }, .file_name);
    if (opts.detail.len != 0) shapedLabelWithDirection(@src(), short(opts.detail, 19), .{
        .role = .none,
        .padding = .{},
        .font = theme.uiFont(.body, 11),
        .color_text = fill(theme.colors.faint),
        .gravity_y = 0.5,
    }, .file_name);
    button.drawFocus();
    return button.clicked();
}

fn closeTabButton(src: std.builtin.SourceLocation, title: []const u8, tab: *dvui.ButtonWidget, active: bool, marked: bool, external: bool) bool {
    const point = dvui.currentWindow().mouse_pt;
    const tab_hovered = tab.data().borderRectScale().r.contains(point);
    const background = if (active) theme.colors.editor else if (tab_hovered) theme.colors.hover else theme.colors.chrome;
    var button: dvui.ButtonWidget = undefined;
    button.init(src, .{}, .{
        .label = .{ .text = title },
        .tab_index = 2,
        .gravity_y = 0.5,
        .min_size_content = .{ .w = 13, .h = 13 },
        .padding = .all(4.5),
        .margin = .{},
        .corners = .all(4),
        .border = .{},
        .color_fill = fill(background),
        .color_fill_hover = fill(theme.colors.hover),
    });
    defer button.deinit();
    button.processEvents();
    button.drawBackground();
    const bounds = button.data().contentRectScale();
    const show_close = button.focused() or button.data().borderRectScale().r.contains(point) or (!marked and (active or tab_hovered));
    if (show_close) {
        icons.draw(bounds, .close, fill(theme.colors.muted));
    } else if (marked) {
        const center = bounds.r.center();
        const radius = 4 * bounds.s;
        dvui.Rect.Physical.fill(.{ .x = center.x - radius, .y = center.y - radius, .w = 2 * radius, .h = 2 * radius }, .round(radius), .{
            .color = fill(if (external) theme.colors.warning else theme.colors.muted),
        });
    }
    button.drawFocus();
    return button.clicked();
}

fn openEditorClose(src: std.builtin.SourceLocation, title: []const u8, row: dvui.Rect.Physical, dirty: bool, selected: bool) bool {
    const hovering = row.contains(dvui.currentWindow().mouse_pt);
    var control: dvui.ButtonWidget = undefined;
    control.init(src, .{}, .{
        .label = .{ .text = title },
        .tab_index = 1,
        .gravity_y = 0.5,
        .min_size_content = .{ .w = 12, .h = 12 },
        .padding = .all(4),
        .margin = .{},
        .border = .{},
        .corners = .all(4),
        .color_fill = fill(if (hovering or selected) theme.colors.hover else theme.colors.sidebar),
        .color_fill_hover = fill(theme.colors.raised),
    });
    defer control.deinit();
    control.processEvents();
    control.drawBackground();
    const rect = control.data().contentRectScale();
    if (hovering or control.focused()) {
        icons.draw(rect, .close, fill(theme.colors.muted));
    } else if (dirty) {
        const center = rect.r.center();
        const radius = 4 * rect.s;
        dvui.Rect.Physical.fill(.{ .x = center.x - radius, .y = center.y - radius, .w = 2 * radius, .h = 2 * radius }, .round(radius), .{ .color = fill(theme.colors.muted) });
    }
    control.drawFocus();
    return control.clicked();
}

fn explorerLabel(src: std.builtin.SourceLocation, text: []const u8, depth: u8, id: usize) void {
    shapedLabel(src, text, .{ .id_extra = id, .color_text = fill(theme.colors.muted), .margin = .{ .x = @as(f32, @floatFromInt(depth)) * 9, .y = 4 } });
}

fn namedButton(src: std.builtin.SourceLocation, text: []const u8, opts: dvui.Options) bool {
    return namedButtonWithFile(src, text, opts, null, "");
}

const LabelDirection = enum { natural, file_name };

fn namedButtonWithFile(src: std.builtin.SourceLocation, text: []const u8, opts: dvui.Options, file_path: ?[]const u8, detail: []const u8) bool {
    if (file_path == null and opts.expand != .horizontal and !shaping.needsShaping(text)) return dvui.button(src, text, .{}, opts);
    var button: dvui.ButtonWidget = undefined;
    button.init(src, .{}, opts);
    defer button.deinit();
    button.processEvents();
    button.drawBackground();
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both, .role = .none });
    if (file_path) |path| {
        fileGlyph(@src(), path, file_icon_size);
        _ = dvui.spacer(@src(), .{ .min_size_content = .width(5) });
    }
    var labels = dvui.box(@src(), .{}, .{ .gravity_y = 0.5, .role = .none });
    shapedLabelWithDirection(@src(), text, .{ .role = .none, .padding = .{}, .color_text = button.style().color(.text) }, if (file_path == null) .natural else .file_name);
    if (detail.len != 0) shapedLabel(@src(), detail, .{
        .role = .none,
        .padding = .{},
        .font = theme.uiFont(.body, 11),
        .color_text = fill(theme.colors.muted),
    });
    labels.deinit();
    row.deinit();
    button.drawFocus();
    return button.clicked();
}

fn compactDropdown(src: std.builtin.SourceLocation, title: []const u8, entries: []const []const u8, choice: *usize, index: u16, kind: enum { standard, task, source }) void {
    const task = kind == .task;
    const source = kind == .source;
    var dropdown: dvui.DropdownWidget = undefined;
    dropdown.init(src, .{ .selected_index = choice.* }, .{
        .tab_index = index,
        .label = .{ .text = title },
        .gravity_y = 0.5,
        .min_size_content = .height(if (task) 28 else 22),
        .font = theme.uiFont(if (task) .mono else .body, 12),
        .padding = .{ .x = if (source) 4 else 7, .w = if (source) 4 else 7 },
        .margin = .{ .x = if (source) 4 else 0, .w = if (task or source) 0 else 4 },
        .corners = if (task) .{ .tl = .round(5), .bl = .round(5) } else .all(4),
        .border = if (task) .{} else .all(1),
        .color_border = fill(theme.colors.border),
        .color_fill = fill(if (source and choice.* != 0) theme.colors.accent_soft else if (task) theme.colors.raised else theme.colors.panel),
    });
    defer dropdown.deinit();
    // The native build disables TinyVG. Supply the caption here so DVUI's
    // default triangle icon does not fall back to its name on screen.
    var caption = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_y = 0.5, .role = .none });
    if (task) {
        smallGlyph(@src(), .hammer, theme.colors.muted, 14);
        _ = dvui.spacer(@src(), .{ .min_size_content = .width(5) });
    }
    if (source) {
        smallGlyph(@src(), .filter, if (choice.* == 0) theme.colors.muted else theme.colors.accent_text, 14);
    } else {
        dvui.labelNoFmt(@src(), entries[choice.*], .{}, .{
            .font = theme.uiFont(if (task) .mono else .body, 12),
            .role = .none,
            .gravity_y = 0.5,
            .padding = .{},
            .margin = .{ .w = 6 },
        });
        smallGlyph(@src(), .down, theme.colors.muted, 10);
    }
    caption.deinit();
    if (dropdown.dropped()) {
        for (entries, 0..) |entry, item| {
            if (dropdown.addChoiceLabel(entry)) choice.* = item;
        }
    }
}

fn compactQuery(src: std.builtin.SourceLocation, buffer: []u8, width: f32, name: []const u8, placeholder: []const u8, tab_index: u16) *dvui.TextEntryWidget {
    const query = dvui.textEntry(src, .{
        .text = .{ .buffer = buffer },
        .placeholder = placeholder,
    }, .{
        .gravity_y = 0.5,
        .min_size_content = .{ .w = width, .h = 16 },
        .font = theme.uiFont(.body, 12),
        .tab_index = tab_index,
        .corners = .all(4),
        .padding = .{ .x = 6, .w = 6, .y = 3, .h = 3 },
        .margin = .{},
        .color_fill = fill(theme.colors.editor),
        .label = .{ .text = name },
    });
    drawShapedQuery(query);
    return query;
}

fn editorIcon(src: std.builtin.SourceLocation, title: []const u8, icon: Icon, enabled: bool, rect_out: ?*dvui.Rect.Physical) bool {
    var button: dvui.ButtonWidget = undefined;
    button.init(src, .{ .grayed = !enabled }, .{
        .label = .{ .text = title },
        .tab_index = if (enabled) 2 else null,
        .gravity_y = 0.5,
        .min_size_content = .{ .w = 14, .h = 14 },
        .padding = .all(5),
        .corners = .all(4),
        .border = .{},
        .margin = .{ .x = 1 },
        .background = enabled,
        .color_fill = fill(theme.colors.editor),
        .color_fill_hover = fill(theme.colors.hover),
        .color_text = fill(theme.colors.muted),
    });
    if (enabled) {
        button.processEvents();
    } else if (button.data().accesskit_node()) |node| {
        dvui.AccessKit.nodeSetDisabled(node);
    }
    button.drawBackground();
    icons.draw(button.data().contentRectScale(), icon, button.style().color(.text));
    if (enabled) button.drawFocus();
    const hit = button.data().borderRectScale().r;
    if (rect_out) |out| out.* = hit;
    const clicked = enabled and button.clicked();
    button.deinit();
    dvui.tooltip(src, .{ .active_rect = hit, .position = .vertical }, "{s}", .{title}, .{ .id_extra = 1 });
    return clicked;
}

fn chromeIcon(src: std.builtin.SourceLocation, title: []const u8, icon: Icon, index: u16) bool {
    return workbenchIcon(src, title, icon, index, theme.colors.chrome, null);
}

fn workbenchIcon(src: std.builtin.SourceLocation, title: []const u8, icon: Icon, index: u16, surface: dvui.Color, data: ?*dvui.WidgetData) bool {
    return glyphButton(src, icon, .{
        .label = .{ .text = title },
        .data_out = data,
        .tab_index = index,
        .gravity_y = 0.5,
        .min_size_content = .{ .w = 16, .h = 16 },
        .padding = .all(if (index == 1) 6 else 4),
        .corners = .all(4),
        .border = .{},
        .margin = .{},
        .color_fill = fill(surface),
        .color_fill_hover = fill(theme.colors.hover),
        .color_text = fill(theme.colors.muted),
    });
}

fn welcomeSection(src: std.builtin.SourceLocation, title: []const u8) void {
    trackedLabel(src, title, 0.08, .{
        .font = theme.uiFont(.heading, 11),
        .padding = .{ .y = 10, .h = 6 },
        .color_text = fill(theme.colors.muted),
    });
}

fn brandMark(src: std.builtin.SourceLocation, size: f32, glyph: f32) void {
    var mark = dvui.overlay(src, .{
        .min_size_content = .{ .w = glyph, .h = glyph },
        .padding = .all((size - glyph) / 2),
        .corners = .all(if (size > 24) 14 else 7),
        .gravity_y = 0.5,
        .background = true,
        .color_fill = fill(theme.colors.accent),
        .role = .none,
    });
    defer mark.deinit();
    mark.drawBackground();
    icons.drawBrand(mark.data().contentRectScale(), fill(theme.colors.on_accent));
}

fn welcomeLink(src: std.builtin.SourceLocation, text: []const u8, icon: Icon, hint: []const u8, data: ?*dvui.WidgetData) bool {
    var button: dvui.ButtonWidget = undefined;
    button.init(src, .{}, .{
        .data_out = data,
        .expand = .horizontal,
        .label = .{ .text = text },
        .tab_index = 2,
        .color_fill = fill(theme.colors.editor),
        .color_fill_hover = fill(theme.colors.hover),
        .color_text = fill(theme.colors.accent_text),
        .min_size_content = .height(30),
        .padding = .{ .x = 8, .w = 8 },
        .margin = .{ .h = 2 },
        .border = .{},
    });
    defer button.deinit();
    button.processEvents();
    button.drawBackground();
    var face = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both, .role = .none });
    smallGlyph(@src(), icon, theme.colors.accent_text, 16);
    shapedLabel(@src(), text, .{ .gravity_y = 0.5, .role = .none, .padding = .{ .x = 8 }, .font = theme.uiFont(.body, 13), .color_text = fill(theme.colors.accent_text) });
    _ = dvui.spacer(@src(), .{ .expand = .horizontal });
    if (hint.len != 0) keyPill(@src(), hint);
    face.deinit();
    button.drawFocus();
    return button.clicked();
}

fn sidebarIcon(src: std.builtin.SourceLocation, title: []const u8, icon: Icon, data: ?*dvui.WidgetData) bool {
    return glyphButton(src, icon, .{
        .label = .{ .text = title },
        .data_out = data,
        .tab_index = 1,
        .gravity_y = 0.5,
        .min_size_content = .{ .w = 14, .h = 14 },
        .padding = .all(5),
        .corners = .all(4),
        .border = .{},
        .margin = .{ .x = 1 },
        .color_fill = fill(theme.colors.sidebar),
        .color_fill_hover = fill(theme.colors.hover),
        .color_text = fill(theme.colors.muted),
    });
}

fn railButton(src: std.builtin.SourceLocation, title: []const u8, icon: Icon, active: bool) bool {
    var button: dvui.ButtonWidget = undefined;
    button.init(src, .{}, .{
        .label = .{ .text = title },
        .tab_index = 1,
        .gravity_x = 0.5,
        .min_size_content = .{ .w = 20, .h = 20 },
        .padding = .all(10),
        .border = .{},
        .corners = .all(6),
        .margin = .{ .h = 2 },
        .color_fill = fill(theme.colors.chrome),
        .color_fill_hover = fill(theme.colors.hover),
        .color_text = fill(if (active) theme.colors.text else theme.colors.faint),
    });
    defer button.deinit();
    button.processEvents();
    button.drawBackground();
    if (button.data().accesskit_node()) |node| dvui.AccessKit.nodeSetSelected(node, active);
    if (active) {
        const bounds = button.data().borderRectScale();
        const s = bounds.s;
        dvui.Rect.Physical.fill(.{
            .x = bounds.r.x - 4 * s,
            .y = bounds.r.y + 9 * s,
            .w = 2 * s,
            .h = @max(0, bounds.r.h - 18 * s),
        }, .all(s), .{ .color = fill(theme.colors.accent) });
    }
    icons.draw(button.data().contentRectScale(), icon, button.style().color(.text));
    button.drawFocus();
    return button.clicked();
}

fn glyphButton(src: std.builtin.SourceLocation, icon: Icon, options: dvui.Options) bool {
    var button: dvui.ButtonWidget = undefined;
    button.init(src, .{}, options);
    defer button.deinit();
    button.processEvents();
    button.drawBackground();
    icons.draw(button.data().contentRectScale(), icon, button.style().color(.text));
    button.drawFocus();
    return button.clicked();
}

const file_icon_size = 16;
var file_icons: struct { colorful: bool = false, dark: bool = true } = .{};

fn iconThemeName(choice: settings.FileIconTheme) []const u8 {
    return switch (choice) {
        .minimal => "Minimal",
        .colorful => "Colorful",
    };
}

fn fileGlyph(src: std.builtin.SourceLocation, path: []const u8, size: f32) void {
    var widget = dvui.overlay(src, .{ .min_size_content = .{ .w = size, .h = size }, .gravity_y = 0.5, .role = .none });
    defer widget.deinit();
    icons.drawFile(widget.data().contentRectScale(), path, file_icons.colorful, file_icons.dark);
}

fn smallGlyph(src: std.builtin.SourceLocation, icon: Icon, tint: dvui.Color, size: f32) void {
    var widget = dvui.overlay(src, .{ .min_size_content = .{ .w = size, .h = size }, .gravity_y = 0.5, .role = .none });
    defer widget.deinit();
    icons.draw(widget.data().contentRectScale(), icon, fill(tint));
}

const KeyCaps = struct {
    shift: bool,
    command: bool,
    key: []const u8,

    /// Splits a chord such as "⇧⌘↵" into the modifiers and key drawn as glyphs,
    /// because the UI font does not cover these symbols.
    fn parse(keys: []const u8) KeyCaps {
        const shift = std.mem.startsWith(u8, keys, "⇧");
        const unshifted = if (shift) keys["⇧".len..] else keys;
        const command = std.mem.startsWith(u8, unshifted, "⌘");
        return .{ .shift = shift, .command = command, .key = if (command) unshifted["⌘".len..] else unshifted };
    }

    fn spoken(self: KeyCaps) []const u8 {
        const key = if (std.mem.eql(u8, self.key, "↵")) "Return" else self.key;
        return format("{s}{s}{s}", .{ if (self.shift) "Shift " else "", if (self.command) "Command " else "", key });
    }

    fn draw(self: KeyCaps, ink: dvui.Color) void {
        if (self.shift) smallGlyph(@src(), .shift, ink, 11);
        if (self.command) smallGlyph(@src(), .command, ink, 11);
        if (std.mem.eql(u8, self.key, "↵")) return smallGlyph(@src(), .enter, ink, 11);
        dvui.labelNoFmt(@src(), self.key, .{}, .{
            .gravity_y = 0.5,
            .font = theme.uiFont(.mono, 11),
            .color_text = fill(ink),
            .padding = .{},
            .role = .none,
        });
    }
};

fn keyPill(src: std.builtin.SourceLocation, keys: []const u8) void {
    const caps = KeyCaps.parse(keys);
    var pill = dvui.box(src, .{ .dir = .horizontal }, .{
        .gravity_y = 0.5,
        .background = true,
        .color_fill = fill(theme.colors.raised),
        .color_border = fill(theme.colors.border),
        .corners = .all(4),
        .border = .all(1),
        .padding = .{ .x = 5, .w = 5, .y = 2, .h = 2 },
        .label = .{ .text = caps.spoken() },
        .role = .group,
    });
    defer pill.deinit();
    caps.draw(theme.colors.muted);
}

const KeyHintStyle = struct { ink: dvui.Color, background: dvui.Color, border: dvui.Color };

fn titleKeyHint(src: std.builtin.SourceLocation, keys: []const u8, style: KeyHintStyle) void {
    var box = dvui.box(src, .{ .dir = .horizontal }, .{
        .gravity_y = 0.5,
        .background = true,
        .color_fill = fill(style.background),
        .color_border = fill(style.border),
        .corners = .all(4),
        .border = .all(1),
        .padding = .{ .x = 4, .w = 4, .y = 1, .h = 1 },
        .role = .none,
    });
    defer box.deinit();
    KeyCaps.parse(keys).draw(style.ink);
}

/// An uppercase caption with the prototype's letter spacing in em, which DVUI
/// labels cannot apply. Text that needs shaping keeps an ordinary label.
fn trackedLabel(src: std.builtin.SourceLocation, text: []const u8, tracking: f32, opts: dvui.Options) void {
    const view = std.unicode.Utf8View.init(text) catch return dvui.labelNoFmt(src, text, .{}, opts);
    if (shaping.needsShaping(text)) return dvui.labelNoFmt(src, text, .{}, opts);
    const font = opts.fontGet();
    const gap = font.size / theme.cap_height_fraction * tracking;
    var width: f32 = 0;
    var chars = view.iterator();
    while (chars.nextCodepointSlice()) |char| width += font.textSize(char).w + gap;
    var caption = dvui.overlay(src, opts.override(.{
        .min_size_content = .{ .w = width - gap, .h = font.textHeight() },
        .role = opts.role orelse .label,
        .label = opts.label orelse .{ .text = text },
    }));
    defer caption.deinit();
    const rs = caption.data().contentRectScale();
    const color = opts.color(.text).color;
    var x: f32 = 0;
    chars = view.iterator();
    while (chars.nextCodepointSlice()) |char| {
        const size = font.textSize(char);
        dvui.renderText(.{
            .font = font,
            .text = char,
            .rs = .{ .r = .{ .x = rs.r.x + x * rs.s, .y = rs.r.y, .w = size.w * rs.s, .h = rs.r.h }, .s = rs.s },
            .color = color,
        }) catch {};
        x += size.w + gap;
    }
}

/// Wraps a short message by words and centers each line, as the prototype's
/// empty states do. DVUI's text layout only aligns to the start.
fn centeredParagraph(src: std.builtin.SourceLocation, text: []const u8, max_width: f32) void {
    const font = theme.uiFont(.body, 12);
    var column = dvui.box(src, .{}, .{ .gravity_x = 0.5, .margin = .{ .y = 6 }, .label = .{ .text = text }, .role = .label });
    defer column.deinit();
    var line_start: usize = 0;
    var line_end: usize = 0;
    var index: usize = 0;
    var words = std.mem.tokenizeScalar(u8, text, ' ');
    while (words.next()) |word| {
        const word_end = words.index;
        if (line_end > line_start and font.textSize(text[line_start..word_end]).w > max_width) {
            centeredLine(text[line_start..line_end], font, index);
            index += 1;
            line_start = word_end - word.len;
        }
        line_end = word_end;
    }
    if (line_end > line_start) centeredLine(text[line_start..line_end], font, index);
}

fn centeredLine(text: []const u8, font: dvui.Font, index: usize) void {
    dvui.labelNoFmt(@src(), text, .{}, .{
        .id_extra = index,
        .gravity_x = 0.5,
        .padding = .{ .y = 1, .h = 1 },
        .font = font,
        .color_text = fill(theme.colors.faint),
        .role = .none,
    });
}

fn shapedLabel(src: std.builtin.SourceLocation, text: []const u8, opts: dvui.Options) void {
    shapedLabelWithDirection(src, text, opts, .natural);
}

fn shapedLabelWithDirection(src: std.builtin.SourceLocation, text: []const u8, opts: dvui.Options, direction: LabelDirection) void {
    const scale = dvui.parentGet().screenRectScale(.{}).s;
    if (scale <= 0 or !shaping.needsShaping(text)) return dvui.labelNoFmt(src, text, .{}, opts);
    const size = opts.fontGet().size * scale / theme.cap_height_fraction;
    const line = (switch (direction) {
        .natural => shaping.Line.init(text, size),
        .file_name => shaping.Line.fileName(text, size),
    }) catch return dvui.labelNoFmt(src, text, .{}, opts);
    defer line.deinit();
    var overlay = dvui.overlay(src, opts.override(.{
        .min_size_content = .{ .w = (line.width + 4) / scale, .h = @ceil((line.ascent + line.descent) / scale) },
        .role = opts.role orelse .label,
        .label = .{ .text = text },
    }));
    defer overlay.deinit();
    const rect = overlay.data().contentRectScale();
    const old = dvui.clip(rect.r);
    defer dvui.clipSet(old);
    line.draw(rect, opts.color(.text).color) catch {};
}

fn heading(text: []const u8) void {
    dvui.labelNoFmt(@src(), text, .{}, .{ .font = .theme(.heading) });
}

fn short(text: []const u8, limit: usize) []const u8 {
    if (text.len <= limit) return text;
    var len = limit;
    while (len > 0 and text[len] & 0xc0 == 0x80) len -= 1;
    return format("{s}…", .{text[0..len]});
}

fn format(comptime pattern: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(dvui.currentWindow().arena(), pattern, args) catch "";
}
