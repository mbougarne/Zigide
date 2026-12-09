//! DVUI editor surface. SDL text editing events are preedit, while text input
//! events are committed text. Both use the same focused application editor.
const std = @import("std");
const dvui = @import("dvui");
const theme = @import("theme.zig");
const syntax = @import("syntax.zig");
const inlay = @import("inlay_layout.zig");
const ui = @import("ui");
const actions = ui.editor;
const c = dvui.backend.c;
const shaping = @import("shaping.zig");

const fallback_family = "Zigide Japanese Fallback";
const fallback_path = "/System/Library/Fonts/ヒラギノ角ゴシック W3.ttc";

pub fn loadFallback(window: *dvui.Window, io: std.Io) !void {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, fallback_path, window.gpa, .limited(16 * 1024 * 1024));
    errdefer window.gpa.free(bytes);
    try window.addFont(fallback_family, bytes, window.gpa);
}

fn fontFor(font: dvui.Font, text: []const u8) dvui.Font {
    // Keep normal source lines in the code font. Use a single face per row
    // so width, click targets, and accessibility bounds share the same runs.
    const scalars = std.unicode.Utf8View.init(text) catch return font;
    var iterator = scalars.iterator();
    while (iterator.nextCodepoint()) |point| {
        if (point < 0x2e80 or point > 0x9fff) continue;
        const candidate = font.withFamily(fallback_family);
        if (candidate.findSource() != null) return candidate;
        break;
    }
    return font;
}

pub const Cursor = struct {
    id: u64,
    version: u64,
    anchor: usize,
    caret: usize,
    line: usize,
    column: usize,
    line_count: usize,
};

pub const State = struct {
    scroll: dvui.ScrollInfo = .{ .vertical = .given, .horizontal = .given },
    column: usize = 0,
    pointer: ?dvui.Point.Physical = null,
    accessibility: std.ArrayList(usize) = .empty,
    ax_cursor: ?Cursor = null,
    tracking: ?u64 = null,
    reveal: bool = false,
    suggestion_index: usize = 0,
    suggestion_rect: dvui.Rect.Physical = .{},
    pointer_hover: ?PointerHover = null,
    smoke_hover_point: ?dvui.Point.Physical = null,
    minimap: Minimap = .{},
    wrap: Wrap = .{},

    pub fn checkWrappedFixture(self: *const State, view: ui.viewport.Source, logical_line: usize) !void {
        if (self.wrap.key == null or self.scroll.scrollMax(.horizontal) > 0) return error.SmokeWrapUnavailable;
        const line = try view.model.lineRange(logical_line);
        const start = self.wrap.visualRow(line.start);
        const end = self.wrap.visualRow(line.end);
        if (end <= start) return error.SmokeLineDidNotWrap;
        var expected = line.start;
        for (self.wrap.rows.items[start .. end + 1]) |row| {
            if (row.number != logical_line or row.start != expected) return error.SmokeWrapLostSource;
            if (view.model.scalarBoundary(row.end, false) != row.end) return error.SmokeWrapSplitScalar;
            expected = row.end;
        }
        if (expected != line.end) return error.SmokeWrapLostSource;
    }

    pub fn deinit(self: *State, allocator: std.mem.Allocator) void {
        self.accessibility.deinit(allocator);
        self.wrap.rows.deinit(allocator);
    }
};

const PointerHover = struct {
    document: u64,
    version: u64,
    offset: usize,
    due: i128,
    anchor: dvui.Rect,
    viewport: dvui.Rect,
    card: dvui.Rect.Physical = .{},
    fallback: []const u8,
    dismissed: bool = false,
};

const Text = struct {
    bytes: []const u8,
    font: dvui.Font,
    tabs: []const Tab = &.{},
    display: ?inlay.Display = null,
    shaped: ?shaping.Line = null,
    highlights: []const syntax.Span = &.{},

    const Tab = struct { original: usize, rendered: usize, width: usize };

    fn prepare(arena: std.mem.Allocator, bytes: []const u8, font: dvui.Font, tab_size: usize) !Text {
        if (std.mem.indexOfScalar(u8, bytes, '\t') == null) return .{ .bytes = bytes, .font = font };
        var out: std.ArrayList(u8) = .empty;
        var tabs: std.ArrayList(Tab) = .empty;
        var left: f32 = 0;
        var start: usize = 0;
        const space = @max(1, font.textSize(" ").w);
        const tab_width = space * @as(f32, @floatFromInt(tab_size));
        while (std.mem.indexOfScalarPos(u8, bytes, start, '\t')) |index| {
            const plain = bytes[start..index];
            left += font.textSize(plain).w;
            try out.appendSlice(arena, plain);
            const count: usize = @intFromFloat(@max(1, @ceil((tab_width - @mod(left, tab_width)) / space)));
            try tabs.append(arena, .{ .original = index, .rendered = out.items.len, .width = count });
            try out.appendNTimes(arena, ' ', count);
            left += @as(f32, @floatFromInt(count)) * space;
            start = index + 1;
        }
        try out.appendSlice(arena, bytes[start..]);
        return .{ .bytes = out.items, .font = font, .tabs = tabs.items };
    }

    fn original(self: Text, display_offset: usize) usize {
        var extra: usize = 0;
        for (self.tabs) |tab| {
            if (display_offset < tab.rendered) break;
            if (display_offset < tab.rendered + tab.width) {
                const right_half = display_offset - tab.rendered >= (tab.width + 1) / 2;
                return tab.original + @intFromBool(right_half);
            }
            extra += tab.width - 1;
        }
        return display_offset - extra;
    }

    fn rendered(self: Text, offset: usize) usize {
        var extra: usize = 0;
        for (self.tabs) |tab| {
            if (offset <= tab.original) break;
            extra += tab.width - 1;
        }
        return offset + extra;
    }

    fn addInlays(self: *Text, arena: std.mem.Allocator, line: ui.viewport.Line, hints: []const ui.InlayHint) !void {
        if (hints.len == 0) return;
        const start = std.sort.partitionPoint(ui.InlayHint, hints, line.start, hintBefore);
        var positions: [24]ui.InlayHint = undefined;
        var count: usize = 0;
        var bidi = shaping.needsShaping(self.bytes);
        for (hints[start..]) |hint| {
            if (hint.offset > line.end or ((line.clipped or !line.last_segment) and hint.offset == line.end) or count == positions.len) break;
            positions[count] = hint;
            positions[count].offset = self.rendered(hint.offset - line.start);
            count += 1;
            bidi = bidi or shaping.needsShaping(hint.label);
        }
        if (count == 0) return;
        const display = try inlay.Display.create(arena, self.bytes, positions[0..count], bidi);
        var highlights: std.ArrayList(syntax.Span) = .empty;
        for (self.highlights) |span| {
            var parts = display.segments(span.start, span.end);
            while (parts.next()) |part| try highlights.append(arena, .{ .start = part.start, .end = part.end, .color = span.color });
        }
        for (display.insertions) |insert| {
            try highlights.append(arena, .{ .start = insert.display.start, .end = insert.display.end, .color = theme.colors.muted });
        }
        std.mem.sortUnstable(syntax.Span, highlights.items, {}, highlightBefore);
        self.display = display;
        self.highlights = highlights.items;
    }

    fn hintBefore(offset: usize, hint: ui.InlayHint) bool {
        return hint.offset < offset;
    }

    fn highlightBefore(_: void, left: syntax.Span, right: syntax.Span) bool {
        return left.start < right.start;
    }

    fn visibleBytes(self: Text) []const u8 {
        return if (self.display) |display| display.bytes else self.bytes;
    }

    fn visualOffset(self: Text, byte: usize, after: bool) usize {
        return if (self.display) |display| display.toDisplay(byte, after) else byte;
    }

    fn visualHit(self: Text, byte: usize) usize {
        return self.original(if (self.display) |display| display.toSource(byte) else byte);
    }

    fn width(self: Text, scale: f32) f32 {
        if (self.shaped) |line| return (line.width + 4) / scale;
        return self.font.textSize(self.visibleBytes()).w;
    }

    fn caret(self: Text, byte: usize, scale: f32) f32 {
        return self.visualCaret(self.visualOffset(byte, false), scale);
    }

    fn visualCaret(self: Text, byte: usize, scale: f32) f32 {
        if (self.shaped) |line| return (line.caret(byte) + 2) / scale;
        return self.font.textSize(self.visibleBytes()[0..byte]).w;
    }
};

pub fn clipboard(window: *dvui.Window) ui.Clipboard {
    return .{ .context = window, .read = readClipboard, .write = writeClipboard };
}

