const std = @import("std");
const dvui = @import("dvui");
const ui = @import("ui").shell;
const editor_ui = @import("editor.zig");
const c = dvui.backend.c;

extern fn zigide_watch_activation(*const fn () callconv(.c) void) ?*anyopaque;
extern fn zigide_unwatch_activation(?*anyopaque) void;
extern fn zigide_hide_application() void;
extern fn zigide_startup_alert([*:0]const u8) void;
extern fn zigide_watch_escape(*anyopaque, *const fn () callconv(.c) bool) ?*anyopaque;
extern fn zigide_unwatch_escape(?*anyopaque) void;
extern fn zigide_discard_marked_text(?*anyopaque) void;

pub const panic = dvui.App.panic;
pub const logFn = dvui.App.logFn;
pub const Intent = enum { close, quit };
pub const Choice = enum { cancel, save, discard };
pub const Pick = enum { folder, file };
pub const File = struct { id: u64, name: []const u8, dirty: bool };
pub const Cursor = editor_ui.Cursor;
pub const RecoveryFile = struct { index: usize, name: []const u8 };
pub const Model = struct {
    workspace: ?[]const u8 = null,
    files: []const File = &.{},
    active: ?u64 = null,
    line_count: usize = 0,
    font_size: f32 = 14,
    tab_size: usize = 4,
    message: ?[]const u8 = null,
    prompt: bool = false,
    recoveries: []const RecoveryFile = &.{},
    recovery_prompt: ?[]const u8 = null,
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
        var previous_choice_prompt = false;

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
                .hidden = Host.smoke(),
            };
        }

        fn initialize(win: *dvui.Window) !void {
            _ = c.SDL_SetAppMetadata("Zigide", "0.0.0", "org.zigide.editor");
            Host.clipboard(editor_ui.clipboard(win));
            editor_ui.loadFallback(win, dvui.App.main_init.?.io) catch |err| {
                std.log.warn("The macOS editor fallback font could not load: {s}", .{@errorName(err)});
            };
            const window = win.backend.impl.window;
            editor_window_id = c.SDL_GetWindowID(window);
            cocoa_window = c.SDL_GetPointerProperty(c.SDL_GetWindowProperties(window), c.SDL_PROP_WINDOW_COCOA_WINDOW_POINTER, null);
            if (cocoa_window) |native| escape_watch = zigide_watch_escape(native, escape);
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

        fn frame() !dvui.App.Result {
            const win = dvui.currentWindow();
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
                        if (e.code == .f6 and !e.mod.command() and !e.mod.alt() and !e.mod.control()) {
                            if (!previous_choice_prompt) focus.advance(e.mod.shift());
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
            if (Host.smoke()) {
                frames += 1;
                try smokeFrame(window);
            }
            if (Host.takeClosed()) {
                hidden = true;
                view_generation +%= 1;
                _ = c.SDL_HideWindow(window);
                if (!Host.smoke()) zigide_hide_application();
            }
            if (Host.stopped()) return .close;
            if (!hidden) try draw(Host.model(win.arena()), window);
            // Wake periodically for watch and recovery results even without input.
            dvui.animation(win.data().id, "shell-poll", .{ .start_time = 120_000, .end_time = 120_001 });
            if (Host.smoke()) dvui.refresh(null, @src(), null);
            return .ok;
        }

        fn smokeFrame(window: *c.SDL_Window) !void {
            switch (frames) {
                1 => {
                    _ = c.SDL_SetWindowSize(window, 680, 450);
                    focus.advance(false);
                    focus.togglePanel();
                    move_focus = true;
                },
                2 => Host.request(.close),
                3 => {
                    if (!Host.hasPrompt() or hidden) return error.SmokeDirtyCloseDidNotPrompt;
                    Host.confirm(.cancel);
                },
                4 => {
                    if (Host.hasPrompt() or hidden or Host.stopped()) return error.SmokeCancelDidNotKeepWindow;
                    Host.request(.close);
                    Host.confirm(.save);
                },
                5 => {
                    if (!hidden) return error.SmokeCloseDidNotHide;
                    activation = true;
                },
                6 => {
                    if (hidden) return error.SmokeActivationDidNotReopen;
                    Host.request(.quit);
                    if (!Host.stopped()) return error.SmokeQuitDidNotStop;
                    std.debug.print("Zigide shell smoke passed\n", .{});
                },
                else => unreachable,
            }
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
                .file => c.SDL_ShowOpenFileDialog(selected, null, window, null, 0, null, false),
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
            const viewport = dvui.windowRect();
            const layout = ui.Layout.compute(viewport.w, viewport.h, focus.panel_visible);
            const prompted = model.prompt or model.recovery_prompt != null;
            const active_changed = model.active != observed_active;
            observed_active = model.active;
            if (active_changed or (previous_choice_prompt and !prompted)) {
                focus.region = .editor;
                move_focus = true;
            }
            previous_choice_prompt = prompted;
            anchors = .initFill(null);
            drawExplorer(model, window, layout.explorer);
            try drawEditor(model, window, layout.editor, !prompted);
            if (layout.panel) |rect| drawPanel(model, rect);
            drawStatus(model, layout.status);
            if (model.prompt) {
                drawPrompt();
            } else if (model.recovery_prompt) |message| {
                drawRecoveryPrompt(message);
            } else if (move_focus) {
                if (anchors.get(focus.region)) |id| dvui.focusWidget(id, null, null);
                move_focus = false;
            } else if (dvui.focusedWidgetId()) |id| {
                for (std.enums.values(ui.Region)) |region| {
                    if (anchors.get(region) == id) focus.region = region;
                }
            }
        }

        fn drawExplorer(model: Model, window: *c.SDL_Window, rect: ui.Rect) void {
            var box = regionBox(@src(), "Explorer", rect, 0x202733);
            defer box.deinit();
            heading("Explorer");
            if (model.workspace) |name| label(short(name, 32));
            if (anchorButton(@src(), .explorer, "Open Folder…", 0)) pick(.folder, window);
            if (model.files.len != 0) {
                var scroll = dvui.scrollArea(@src(), .{}, .{ .expand = .both });
                defer scroll.deinit();
                for (model.files) |file| {
                    const name = format("{s}{s}", .{ short(file.name, 34), if (file.dirty) " •" else "" });
                    if (dvui.button(@src(), name, .{}, .{ .id_extra = @intCast(file.id), .expand = .horizontal, .tab_index = 1 })) {
                        Host.activate(file.id);
                    }
                }
            }
        }

        fn drawEditor(model: Model, window: *c.SDL_Window, rect: ui.Rect, allow_input: bool) !void {
            var box = regionBox(@src(), "Editor", rect, 0x171d26);
            defer box.deinit();
            var bar = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
            if (anchorButton(@src(), .editor, "Open File…", 2)) pick(.file, window);
            for (model.files) |doc| {
                if (model.active == doc.id) {
                    label(short(doc.name, 64));
                    break;
                }
            }
            bar.deinit();
            if (Host.cursor()) |current| {
                var font = dvui.Font.theme(.mono);
                font.size = model.font_size;
                anchors.set(.editor, try editor_ui.draw(Host, &editor, current, model.line_count, font, model.tab_size, allow_input));
            } else label("Open a UTF-8 file to edit it.");
        }

        fn drawPanel(model: Model, rect: ui.Rect) void {
            var box = regionBox(@src(), "Output", rect, 0x202733);
            defer box.deinit();
            heading("Output");
            if (anchorButton(@src(), .panel, "Clear Messages", 3)) Host.clearMessage();
            if (model.message) |message| label(message);
            if (model.recoveries.len != 0) {
                var scroll = dvui.scrollArea(@src(), .{}, .{ .expand = .both });
                defer scroll.deinit();
                for (model.recoveries) |record| {
                    if (dvui.button(@src(), format("Review recovery for {s}", .{short(record.name, 48)}), .{}, .{ .id_extra = record.index, .tab_index = 3 })) {
                        Host.inspectRecovery(record.index);
                    }
                }
            }
        }

        fn drawStatus(model: Model, rect: ui.Rect) void {
            var box = dvui.box(@src(), .{ .dir = .horizontal }, .{ .rect = dvuiRect(rect), .background = true, .color_fill = color(0x263446), .label = .{ .text = "Status" }, .role = .group });
            defer box.deinit();
            if (anchorButton(@src(), .status, if (focus.panel_visible) "Hide Output" else "Show Output", 4)) {
                focus.togglePanel();
                if (focus.region == .editor) move_focus = true;
                dvui.refresh(null, @src(), null);
            }
            if (model.message) |message| {
                label(message);
            } else label(if (model.workspace == null) "No workspace open" else "Ready");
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

        fn anchorButton(src: std.builtin.SourceLocation, region: ui.Region, caption: []const u8, index: u16) bool {
            var button: dvui.ButtonWidget = undefined;
            button.init(src, .{}, .{ .tab_index = index, .label = .{ .text = caption } });
            defer button.deinit();
            anchors.set(region, button.data().id);
            button.processEvents();
            button.drawBackground();
            dvui.labelNoFmt(@src(), caption, .{}, .{ .gravity_y = 0.5, .role = .none });
            button.drawFocus();
            return button.clicked();
        }
    };
}

fn dvuiRect(rect: ui.Rect) dvui.Rect {
    return .{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h };
}

fn color(rgb: u24) @typeInfo(@FieldType(dvui.Options, "color_fill")).optional.child {
    return .{ .color = .{ .r = @truncate(rgb >> 16), .g = @truncate(rgb >> 8), .b = @truncate(rgb), .a = 255 } };
}

fn regionBox(src: std.builtin.SourceLocation, title: []const u8, rect: ui.Rect, fill: u24) *dvui.BoxWidget {
    return dvui.box(src, .{ .dir = .vertical }, .{
        .rect = dvuiRect(rect),
        .padding = .all(14),
        .background = true,
        .color_fill = color(fill),
        .label = .{ .text = title },
        .role = .group,
    });
}

fn label(text: []const u8) void {
    dvui.labelNoFmt(@src(), text, .{}, .{ .color_text = color(0xe0e7f0) });
}

fn heading(text: []const u8) void {
    dvui.labelNoFmt(@src(), text, .{}, .{ .font = .theme(.heading), .color_text = color(0xf5f7fb) });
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