fn readClipboard(_: *anyopaque, allocator: std.mem.Allocator, limit: usize) ![]u8 {
    const ptr = c.SDL_GetClipboardText();
    if (ptr == null) return error.ClipboardUnavailable;
    defer c.SDL_free(ptr);
    var length: usize = 0;
    while (length <= limit and ptr[length] != 0) : (length += 1) {}
    if (length > limit) return error.EditorPayloadTooLarge;
    if (!std.unicode.utf8ValidateSlice(ptr[0..length])) return error.InvalidUtf8;
    return allocator.dupe(u8, ptr[0..length]);
}

fn writeClipboard(raw: *anyopaque, bytes: []const u8) !void {
    if (std.mem.indexOfScalar(u8, bytes, 0) != null) return error.InvalidClipboardText;
    const window: *dvui.Window = @ptrCast(@alignCast(raw));
    const value = try window.gpa.dupeZ(u8, bytes);
    defer window.gpa.free(value);
    if (!c.SDL_SetClipboardText(value.ptr)) return error.ClipboardUnavailable;
}

pub const Language = syntax.Language;

const Wrap = struct {
    key: ?Key = null,
    rows: std.ArrayList(ui.viewport.Segment) = .empty,

    const Key = struct {
        document: u64,
        version: u64,
        width: f32,
        size: f32,
        scale: f32,
        tabs: usize,
        hints: u64,
    };

    fn update(self: *Wrap, view: ui.viewport.Source, cursor: Cursor, font: dvui.Font, size: f32, clip: dvui.RectScale, tabs: usize, hints: []const ui.InlayHint) !void {
        const width = @max(1, @floor(clip.r.w - 12 * clip.s));
        const scale = @max(0.01, clip.s);
        var hash = std.hash.Wyhash.init(0);
        for (hints) |hint| {
            hash.update(std.mem.asBytes(&hint.offset));
            hash.update(hint.label);
            hash.update(&.{ @intFromBool(hint.padding_left), @intFromBool(hint.padding_right) });
        }
        const key: Key = .{ .document = cursor.id, .version = cursor.version, .width = width, .size = size, .scale = scale, .tabs = tabs, .hints = hash.final() };
        if (self.key) |previous| if (std.meta.eql(key, previous)) return;
        self.key = null;
        self.rows.clearRetainingCapacity();

        const gpa = dvui.currentWindow().gpa;
        var scratch = std.heap.ArenaAllocator.init(gpa);
        defer scratch.deinit();
        const pixel_size = size * scale;
        const view_m = try shaping.Line.source("M", pixel_size);
        defer view_m.deinit();
        var raw: [ui.viewport.max_line_bytes]u8 = undefined;
        for (0..view.model.lineCount()) |number| {
            const line = try view.model.lineRange(number);
            var start = line.start;
            while (true) {
                const limit = view.model.scalarBoundary(@min(line.end, start + raw.len), false);
                const bytes = raw[0 .. limit - start];
                try view.model.read(.{ .start = start, .end = limit }, bytes);
                const hint_index = std.sort.partitionPoint(ui.InlayHint, hints, start, Text.hintBefore);
                const has_hint = hint_index < hints.len and hints[hint_index].offset <= limit;
                const simple = !has_hint and for (bytes) |byte| {
                    if (!std.ascii.isPrint(byte)) break false;
                } else true;
                const length = if (bytes.len == 0 or (simple and @as(f32, @floatFromInt(bytes.len)) * view_m.width <= width))
                    bytes.len
                else blk: {
                    const a = scratch.allocator();
                    var text = try Text.prepare(a, bytes, fontFor(font, bytes), tabs);
                    if (has_hint) try text.addInlays(a, .{ .text = bytes, .clipped = limit != line.end, .start = start, .end = limit, .number = number }, hints[hint_index..]);
                    const stop = try shaping.wordBreak(text.visibleBytes(), pixel_size, width);
                    const offset = text.visualHit(stop);
                    _ = scratch.reset(.retain_capacity);
                    break :blk if (offset != 0) offset else view.model.scalarBoundary(start + 1, true) - start;
                };
                const end = start + length;
                try self.rows.append(gpa, .{ .number = number, .start = start, .end = end, .first = start == line.start, .last = end == line.end });
                if (end == line.end) break;
                start = end;
            }
        }
        self.key = key;
    }

    fn visualRow(self: Wrap, byte: usize) usize {
        return std.sort.partitionPoint(ui.viewport.Segment, self.rows.items, byte, struct {
            fn atOrBefore(offset: usize, row: ui.viewport.Segment) bool {
                return row.start <= offset;
            }
        }.atOrBefore) -| 1;
    }

    fn move(self: Wrap, comptime Host: type, document: Cursor, action: actions.Action) bool {
        if (self.key == null or self.key.?.document != document.id or self.key.?.version != document.version) return false;
        const up = action == .up or action == .select_up;
        if (!up and action != .down and action != .select_down) return false;
        const index = self.visualRow(document.caret);
        const target = if (up) index -| 1 else @min(index + 1, self.rows.items.len - 1);
        if (index == target) return true;
        const view = Host.viewportSource(document.id) orelse return false;
        const segment = self.rows.items[target];
        const column = document.caret - self.rows.items[index].start;
        const end = segment.end - @intFromBool(!segment.last);
        const caret = view.model.scalarBoundary(@min(segment.start + column, end), false);
        const extend = action == .select_up or action == .select_down;
        Host.select(document, if (extend) document.anchor else caret, caret);
        return true;
    }
};

pub fn draw(
    comptime Host: type,
    state: *State,
    initial: Cursor,
    editor_font: dvui.Font,
    tab_size: usize,
    language: Language,
    allow_input: bool,
    show_minimap: bool,
    hover: []const u8,
    wrap: bool,
) !dvui.Id {
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both });
    defer row.deinit();
    const minimap = show_minimap and row.data().contentRect().w >= 320;
    const id = try drawText(Host, state, initial, editor_font, tab_size, language, allow_input, minimap, hover, wrap);
    if (minimap) {
        // Editor input can change the document revision and line count during this frame.
        const current = Host.cursor() orelse return id;
        if (current.id != initial.id) return id;
        state.minimap.draw(Host, &state.scroll, current, tab_size, language, allow_input);
        if (state.scroll.scrollMax(.vertical) > 0) {
            var scrollbar: dvui.ScrollBarWidget = undefined;
            scrollbar.init(@src(), .{ .scroll_info = &state.scroll, .focus_id = id }, .{ .expand = .vertical });
            scrollbar.grab().draw();
            if (Host.smoke()) state.minimap.smoke_scrollbar_x = scrollbar.data().borderRectScale().r.x;
            scrollbar.deinit();
        }
    }
    return id;
}

fn drawText(
    comptime Host: type,
    state: *State,
    initial: Cursor,
    editor_font: dvui.Font,
    tab_size: usize,
    language: Language,
    allow_input: bool,
    external_scrollbar: bool,
    hover: []const u8,
    wrap: bool,
) !dvui.Id {
    const highlight_zig = language.usesZls();
    const c_dialect = language.cDialect();
    if (state.tracking != initial.id) {
        state.scroll.viewport = .{};
        state.column = 0;
        state.tracking = initial.id;
        state.suggestion_index = 0;
        state.suggestion_rect = .{};
    }
    const font = editor_font.withSize(editor_font.size * theme.cap_height_fraction);
    const fallback = font.withFamily(fallback_family);
    const fallback_height = if (fallback.findSource() != null) fallback.textHeight() else 0;
    const line_height = @ceil(@max(editor_font.size * 1.5, font.textHeight(), fallback_height));
    var body = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both });
    defer body.deinit();
    const parent_clip = dvui.clipGet();
    var gutter = dvui.overlay(@src(), .{
        .expand = .vertical,
        .min_size_content = .{ .w = theme.editor_gutter_width },
        .role = .none,
        .background = true,
        .color_fill = .{ .color = theme.colors.editor },
    });
    const gutter_rect = gutter.data().contentRectScale();
    gutter.deinit();
    if (!wrap) {
        if (state.wrap.key != null) state.reveal = true;
        state.wrap.key = null;
    }
    const previous_rows = if (state.wrap.key) |key|
        if (key.document == initial.id) state.wrap.rows.items.len else initial.line_count
    else
        initial.line_count;
    state.scroll.virtual_size.h = @as(f32, @floatFromInt(previous_rows)) * line_height;
    if (wrap) {
        state.column = 0;
        state.scroll.viewport.x = 0;
        state.scroll.virtual_size.w = state.scroll.viewport.w;
    }
    var scroll = dvui.scrollArea(@src(), .{
        .scroll_info = &state.scroll,
        .vertical_bar = if (external_scrollbar) .hide else if (wrap) .show else .auto,
        .horizontal_bar = if (wrap) .hide else .auto,
    }, .{
        .expand = .both,
        .color_fill = .{ .color = theme.colors.editor },
    });
    defer scroll.deinit();
    const clip = scroll.scroll.?.data().contentRectScale();
    if (Host.smoke()) {
        state.smoke_hover_point = clip.rectToPhysical(.{ .x = font.textSize("co").w, .y = line_height / 2 }).topLeft();
    }
    if (wrap) {
        const view = Host.viewportSource(initial.id) orelse return error.DocumentUnavailable;
        const hints = Host.inlayHints(initial.id, initial.version);
        if (state.wrap.key == null) state.reveal = true;
        try state.wrap.update(view, initial, font, editor_font.size, clip, tab_size, hints);
    }
    var surface = dvui.overlay(@src(), .{
        .id_extra = @intCast(initial.id),
        .rect = .{ .x = state.scroll.viewport.x, .y = state.scroll.viewport.y, .w = state.scroll.viewport.w, .h = state.scroll.viewport.h },
        .label = .{ .text = "Source editor" },
        .role = .multiline_text_input,
    });
    defer surface.deinit();
    const wd = surface.data();
    dvui.tabIndexSet(wd.id, 3, clip.r);
    defer Host.finishEditorEvents();
    const focused = allow_input and dvui.focusedWidgetId() == wd.id;
    if (!focused) Host.cancelMark();
    const keyboard_follow = allow_input and handleKeyboard(Host, state, wd, initial, focused);
    const follow = keyboard_follow or state.reveal;
    state.reveal = false;
    var current = Host.cursor() orelse return wd.id;
    if (current.id != initial.id) {
        clearPointerHover(Host, state);
        dvui.refresh(null, @src(), null);
        return wd.id;
    }
    const source = if (wrap) Host.viewportSource(current.id) else null;
    const hints = Host.inlayHints(current.id, current.version);
    if (source) |view| try state.wrap.update(view, current, font, editor_font.size, clip, tab_size, hints);
    const visual_count = if (wrap) state.wrap.rows.items.len else current.line_count;
    const caret_row = if (wrap) state.wrap.visualRow(current.caret) else current.line;
    state.scroll.virtual_size.h = @as(f32, @floatFromInt(visual_count)) * line_height;
    state.scroll.viewport.y = @min(state.scroll.viewport.y, @max(0, state.scroll.scrollMax(.vertical)));
    if (follow) {
        const y = line_height * @as(f32, @floatFromInt(caret_row));
        if (y < state.scroll.viewport.y) {
            state.scroll.scrollToOffset(.vertical, y);
        } else if (y + line_height > state.scroll.viewport.y + state.scroll.viewport.h) {
            state.scroll.scrollToOffset(.vertical, y + line_height - state.scroll.viewport.h);
        }
        if (!wrap and (current.column < state.column or current.column - state.column >= ui.viewport.max_line_bytes)) {
            state.column = current.column / page_step * page_step;
            state.scroll.viewport.x = 0;
        }
    }
    const arena = dvui.currentWindow().arena();
    const visible = ui.shell.visibleLines(visual_count, state.scroll.viewport.y, state.scroll.viewport.h, line_height);
    const snapshot = if (source) |view|
        try ui.viewport.captureWrapped(arena, view, state.wrap.rows.items, visible.first, visible.count)
    else
        Host.viewportFrame(current.id, visible, state.column, arena) orelse return wd.id;
    const syntax_spans = if (language.hasLanguageServer() and language != .sql) Host.syntaxHighlights(current.id) else null;
    const semantic_spans = Host.semanticHighlights(current.id, snapshot.version);
    const composing = Host.markedText().len != 0;
    const rendered = try arena.alloc(Text, snapshot.lines.len);
    var prepared: usize = 0;
    defer for (rendered[0..prepared]) |row| if (row.shaped) |line| line.deinit();
    var virtual_width: f32 = state.scroll.viewport.w;
    var can_page = false;
    for (snapshot.lines, rendered) |line, *out| {
        out.* = try Text.prepare(arena, line.text, fontFor(font, line.text), tab_size);
        const highlights: []syntax.Span = if (c_dialect) |dialect|
            syntax.cStyledRow(arena, dialect, syntax_spans, semantic_spans, line.start, line.text) catch &.{}
        else if (language == .sql)
            syntax.sqlStyledRow(arena, semantic_spans, line.start, line.text) catch &.{}
        else if (syntax_spans) |spans|
            (if (language == .rust or language == .go)
                syntax.styledRow(arena, semantic_spans, spans, line.start, line.end)
            else
                syntax.styledRow(arena, spans, semantic_spans, line.start, line.end)) catch &.{}
        else if (!highlight_zig and semantic_spans.len != 0)
            syntax.styledRow(arena, &.{}, semantic_spans, line.start, line.end) catch &.{}
        else if (state.column == 0)
            syntax.spans(arena, language, line.text) catch &.{}
        else
            &.{};
        for (highlights) |*span| {
            span.start = out.rendered(span.start);
            span.end = out.rendered(span.end);
        }
        out.highlights = highlights;
        const original_highlights = out.highlights;
        if (!composing or !line.contains(current.caret)) out.addInlays(arena, line, hints) catch {};
        if (clip.s > 0 and (wrap or shaping.needsShaping(out.visibleBytes()))) {
            out.shaped = shaping.Line.sourceStyled(out.visibleBytes(), editor_font.size * clip.s, out.highlights) catch null;
            if (out.shaped == null) {
                out.display = null;
                out.highlights = original_highlights;
                out.shaped = shaping.Line.source(out.bytes, editor_font.size * clip.s) catch null;
            }
        }
        prepared += 1;
        virtual_width = @max(virtual_width, out.width(clip.s) + 12);
        can_page = can_page or line.clipped;
    }
    state.scroll.virtual_size.w = if (wrap) state.scroll.viewport.w else virtual_width;
    if (!wrap and follow and caret_row >= snapshot.first and caret_row - snapshot.first < rendered.len) {
        const row = caret_row - snapshot.first;
        const line = snapshot.lines[row];
        if (current.caret >= line.start and current.caret <= line.end) {
            const at = rendered[row].rendered(current.caret - line.start);
            const x = rendered[row].caret(at, clip.s);
            if (x < state.scroll.viewport.x) {
                state.scroll.scrollToOffset(.horizontal, x);
            } else if (x + 8 > state.scroll.viewport.x + state.scroll.viewport.w) {
                state.scroll.scrollToOffset(.horizontal, x + 8 - state.scroll.viewport.w);
            }
        }
    }
    const pointer_focused = allow_input and handlePointer(Host, state, wd, clip, snapshot, rendered, line_height, current);
    current = Host.cursor() orelse return wd.id;

    const hover_content = if (initial.caret == current.caret and initial.version == current.version) hover else "";
    drawLineNumbers(gutter_rect, clip, parent_clip, snapshot, state.scroll.viewport.y, font, line_height, current.line);
    try paint(Host, state, wd, clip, snapshot, rendered, font, line_height, current, focused or pointer_focused, visual_count, current.line_count, hover_content, language);
    if (allow_input and current.version == snapshot.version and Host.markedText().len == 0 and
        state.pointer == null and state.suggestion_rect.empty() and hover_content.len == 0 and
        language.hasLanguageServer())
    {
        drawPointerHover(Host, state, clip, snapshot, rendered, line_height, current, language);
    } else clearPointerHover(Host, state);
    if (can_page or state.column != 0) pageButtons(state, clip, can_page);
    return wd.id;
}

fn drawLineNumbers(gutter: dvui.RectScale, code: dvui.RectScale, parent_clip: dvui.Rect.Physical, snapshot: ui.viewport.Snapshot, scroll_y: f32, font: dvui.Font, height: f32, active: usize) void {
    const previous = dvui.clipGet();
    dvui.clipSet(gutter.r.intersect(parent_clip));
    defer dvui.clipSet(previous);
    const numbers = font.withSize(@min(font.size, 13));
    for (snapshot.lines, snapshot.first..) |line, index| {
        const y = code.r.y + (@as(f32, @floatFromInt(index)) * height - scroll_y) * code.s;
        const rect: dvui.Rect.Physical = .{ .x = gutter.r.x, .y = y, .w = gutter.r.w, .h = height * code.s };
        if (line.number == active) rect.fill(.square, .{ .color = .{ .color = theme.colors.current_line } });
        if (!line.first_segment) continue;
        var digits: [24]u8 = undefined;
        const label = std.fmt.bufPrint(&digits, "{d}", .{line.number + 1}) catch continue;
        const x = rect.x + rect.w - (10 + numbers.textSize(label).w) * code.s;
        dvui.renderText(.{
            .font = numbers,
            .text = label,
            .rs = .{ .r = .{ .x = x, .y = y, .w = rect.w, .h = rect.h }, .s = code.s },
            .color = if (line.number == active) theme.colors.text else theme.colors.faint,
        }) catch {};
    }
}

fn syntaxGradient(row: Text, scale: dvui.RectScale) ?dvui.Gradient {
    if (row.highlights.len == 0 or scale.r.w <= 0) return null;
    const stops = dvui.currentWindow().arena().alloc(dvui.Gradient.Stop, row.highlights.len * 4 + 1) catch return null;
    stops[0] = .{ .color = theme.colors.text, .offset = 0 };
    var next: usize = 1;
    var previous: usize = 0;
    var advance: f32 = 0;
    const text = row.visibleBytes();
    for (row.highlights) |span| {
        advance += row.font.textSize(text[previous..span.start]).w;
        const start = advance * scale.s / scale.r.w;
        advance += row.font.textSize(text[span.start..span.end]).w;
        const end = advance * scale.s / scale.r.w;
        stops[next..][0..4].* = .{
            .{ .color = theme.colors.text, .offset = start },
            .{ .color = span.color, .offset = start },
            .{ .color = span.color, .offset = end },
            .{ .color = theme.colors.text, .offset = end },
        };
        next += 4;
        previous = span.end;
    }
    return .{ .linear = .{ .stops = stops, .angle_degrees = 0 } };
}

const page_step = ui.viewport.max_line_bytes / 2;

fn pageButtons(state: *State, clip: dvui.RectScale, can_page: bool) void {
    const screen = dvui.windowRectScale().rectFromPhysical(clip.r);
    var floating: dvui.FloatingWidget = undefined;
    floating.init(@src(), .{}, .{ .rect = .{ .x = screen.x, .y = screen.y + screen.h - 34, .w = @min(242, screen.w), .h = 30 } });
    defer floating.deinit();
    var buttons = dvui.box(@src(), .{ .dir = .horizontal }, .{});
    defer buttons.deinit();
    if (state.column != 0 and dvui.button(@src(), "Earlier columns", .{}, .{})) {
        state.column -|= page_step;
        state.scroll.viewport.x = 0;
    }
    if (can_page and dvui.button(@src(), "Later columns", .{}, .{})) {
        state.column +|= page_step;
        state.scroll.viewport.x = 0;
    }
}

fn handleKeyboard(comptime Host: type, state: *State, wd: *dvui.WidgetData, cursor: Cursor, focused: bool) bool {
    var follow = false;
    var consumed_printable = false;
    for (dvui.events()) |*event| {
        const targeted = event.evt == .text and event.target_widgetId == wd.id;
        if ((!focused and !targeted) or !dvui.eventMatchSimple(event, wd)) continue;
        switch (event.evt) {
            .key => |key| {
                if (key.action == .up) continue;
                consumed_printable = false;
                if (Host.markedText().len != 0) {
                    if (key.code == .escape) Host.cancelMark();
                    // Navigation and confirmation belong to the input method.
                    event.handle(@src(), wd);
                    continue;
                }
                if (suggestionKey(Host, state, key)) {
                    event.handle(@src(), wd);
                    follow = true;
                    continue;
                }
                if (key.code == .escape and !key.mod.command() and !key.mod.control() and !key.mod.alt()) {
                    if (state.pointer_hover) |*hover| {
                        if (!hover.card.empty()) {
                            hover.dismissed = true;
                            hover.card = .{};
                            Host.cancelPointerHover();
                            event.handle(@src(), wd);
                            continue;
                        }
                    }
                }
                if (shortcut(Host, key)) {
                    // Cocoa orders a printable key before its text event. A
                    // binding that accepts the key owns that stroke.
                    consumed_printable = !key.mod.command() and !key.mod.control() and isPrintable(key.code);
                    event.handle(@src(), wd);
                    follow = true;
                } else if (key.code == .space and key.mod.control() and !key.mod.command() and Host.requestSuggestions()) {
                    state.suggestion_index = 0;
                    event.handle(@src(), wd);
                } else if (actionFor(key)) |action| {
                    const now = Host.cursor() orelse cursor;
                    if (!state.wrap.move(Host, now, action)) Host.command(action);
                    event.handle(@src(), wd);
                    follow = true;
                }
            },
            .text => |text| {
                switch (text.action) {
                    .value => |value| {
                        if (value.selected) {
                            Host.changeMark(value.txt);
                        } else if (!consumed_printable and (value.txt.len != 0 or targeted)) {
                            state.suggestion_index = 0;
                            Host.commitText(value.txt);
                        }
                        consumed_printable = false;
                    },
                    .selection => |selection| {
                        if (state.ax_cursor) |old| {
                            const values = state.accessibility.items;
                            if (old.id == cursor.id and old.version == cursor.version and values.len != 0) {
                                const anchor = values[@min(selection.start, values.len - 1)];
                                const active = values[@min(selection.end, values.len - 1)];
                                Host.select(old, anchor, active);
                            }
                        }
                    },
                }
                event.handle(@src(), wd);
                follow = true;
            },
            else => {},
        }
    }
    return follow;
}

fn suggestionKey(comptime Host: type, state: *State, key: dvui.Event.Key) bool {
    if (key.mod.command() or key.mod.control() or key.mod.alt() or key.mod.shift()) return false;
    const rows = Host.suggestions(dvui.currentWindow().arena());
    if (rows.len == 0 or state.suggestion_rect.empty()) return false;
    const choice = @min(state.suggestion_index, rows.len - 1);
    switch (key.code) {
        .up => state.suggestion_index = choice -| 1,
        .down => state.suggestion_index = @min(choice + 1, rows.len - 1),
        .tab, .enter, .kp_enter => _ = Host.chooseLanguageResult(rows[choice].index),
        else => return false,
    }
    dvui.refresh(null, @src(), null);
    return true;
}

fn isPrintable(key: dvui.enums.Key) bool {
    return switch (key) {
        .a,
        .b,
        .c,
        .d,
        .e,
        .f,
        .g,
        .h,
        .i,
        .j,
        .k,
        .l,
        .m,
        .n,
        .o,
        .p,
        .q,
        .r,
        .s,
        .t,
        .u,
        .v,
        .w,
        .x,
        .y,
        .z,
        .zero,
        .one,
        .two,
        .three,
        .four,
        .five,
        .six,
        .seven,
        .eight,
        .nine,
        .space,
        .comma,
        .period,
        .slash,
        .backslash,
        .minus,
        .equal,
        .semicolon,
        .apostrophe,
        .left_bracket,
        .right_bracket,
        .grave,
        => true,
        else => false,
    };
}

pub fn shortcut(comptime Host: type, key: dvui.Event.Key) bool {
    const bindings = ui.keybindings;
    const name = switch (key.code) {
        .zero => "0",
        .one => "1",
        .two => "2",
        .three => "3",
        .four => "4",
        .five => "5",
        .six => "6",
        .seven => "7",
        .eight => "8",
        .nine => "9",
        .page_up => "pageup",
        .page_down => "pagedown",
        .left_bracket => "leftbracket",
        .right_bracket => "rightbracket",
        .apostrophe => "quote",
        .grave => "backtick",
        .kp_enter => "enter",
        else => @tagName(key.code),
    };
    const key_value = std.meta.stringToEnum(bindings.Key, name) orelse return false;
    var modifiers: std.EnumSet(bindings.Modifier) = .initEmpty();
    if (key.mod.control()) modifiers.insert(.ctrl);
    if (key.mod.alt()) modifiers.insert(.alt);
    if (key.mod.shift()) modifiers.insert(.shift);
    if (key.mod.command()) modifiers.insert(.cmd);
    return Host.shortcut(.{ .key = key_value, .modifiers = modifiers });
}

fn actionFor(key: dvui.Event.Key) ?actions.Action {
    const extend = key.mod.shift();
    if (key.mod.command()) return switch (key.code) {
        .a => .select_all,
        .c => .copy,
        .v => .paste,
        .x => .cut,
        .s => .save,
        .z => if (extend) .redo else .undo,
        .left => if (extend) .select_line_start else .line_start,
        .right => if (extend) .select_line_end else .line_end,
        .up => if (extend) .select_document_start else .document_start,
        .down => if (extend) .select_document_end else .document_end,
        else => null,
    };
    if (key.mod.control() or key.mod.alt()) return null;
    return switch (key.code) {
        .enter, .kp_enter => .newline,
        .tab => if (extend) null else .tab,
        .backspace => .backspace,
        .delete => .delete,
        .left => if (extend) .select_left else .left,
        .right => if (extend) .select_right else .right,
        .up => if (extend) .select_up else .up,
        .down => if (extend) .select_down else .down,
        .home => if (extend) .select_line_start else .line_start,
        .end => if (extend) .select_line_end else .line_end,
        else => null,
    };
}

fn handlePointer(
    comptime Host: type,
    state: *State,
    wd: *dvui.WidgetData,
    clip: dvui.RectScale,
    snapshot: ui.viewport.Snapshot,
    rows: []const Text,
    line_height: f32,
    cursor: Cursor,
) bool {
    var took_focus = false;
    const suggestions = if (!state.suggestion_rect.empty() and Host.suggestions(dvui.currentWindow().arena()).len != 0)
        state.suggestion_rect
    else
        dvui.Rect.Physical{};
    for (dvui.events()) |*event| {
        if (event.evt != .mouse or !dvui.eventMatch(event, .{ .id = wd.id, .r = clip.r })) continue;
        const mouse = event.evt.mouse;
        if (!dvui.captured(wd.id) and
            (suggestions.contains(mouse.p) or (state.pointer_hover != null and state.pointer_hover.?.card.contains(mouse.p)))) continue;
        switch (mouse.action) {
            .focus => {
                dvui.focusWidget(wd.id, null, event.num);
                took_focus = true;
                event.handle(@src(), wd);
            },
            .press => if (mouse.button == .left) {
                dvui.captureMouse(wd, event.num);
                state.pointer = mouse.p;
                const offset = hit(state, clip, snapshot, rows, line_height, mouse.p) orelse continue;
                Host.select(cursor, if (mouse.mod.shift()) cursor.anchor else offset, offset);
                event.handle(@src(), wd);
            },
            .motion => if (dvui.captured(wd.id)) {
                state.pointer = mouse.p;
                event.handle(@src(), wd);
            },
            .release => if (mouse.button == .left and dvui.captured(wd.id)) {
                if (hit(state, clip, snapshot, rows, line_height, mouse.p)) |offset| {
                    const updated = Host.cursor() orelse cursor;
                    Host.select(updated, updated.anchor, offset);
                }
                state.pointer = null;
                dvui.captureMouse(null, event.num);
                event.handle(@src(), wd);
            },
            .position => dvui.cursorSet(.ibeam),
            else => {},
        }
    }
    if (state.pointer) |point| {
        if (dvui.captured(wd.id)) {
            if (hit(state, clip, snapshot, rows, line_height, point)) |offset| {
                const updated = Host.cursor() orelse cursor;
                if (updated.caret != offset) Host.select(updated, updated.anchor, offset);
            }
            const scroll_extent = state.scroll.virtual_size.h * clip.s;
            dvui.scrollDrag(.{ .mouse_pt = point, .screen_rect = .{ .x = clip.r.x, .y = clip.r.y - state.scroll.viewport.y * clip.s, .w = clip.r.w, .h = scroll_extent } });
        } else state.pointer = null;
    }
    return took_focus;
}

fn hit(state: *State, clip: dvui.RectScale, snapshot: ui.viewport.Snapshot, rows: []const Text, height: f32, point: dvui.Point.Physical) ?usize {
    if (rows.len == 0) return null;
    const local = clip.pointFromPhysical(point);
    const y = std.math.clamp(local.y, 0, @max(0, state.scroll.viewport.h - 0.5));
    const absolute: usize = @intFromFloat(@max(0, state.scroll.viewport.y + y) / height);
    const index = @min(absolute -| snapshot.first, rows.len - 1);
    const line = snapshot.lines[index];
    const row = rows[index];
    if (row.shaped) |shaped| return line.start + row.visualHit(shaped.hit((local.x + state.scroll.viewport.x) * clip.s - 2));
    var offset: usize = 0;
    const text = row.visibleBytes();
    _ = row.font.textSizeEx(text, .{ .max_width = @max(0, local.x + state.scroll.viewport.x), .end_idx = &offset, .end_metric = .nearest });
    return line.start + row.visualHit(@min(offset, text.len));
}

fn clearPointerHover(comptime Host: type, state: *State) void {
    if (state.pointer_hover == null) return;
    state.pointer_hover = null;
    Host.cancelPointerHover();
}

fn hoverWordByte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_' or byte == '@' or byte >= 0x80;
}

const zig_help = std.StaticStringMap([]const u8).initComptime(.{
    .{ "@alignCast", "@alignCast\n\nChanges the alignment of a pointer to the alignment required by its result type. Zig checks the alignment at runtime when safety checks are enabled." },
    .{ "@import", "@import\n\nLoads a module or a source file and returns its top-level declarations." },
    .{ "@ptrCast", "@ptrCast\n\nConverts a pointer to the pointer type inferred from the surrounding expression. Use @alignCast to increase its alignment." },
    .{ "comptime", "comptime\n\nEvaluates an expression or block at compile time." },
    .{ "const", "const\n\nDeclares a binding that cannot be reassigned." },
    .{ "defer", "defer\n\nRuns an expression when execution leaves the current scope." },
    .{ "errdefer", "errdefer\n\nRuns an expression when execution leaves the current scope by returning an error." },
    .{ "fn", "fn\n\nDeclares a function or defines a function type." },
    .{ "return", "return\n\nExits the current function, optionally providing its result." },
    .{ "struct", "struct\n\nDefines a type with named fields and optional declarations." },
    .{ "try", "try\n\nUnwraps a successful error union or returns the error from the current function." },
    .{ "var", "var\n\nDeclares a binding that can be reassigned." },
});

fn drawPointerHover(
    comptime Host: type,
    state: *State,
    clip: dvui.RectScale,
    snapshot: ui.viewport.Snapshot,
    rows: []const Text,
    height: f32,
    current: Cursor,
    language: Language,
) void {
    const point = dvui.currentWindow().mouse_pt;
    const viewport = state.scroll.viewport;
    const target: PointerHover = target: {
        // The offscreen smoke window receives motion through DVUI rather than SDL.
        if ((!Host.smoke() and c.SDL_GetMouseFocus() == null) or !clip.r.contains(point) or !dvui.clipGet().contains(point)) {
            clearPointerHover(Host, state);
            return;
        }
        const former = state.pointer_hover;
        if (former) |previous| {
            if (previous.document == current.id and previous.version == current.version and
                std.meta.eql(previous.viewport, viewport) and previous.card.contains(point)) break :target previous;
        }
        const local = clip.pointFromPhysical(point);
        const row_number: usize = @intFromFloat(@max(0, local.y + viewport.y) / height);
        const index = row_number -| snapshot.first;
        if (index >= rows.len) {
            clearPointerHover(Host, state);
            return;
        }
        const line = snapshot.lines[index];
        const row = rows[index];
        const offset = (hit(state, clip, snapshot, rows, height, point) orelse line.start) -| line.start;
        var start = @min(offset, line.text.len);
        var end = start;
        while (start > 0 and hoverWordByte(line.text[start - 1])) start -= 1;
        while (end < line.text.len and hoverWordByte(line.text[end])) end += 1;
        const x = row.visualCaret(row.visualOffset(row.rendered(start), true), clip.s) - viewport.x;
        const right = row.visualCaret(row.visualOffset(row.rendered(end), false), clip.s) - viewport.x;
        if (start == end or std.ascii.isDigit(line.text[start]) or local.x < @min(x, right) or local.x > @max(x, right)) {
            clearPointerHover(Host, state);
            return;
        }
        const byte = row.visualOffset(row.rendered(start), true);
        const token = line.text[start..end];
        const request_offset = line.start + start + @intFromBool(token.len > 1 and token[0] == '@');
        for (row.highlights) |span| {
            if (span.start <= byte and byte < span.end and
                (std.meta.eql(span.color, theme.colors.code_comment) or std.meta.eql(span.color, theme.colors.code_string)))
            {
                clearPointerHover(Host, state);
                return;
            }
        }
        if (former) |previous| {
            if (previous.document == current.id and previous.version == current.version and
                previous.offset == request_offset and std.meta.eql(previous.viewport, viewport)) break :target previous;
        }
        clearPointerHover(Host, state);
        break :target .{
            .document = current.id,
            .version = current.version,
            .offset = request_offset,
            .due = dvui.frameTimeNS() + 450 * std.time.ns_per_ms,
            .viewport = viewport,
            .anchor = .{ .x = @min(x, right), .y = @as(f32, @floatFromInt(row_number)) * height - viewport.y, .h = height },
            .fallback = if (language.usesZls()) zig_help.get(token) orelse "" else "",
        };
    };
    state.pointer_hover = target;
    if (target.dismissed or dvui.frameTimeNS() < target.due) return;
    const documentation = Host.pointerHover(current, target.offset);
    const text = if (documentation.len != 0) documentation else target.fallback;
    if (text.len != 0) state.pointer_hover.?.card = drawHover(viewport, target.anchor, text, language);
}

fn paint(
    comptime Host: type,
    state: *State,
    wd: *dvui.WidgetData,
    clip: dvui.RectScale,
    snapshot: ui.viewport.Snapshot,
    rows: []const Text,
    font: dvui.Font,
    height: f32,
    current: Cursor,
    focused: bool,
    visual_count: usize,
    line_count: usize,
    hover: []const u8,
    language: Language,
) !void {
    const win = dvui.currentWindow();
    const ak = wd.accesskit_node();
    const previous_parent = win.accesskit.text_run_parent;
    if (ak != null) win.accesskit.text_run_parent = wd.id;
    defer win.accesskit.text_run_parent = previous_parent;
    const AX = dvui.AccessKit;
    var value: std.ArrayList(u8) = .empty;
    var ax_anchor: ?AX.TextPosition = null;
    var ax_focus: ?AX.TextPosition = null;
    var hover_anchor: ?dvui.Rect = null;
    var complete = snapshot.first == 0 and rows.len == visual_count and state.column == 0;
    const selection_start = @min(current.anchor, current.caret);
    const selection_end = @max(current.anchor, current.caret);
    const selection_color = if (focused) theme.colors.selection else theme.colors.accent_soft;
    state.accessibility.clearRetainingCapacity();
    state.ax_cursor = null;
    for (snapshot.lines, rows, snapshot.first..) |line, row, index| {
        complete = complete and !line.clipped;
        const rect: dvui.Rect = .{
            .x = -state.scroll.viewport.x,
            .y = @as(f32, @floatFromInt(index)) * height - state.scroll.viewport.y,
            .w = @max(1, row.width(clip.s) + 12),
            .h = height,
        };
        const scale: dvui.RectScale = .{ .r = clip.rectToPhysical(rect), .s = clip.s };
        if (line.number == current.line) {
            const highlight: dvui.Rect.Physical = .{ .x = clip.r.x, .y = scale.r.y, .w = clip.r.w, .h = scale.r.h };
            highlight.fill(.square, .{ .color = .{ .color = theme.colors.current_line } });
        }
        var run: ?*dvui.OverlayWidget = null;
        if (ak != null) run = dvui.overlay(@src(), .{ .rect = rect, .id_extra = index, .role = .text_run });
        defer if (run) |node| node.deinit();
        const byte_offset = value.items.len;
        const newline_after = line.last_segment and line.number + 1 < line_count;
        const rendered = if (newline_after) try std.mem.concat(win.arena(), u8, &.{ row.bytes, "\n" }) else row.bytes;
        if (run) |node| {
            if (rendered.len == 0) win.accesskit.textRunCreateEmpty(node.data().id, wd.id, index, scale.r);
            if (line.contains(current.anchor)) {
                const index_value = try std.unicode.utf8CountCodepoints(row.bytes[0..row.rendered(current.anchor - line.start)]);
                ax_anchor = .{ .node = node.data().id.asU64(), .character_index = index_value };
            }
            if (line.contains(current.caret)) {
                const index_value = try std.unicode.utf8CountCodepoints(row.bytes[0..row.rendered(current.caret - line.start)]);
                ax_focus = .{ .node = node.data().id.asU64(), .character_index = index_value };
            }
            try value.appendSlice(win.arena(), rendered);
            try state.accessibility.ensureUnusedCapacity(win.gpa, rendered.len);
            var tab_index: usize = 0;
            var extra: usize = 0;
            var origin: usize = 0;
            for (rendered, 0..) |byte, offset| {
                if (tab_index < row.tabs.len) {
                    const tab = row.tabs[tab_index];
                    if (offset == tab.rendered + tab.width) {
                        extra += tab.width - 1;
                        tab_index += 1;
                    }
                }
                if (tab_index < row.tabs.len and offset >= row.tabs[tab_index].rendered) {
                    const tab = row.tabs[tab_index];
                    origin = tab.original + @intFromBool(offset - tab.rendered >= (tab.width + 1) / 2);
                } else if (byte & 0xc0 != 0x80) {
                    origin = offset - extra;
                }
                state.accessibility.appendAssumeCapacity(line.start + origin);
            }
        }
        const from = row.rendered(std.math.clamp(selection_start, line.start, line.end) - line.start);
        const to = row.rendered(std.math.clamp(selection_end, line.start, line.end) - line.start);
        if (!line.clipped and newline_after and selection_start <= line.end and selection_end > line.end) {
            const newline: dvui.Rect = .{ .x = rect.x + row.visualCaret(row.visualOffset(row.bytes.len, true), clip.s), .y = rect.y, .w = row.font.textSize(" ").w, .h = height };
            clip.rectToPhysical(newline).fill(.square, .{ .color = .{ .color = selection_color } });
        }
        const ak_options: ?AX.TextRunOptions = if (run) |node| .{ .node_id = node.data().id, .node_parent_id = wd.id, .controlling_widget_id = wd.id, .line = index, .byte_offset = byte_offset } else null;
        const foreground = theme.colors.text;
        const custom_geometry = row.shaped != null or row.display != null;
        if (custom_geometry and from < to) {
            if (row.display) |display| {
                var segments = display.segments(from, to);
                while (segments.next()) |part| try paintSelection(row, scale, part, selection_color);
            } else try paintSelection(row, scale, .{ .start = from, .end = to }, selection_color);
        }
        if (row.shaped) |shaped| {
            try shaped.draw(scale, foreground);
        } else {
            try dvui.renderText(.{
                .font = row.font,
                .text = if (row.display != null) row.visibleBytes() else rendered,
                .rs = scale,
                .color = foreground,
                .gradient = syntaxGradient(row, scale),
                .sel_start = if (!custom_geometry and from < to) from else null,
                .sel_end = if (!custom_geometry and from < to) to else null,
                .sel_color = selection_color,
                .ak_opts = if (custom_geometry) null else ak_options,
            });
        }
        if (custom_geometry) {
            if (ak_options) |opts| try paintAccessibility(row, rendered, opts, scale);
        }
        if (current.line == line.number and line.contains(current.caret)) {
            const offset = row.rendered(current.caret - line.start);
            const x = rect.x + row.caret(offset, clip.s);
            const caret: dvui.Rect = .{ .x = x, .y = rect.y, .w = 1.5, .h = height };
            hover_anchor = caret;
            const on_screen = clip.rectToPhysical(caret);
            const caret_color = if (focused) theme.colors.text else theme.colors.muted;
            on_screen.fill(.square, .{ .color = .{ .color = caret_color } });
            if (!focused) continue;
            dvui.wantTextInput(on_screen.toNatural());
            const mark = Host.markedText();
            if (mark.len != 0) {
                const marked_font = fontFor(font, mark);
                var mark_rect = caret;
                mark_rect.w = @max(2, marked_font.textSize(mark).w + 4);
                const mark_screen = clip.rectToPhysical(mark_rect);
                mark_screen.fill(.square, .{ .color = .{ .color = theme.colors.selection } });
                try dvui.renderText(.{ .font = marked_font, .text = mark, .rs = .{ .r = mark_screen, .s = clip.s }, .color = theme.colors.text });
            }
        }
    }
    if (ak) |node| {
        AX.nodeAddAction(node, AX.Action.focus);
        AX.nodeAddAction(node, AX.Action.set_text_selection);
        if (complete) AX.nodeAddAction(node, AX.Action.set_value);
        if (Host.markedText().len != 0) AX.nodeSetDescription(node, "Text composition in progress");
        if (value.items.len == 0) AX.nodeSetValue(node, "") else AX.nodeSetValueWithLength(node, value.items.ptr, value.items.len);
        if (ax_focus) |focus| AX.nodeSetTextSelection(node, .{ .anchor = ax_anchor orelse focus, .focus = focus });
        if (snapshot.lines.len != 0) {
            try state.accessibility.append(win.gpa, snapshot.lines[snapshot.lines.len - 1].end);
            state.ax_cursor = current;
        }
    }
    if (focused and win.textInputRequested() == null) {
        dvui.wantTextInput(clip.r.toNatural());
    }
    state.suggestion_rect = .{};
    if (hover_anchor) |caret| {
        if (focused and Host.markedText().len == 0) drawSuggestions(Host, state, wd.id, caret);
        if (hover.len != 0 and state.suggestion_rect.empty()) _ = drawHover(state.scroll.viewport, caret, hover, language);
    }
}

fn drawSuggestions(comptime Host: type, state: *State, editor_id: dvui.Id, caret: dvui.Rect) void {
    const rows = Host.suggestions(dvui.currentWindow().arena());
    const viewport = state.scroll.viewport;
    if (rows.len == 0 or viewport.w < 116 or caret.y < 0 or caret.y + caret.h > viewport.h) return;
    const row_height = 23;
    const below = caret.y + caret.h + 4;
    const room = @max(caret.y - 4, viewport.h - below);
    if (room < row_height + 4) return;
    const count = @min(rows.len, 8, @as(usize, @intFromFloat(@floor((room - 4) / row_height))));
    const width = @min(430, viewport.w - 12);
    const height = @as(f32, @floatFromInt(count)) * row_height + 4;
    var list = dvui.box(@src(), .{ .dir = .vertical }, .{
        .rect = .{
            .x = std.math.clamp(caret.x, 6, viewport.w - width - 6),
            .y = if (below + height <= viewport.h) below else caret.y - height - 4,
            .w = width,
            .h = height,
        },
        .role = .list_box,
        .label = .{ .text = "Code suggestions" },
        .background = true,
        .color_fill = .{ .color = theme.colors.raised },
        .border = .all(1),
        .corners = .all(5),
        .padding = .all(1),
    });
    defer list.deinit();
    state.suggestion_rect = list.data().borderRectScale().r;
    const selected = @min(state.suggestion_index, rows.len - 1);
    const first = selected + 1 -| count;
    for (rows[first .. first + count], first..) |row, index| {
        const text = row.detail orelse "";
        const label = if (text.len == 0) row.label else if (std.mem.startsWith(u8, text, row.label)) text else std.fmt.allocPrint(dvui.currentWindow().arena(), "{s}    {s}", .{ row.label, text }) catch row.label;
        const options: dvui.Options = .{
            .id_extra = index,
            .min_size_content = .height(19),
            .expand = .horizontal,
            .margin = .{},
            .padding = .{ .x = 6, .w = 6, .y = 2, .h = 2 },
            .role = .list_box_option,
            .label = .{ .text = label },
            .color_fill = .{ .color = if (selected == index) theme.colors.selection else theme.colors.raised },
        };
        var button: dvui.ButtonWidget = undefined;
        button.init(@src(), .{}, options);
        button.processEvents();
        button.drawBackground();
        dvui.labelNoFmt(@src(), label, .{ .align_x = 0, .align_y = 0.5 }, options.strip().override(button.style()).override(.{ .gravity_x = 0, .gravity_y = 0.5, .role = .none }));
        button.drawFocus();
        if (button.data().accesskit_node()) |node| dvui.AccessKit.nodeSetSelected(node, selected == index);
        const clicked = button.clicked();
        button.deinit();
        if (clicked) {
            _ = Host.chooseLanguageResult(row.index);
            break;
        }
    }
    if (dvui.focusedWidgetId() != editor_id) dvui.focusWidget(editor_id, null, null);
}

fn drawHover(viewport: dvui.Rect, caret: dvui.Rect, source: []const u8, language: Language) dvui.Rect.Physical {
    if (viewport.w < 100 or viewport.h < 60 or caret.y + caret.h < 0 or caret.y >= viewport.h) return .{};
    const arena = dvui.currentWindow().arena();
    const hover = syntax.hover(arena, language, source) catch syntax.Hover{ .text = source };
    const text = hover.text;
    const width = @min(555, viewport.w - 12);
    const columns = @as(usize, @intFromFloat(@max(10, (width - 16) / 7)));
    var lines = std.mem.splitScalar(u8, text, '\n');
    var rows: usize = 0;
    while (lines.next()) |line| rows += @max(1, (line.len + columns - 1) / columns);
    rows = @min(12, rows);
    const height = @min(viewport.h - 12, @as(f32, @floatFromInt(rows)) * 18 + 18);
    const below = caret.y + caret.h;
    var card = dvui.box(@src(), .{ .dir = .vertical }, .{
        .rect = .{
            .x = std.math.clamp(caret.x, 6, viewport.w - width - 6),
            .y = if (below + height <= viewport.h) below else @max(6, caret.y - height),
            .w = width,
            .h = height,
        },
        .role = .tooltip,
        .label = .{ .text = text },
        .padding = dvui.Rect.all(6),
        .border = dvui.Rect.all(1),
        .corners = .all(5),
        .background = true,
        .color_fill = .{ .color = theme.colors.raised },
    });
    defer card.deinit();
    const rect = card.data().borderRectScale().r;
    var scroll = dvui.scrollArea(@src(), .{}, .{ .expand = .both });
    defer scroll.deinit();
    if (shaping.needsShaping(text)) {
        lines.reset();
        const scale = dvui.parentGet().screenRectScale(.{}).s;
        var index: usize = 0;
        var offset: usize = 0;
        var remaining = hover.highlights;
        while (lines.next()) |line| : (index += 1) {
            var count: usize = 0;
            while (count < remaining.len and remaining[count].start < offset + line.len) count += 1;
            const highlights: []syntax.Span = arena.dupe(syntax.Span, remaining[0..count]) catch &.{};
            for (highlights) |*span| {
                span.start -= offset;
                span.end -= offset;
            }
            remaining = remaining[count..];
            offset += line.len + 1;
            const raw: syntax.Hover = .{ .text = line, .highlights = highlights };
            const display = if (language.usesZls() and highlights.len != 0 and shaping.needsShaping(line))
                syntax.isolateHoverBuiltins(arena, raw) catch raw
            else
                raw;
            if (scale > 0) if (shaping.Line.sourceStyled(display.text, dvui.Font.theme(.body).size * scale, display.highlights)) |rendered| {
                defer rendered.deinit();
                var row = dvui.overlay(@src(), .{
                    .id_extra = index,
                    .expand = .horizontal,
                    .role = .none,
                    .min_size_content = .{ .w = (rendered.width + 4) / scale, .h = @ceil((rendered.ascent + rendered.descent) / scale) },
                });
                defer row.deinit();
                const row_rect = row.data().contentRectScale();
                const previous = dvui.clip(row_rect.r);
                defer dvui.clipSet(previous);
                rendered.draw(row_rect, theme.colors.text) catch {};
                continue;
            } else |_| {};
            dvui.labelNoFmt(@src(), line, .{}, .{ .id_extra = index, .role = .none, .color_text = .{ .color = theme.colors.text } });
        }
    } else {
        var contents = dvui.textLayout(@src(), .{}, .{ .expand = .horizontal, .role = .none, .color_text = .{ .color = theme.colors.text } });
        var end: usize = 0;
        for (hover.highlights) |span| {
            contents.addText(text[end..span.start], .{});
            contents.addText(text[span.start..span.end], .{ .color_text = .{ .color = span.color } });
            end = span.end;
        }
        contents.addText(text[end..], .{});
        contents.deinit();
    }
    return rect;
}

fn paintSelection(row: Text, scale: dvui.RectScale, range: inlay.Range, color: dvui.Color) !void {
    if (row.shaped) |shaped| {
        for (try shaped.boxes(dvui.currentWindow().arena(), range.start, range.end)) |span| {
            const selected: dvui.Rect.Physical = .{ .x = scale.r.x + span.left + 2, .y = scale.r.y, .w = span.right - span.left, .h = scale.r.h };
            selected.fill(.square, .{ .color = .{ .color = color } });
        }
    } else {
        const start = scale.r.x + row.visualCaret(range.start, scale.s) * scale.s;
        const end = scale.r.x + row.visualCaret(range.end, scale.s) * scale.s;
        const selected: dvui.Rect.Physical = .{ .x = start, .y = scale.r.y, .w = end - start, .h = scale.r.h };
        selected.fill(.square, .{ .color = .{ .color = color } });
    }
}

fn paintAccessibility(row: Text, source: []const u8, options: dvui.AccessKit.TextRunOptions, scale: dvui.RectScale) !void {
    const win = dvui.currentWindow();
    var positions: std.MultiArrayList(dvui.AccessKit.CharPositionInfo) = .empty;
    var chars = (try std.unicode.Utf8View.init(source)).iterator();
    var original_at: usize = 0;
    var visual_at: usize = 0;
    var units: c_long = 0;
    var x: f32 = 0;
    const visible = row.visibleBytes();
    while (chars.nextCodepointSlice()) |chr| {
        const advance = row.visualOffset(original_at, true);
        const gap = visible[visual_at..advance];
        const newline = chr[0] == '\n';
        const start: f32, const end: f32 = if (row.shaped) |line| measured: {
            units += shaping.utf16Offset(gap);
            const left = line.caretUnit(units) + 2;
            if (!newline) units += if (chr.len == 4) @as(c_long, 2) else 1;
            break :measured .{ left, line.caretUnit(units) + 2 };
        } else measured: {
            const left = x + row.font.textSize(gap).w * scale.s;
            break :measured .{ left, left + if (newline) @as(f32, 0) else row.font.textSize(chr).w * scale.s };
        };
        try positions.append(win.arena(), .{ .l = @intCast(chr.len), .x = @min(start, end), .w = @abs(end - start) });
        x = end;
        original_at += chr.len;
        visual_at = advance + if (newline) @as(usize, 0) else chr.len;
    }
    win.accesskit.textRunPopulate(source, options, &positions, scale.r);
    if (row.shaped) |line| {
        if (line.caret(0) > line.caret(line.text.len)) {
            if (win.accesskit.nodes.get(options.node_id)) |node| dvui.AccessKit.nodeSetTextDirection(node, dvui.AccessKit.TextDirection.right_to_left);
        }
    }
}

const Minimap = struct {
    document: ?u64 = null,
    version: u64 = 0,
    length: usize = 0,
    tab_size: usize = 0,
    smoke_bounds: dvui.Rect.Physical = .{},
    smoke_scrollbar_x: f32 = 0,
    rows: [ui.viewport.minimap_rows]ui.viewport.MinimapRow = undefined,

    fn draw(self: *Minimap, comptime Host: type, scroll: *dvui.ScrollInfo, cursor: Cursor, tab_size: usize, language: Language, allow_input: bool) void {
        var map = dvui.overlay(@src(), .{
            .expand = .vertical,
            .min_size_content = .width(108),
            .background = true,
            .color_fill = .{ .color = theme.colors.editor },
            .padding = .{ .x = 3, .w = 3, .y = 2 },
            .label = .{ .text = "Editor minimap" },
            .role = .slider,
        });
        defer map.deinit();
        const wd = map.data();
        const clip = wd.contentRectScale();
        const line_pixels = 3 * clip.s;
        const line_count = cursor.line_count;
        if (clip.r.empty() or line_pixels <= 0 or line_count == 0) return;
        const count = @min(line_count, ui.viewport.minimap_rows, @as(usize, @intFromFloat(@max(1, @floor(clip.r.h / line_pixels)))));
        const height = @min(clip.r.h, @as(f32, @floatFromInt(line_count)) * line_pixels);
        if (Host.smoke()) {
            self.smoke_bounds = clip.r;
            self.smoke_bounds.h = height;
        }
        const extent = scroll.virtual_size.h;
        if (extent <= 0) return;
        const thumb = height * @min(1, scroll.viewport.h / extent);
        if (allow_input) interact(scroll, wd, clip, height, thumb, extent);
        if (wd.accesskit_node()) |node| {
            const ax = dvui.AccessKit;
            ax.nodeAddAction(node, ax.Action.focus);
            ax.nodeSetMinNumericValue(node, 0);
            ax.nodeSetMaxNumericValue(node, scroll.scrollMax(.vertical));
            ax.nodeSetNumericValue(node, scroll.viewport.y);
        }

        const top = clip.r.y + height * scroll.viewport.y / extent;
        const highlight: dvui.Rect.Physical = .{ .x = clip.r.x, .y = top, .w = clip.r.w, .h = thumb };
        const viewport = highlight.intersect(clip.r);
        viewport.fill(.square, .{ .color = .{ .color = theme.colors.selection.opacity(0.44) } });
        if (self.document != cursor.id or self.version != cursor.version or self.length != count or self.tab_size != tab_size) {
            self.length = if (Host.sampleMinimap(cursor.id, self.rows[0..count], tab_size)) count else 0;
            self.document = cursor.id;
            self.version = cursor.version;
            self.tab_size = tab_size;
        }
        if (self.length != 0) {
            var map_rect = clip;
            map_rect.r.h = height;
            self.paint(map_rect, language) catch {};
        }
        if (dvui.focusedWidgetId() == wd.id) wd.focusBorder();
    }

    fn paint(self: *const Minimap, rect: dvui.RectScale, language: Language) !void {
        const width: u32 = @intFromFloat(@max(1, @ceil(rect.r.w)));
        const height: u32 = @intFromFloat(@max(1, @ceil(rect.r.h)));
        const win = dvui.currentWindow();
        var hash = std.hash.Wyhash.init(0x4d696e696d6170);
        hash.update(std.mem.asBytes(&self.document.?));
        hash.update(std.mem.asBytes(&self.version));
        hash.update(std.mem.asBytes(&self.length));
        hash.update(std.mem.asBytes(&self.tab_size));
        hash.update(std.mem.asBytes(&width));
        hash.update(std.mem.asBytes(&height));
        hash.update(&.{@intFromEnum(language)});
        hash.update(std.mem.asBytes(&theme.colors.text));
        hash.update(std.mem.asBytes(&theme.colors.code_keyword));
        const id = hash.final();
        const texture = win.texture_cache.get(id) orelse blk: {
            const arena = win.arena();
            const pixels = try arena.alloc(dvui.Color.PMA, @as(usize, width) * height);
            const bitmap = try shaping.Bitmap.init(pixels, width, height);
            defer bitmap.deinit();
            const band = rect.r.h / @as(f32, @floatFromInt(self.length));
            for (self.rows[0..self.length], 0..) |*row, index| {
                const source = row.text();
                if (source.len == 0) continue;
                const highlights = try syntax.spans(arena, language, source);
                const line = try shaping.Line.sourceStyled(source, band * 0.96, highlights);
                defer line.deinit();
                const y = @as(f32, @floatFromInt(height)) - @as(f32, @floatFromInt(index)) * band - (band + line.ascent - line.descent) / 2;
                bitmap.draw(line, 0, y, theme.colors.text);
            }
            const created = try dvui.Texture.create(pixels, .{ .width = width, .height = height, .interpolation = .nearest });
            win.texture_cache.add(win.gpa, id, created) catch created.destroyLater();
            break :blk created;
        };
        try dvui.renderTexture(texture, rect, .{});
    }

    fn interact(scroll: *dvui.ScrollInfo, wd: *dvui.WidgetData, clip: dvui.RectScale, height: f32, thumb: f32, extent: f32) void {
        dvui.tabIndexSet(wd.id, 3, clip.r);
        for (dvui.events()) |*event| {
            if (!dvui.eventMatch(event, .{ .id = wd.id, .r = clip.r })) continue;
            switch (event.evt) {
                .mouse => |mouse| {
                    switch (mouse.action) {
                        .focus => dvui.focusWidget(wd.id, null, event.num),
                        .press => {
                            if (mouse.button != .left) continue;
                            dvui.captureMouse(wd, event.num);
                            jump(scroll, mouse.p.y - clip.r.y, height, thumb, extent);
                        },
                        .motion => {
                            if (!dvui.captured(wd.id)) continue;
                            jump(scroll, mouse.p.y - clip.r.y, height, thumb, extent);
                        },
                        .release => {
                            if (mouse.button != .left or !dvui.captured(wd.id)) continue;
                            dvui.captureMouse(null, event.num);
                        },
                        else => continue,
                    }
                },
                .key => |key| {
                    if (key.action == .up or dvui.focusedWidgetId() != wd.id) continue;
                    const y = switch (key.code) {
                        .up, .page_up => scroll.viewport.y - scroll.viewport.h,
                        .down, .page_down => scroll.viewport.y + scroll.viewport.h,
                        .home => 0,
                        .end => extent,
                        else => continue,
                    };
                    scroll.scrollToOffset(.vertical, y);
                },
                else => continue,
            }
            event.handle(@src(), wd);
            dvui.refresh(null, @src(), wd.id);
        }
    }

    fn jump(scroll: *dvui.ScrollInfo, y: f32, height: f32, thumb: f32, extent: f32) void {
        scroll.scrollToOffset(.vertical, (y - thumb / 2) / height * extent);
    }
};
