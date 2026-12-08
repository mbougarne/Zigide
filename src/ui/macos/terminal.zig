const std = @import("std");
const dvui = @import("dvui");
const shaping = @import("shaping.zig");
const syntax = @import("syntax.zig");
const theme = @import("theme.zig");

pub const State = struct {
    scrollback: usize = 0,
    composing: bool = false,
    focus_on_start: bool = false,
};

pub fn draw(comptime Host: type, state: *State, console: theme.ConsoleColors, allow_input: bool) ?dvui.Id {
    const previous = Host.terminalInfo();
    if (previous.status.len != 0)
        dvui.labelNoFmt(@src(), previous.status, .{}, .{ .role = .status });
    if (!previous.open) {
        state.* = .{};
        if (!Host.terminalActive() and dvui.button(@src(), "Start Terminal", .{}, .{ .tab_index = 3, .gravity_x = 0.5, .gravity_y = 0.5 })) {
            Host.startTerminal();
            state.focus_on_start = true;
            dvui.refresh(null, @src(), null);
        }
        return null;
    }
    var surface = dvui.overlay(@src(), .{
        .expand = .both,
        .background = true,
        .color_fill = .{ .color = console.background },
        .padding = .{ .x = 12, .w = 12, .y = 6 },
        .label = .{ .text = "Terminal screen" },
        .role = .multiline_text_input,
    });
    defer surface.deinit();
    const wd = surface.data();
    const clip = wd.contentRectScale();
    if (clip.r.empty() or clip.s <= 0) return wd.id;
    dvui.tabIndexSet(wd.id, 3, clip.r);
    if (allow_input and state.focus_on_start) {
        dvui.focusWidget(wd.id, null, null);
        state.focus_on_start = false;
    }
    const font: f32 = 12 * clip.s;
    const character = shaping.Line.source("M", font) catch return wd.id;
    defer character.deinit();
    const cell = @max(1, character.width);
    const line_height = @ceil(@max(character.ascent + character.descent, 17 * clip.s));
    const rows: u16 = @intFromFloat(std.math.clamp(@floor(clip.r.h / line_height), 1, 120));
    const cols: u16 = @intFromFloat(std.math.clamp(@floor((clip.r.w - 2) / cell), 2, 300));
    if (previous.running) Host.resizeTerminal(rows, cols);
    Host.terminalPalette(ansiPalette(console));
    const info = Host.terminalInfo();
    state.scrollback = @min(state.scrollback, info.history);
    if (allow_input) handleInput(Host, state, wd, clip, info.running, info.history, rows);
    const focused = allow_input and dvui.focusedWidgetId() == wd.id;
    if (!focused) state.composing = false;
    if (focused and info.running) dvui.wantTextInput(clip.r.toNatural());

    const old_clip = dvui.clipGet();
    dvui.clipSet(old_clip.intersect(clip.r));
    defer dvui.clipSet(old_clip);
    const arena = dvui.currentWindow().arena();
    var transcript: std.ArrayList(u8) = .empty;
    const shown = @min(@as(usize, rows), info.history + info.rows);
    const first = info.history + info.rows - shown -| state.scrollback;
    const position = Host.terminalCursor();
    for (0..shown) |index| {
        const data = Host.terminalRow(first + index, arena) catch break;
        if (index != 0) transcript.append(arena, '\n') catch break;
        transcript.appendSlice(arena, data.text) catch break;
        const row_rect: dvui.Rect.Physical = .{
            .x = clip.r.x,
            .y = clip.r.y + @as(f32, @floatFromInt(index)) * line_height,
            .w = clip.r.w,
            .h = line_height,
        };
        paintRow(data, .{ .r = row_rect, .s = clip.s }, cell, font, console, arena) catch {};
        if (position) |cursor| {
            if (first + index != info.history + cursor.row) continue;
            var caret: dvui.Rect.Physical = .{
                .x = row_rect.x + 2 + @as(f32, @floatFromInt(cursor.column)) * cell,
                .y = row_rect.y + 1,
                .w = cell,
                .h = row_rect.h - 2,
            };
            switch (cursor.shape) {
                .block => {},
                .underline => {
                    caret.y += caret.h - clip.s;
                    caret.h = clip.s;
                },
                .bar => caret.w = @max(1, clip.s),
            }
            if (focused or cursor.shape != .block) {
                caret.fill(.square, .{ .color = .{ .color = if (focused) console.text.opacity(0.8) else console.muted } });
            } else {
                caret.stroke(.square, .{ .thickness = @max(1, clip.s), .color = .{ .color = console.muted } });
            }
            if (focused and info.running) dvui.wantTextInput(caret.toNatural());
        }
    }
    if (state.scrollback != 0) {
        const h = clip.r.h * @as(f32, @floatFromInt(shown)) / @as(f32, @floatFromInt(info.history + info.rows));
        const offset = @as(f32, @floatFromInt(first)) * (clip.r.h - h) / @as(f32, @floatFromInt(info.history));
        const bar: dvui.Rect.Physical = .{ .x = clip.r.x + clip.r.w - clip.s, .y = clip.r.y + offset, .w = clip.s, .h = h };
        bar.fill(.square, .{ .color = .{ .color = theme.colors.muted } });
    }
    if (wd.accesskit_node()) |node| {
        const ax = dvui.AccessKit;
        ax.nodeAddAction(node, ax.Action.focus);
        if (transcript.items.len != 0) ax.nodeSetValueWithLength(node, transcript.items.ptr, transcript.items.len);
    }
    return wd.id;
}

fn paintRow(row: anytype, where: dvui.RectScale, cell: f32, size: f32, console: theme.ConsoleColors, arena: std.mem.Allocator) !void {
    var highlights: std.ArrayList(syntax.Span) = .empty;
    for (row.styles) |style| {
        if (style.background != std.math.maxInt(u32)) {
            const rect: dvui.Rect.Physical = .{
                .x = where.r.x + 2 + @as(f32, @floatFromInt(style.column)) * cell,
                .y = where.r.y,
                .w = @as(f32, @floatFromInt(style.width)) * cell,
                .h = where.r.h,
            };
            rect.fill(.square, .{ .color = .{ .color = color(style.background, console.text, console.background) } });
        }
        if (style.start >= row.text.len) continue;
        const foreground = color(style.foreground, console.background, console.text);
        if (style.rendition.underline or style.rendition.strike) {
            const decoration: dvui.Rect.Physical = .{
                .x = where.r.x + 2 + @as(f32, @floatFromInt(style.column)) * cell,
                .y = where.r.y + if (style.rendition.strike) where.r.h / 2 else where.r.h - 3 * where.s,
                .w = @as(f32, @floatFromInt(style.width)) * cell,
                .h = @max(1, where.s),
            };
            decoration.fill(.square, .{ .color = .{ .color = foreground } });
        }
        try highlights.append(arena, .{ .start = style.start, .end = @min(row.text.len, style.end), .color = foreground, .bold = style.rendition.bold, .italic = style.rendition.italic });
    }
    if (row.text.len == 0) return;
    const line = try shaping.Line.sourceStyled(row.text, size, highlights.items);
    defer line.deinit();
    try line.draw(where, console.text);
}

fn color(rgb: u32, reverse_default: dvui.Color, default: dvui.Color) dvui.Color {
    if (rgb == std.math.maxInt(u32)) return default;
    if (rgb == std.math.maxInt(u32) - 1) return reverse_default;
    return .{ .r = @truncate(rgb >> 16), .g = @truncate(rgb >> 8), .b = @truncate(rgb), .a = 255 };
}

fn ansiPalette(console: theme.ConsoleColors) [16]u32 {
    const normal = [_]dvui.Color{
        console.background,        console.err,                theme.colors.code_string, theme.colors.code_number,
        theme.colors.code_builtin, theme.colors.code_function, theme.colors.code_type,   console.text,
    };
    var palette: [16]u32 = undefined;
    for (normal, 0..) |entry, index| {
        palette[index] = packedColor(entry);
        palette[index + 8] = packedColor(if (index == 0) console.muted else dvui.Color.lerp(entry, console.text, 0.2));
    }
    return palette;
}

fn packedColor(entry: dvui.Color) u32 {
    return @as(u32, entry.r) << 16 | @as(u32, entry.g) << 8 | entry.b;
}

fn handleInput(comptime Host: type, state: *State, wd: *dvui.WidgetData, clip: dvui.RectScale, running: bool, history: usize, rows: u16) void {
    for (dvui.events()) |*event| {
        if (!dvui.eventMatch(event, .{ .id = wd.id, .r = clip.r })) continue;
        switch (event.evt) {
            .mouse => |mouse| switch (mouse.action) {
                .focus => dvui.focusWidget(wd.id, null, event.num),
                .wheel_y => |dy| {
                    const lines: usize = @intFromFloat(std.math.clamp(@ceil(@abs(dy) / 8), 1, 200));
                    state.scrollback = if (dy > 0) @min(history, state.scrollback + lines) else state.scrollback -| lines;
                },
                else => continue,
            },
            .text => |entry| {
                if (!running or dvui.focusedWidgetId() != wd.id) continue;
                switch (entry.action) {
                    .value => |value| {
                        state.composing = value.selected and value.txt.len != 0;
                        if (!value.selected and value.txt.len != 0) {
                            Host.terminalText(value.txt, false);
                            state.scrollback = 0;
                        }
                    },
                    else => continue,
                }
            },
            .key => |key| {
                if (key.action == .up or dvui.focusedWidgetId() != wd.id or state.composing) continue;
                if (key.mod.shift() and (key.code == .page_up or key.code == .page_down)) {
                    state.scrollback = if (key.code == .page_up) @min(history, state.scrollback + rows) else state.scrollback -| rows;
                } else {
                    if (!running or !sendKey(Host, key)) continue;
                    state.scrollback = 0;
                }
            },
            else => continue,
        }
        event.handle(@src(), wd);
        dvui.refresh(null, @src(), wd.id);
    }
}

fn sendKey(comptime Host: type, key: dvui.Event.Key) bool {
    if (key.mod.command()) {
        if (key.code != .v) return false;
        Host.terminalText(dvui.clipboardText(), true);
        return true;
    }
    const code = @intFromEnum(key.code);
    if (key.mod.control() and code >= @intFromEnum(dvui.enums.Key.a) and code <= @intFromEnum(dvui.enums.Key.z)) {
        Host.terminalControl(@as(u8, @intCast(code - @intFromEnum(dvui.enums.Key.a))) + 'a');
        return true;
    }
    const translated: Host.TerminalKey = switch (key.code) {
        .enter => .enter,
        .backspace => .backspace,
        .tab => .tab,
        .escape => .escape,
        .up => .up,
        .down => .down,
        .left => .left,
        .right => .right,
        .home => .home,
        .end => .end,
        .delete => .delete,
        .insert => .insert,
        .page_up => .page_up,
        .page_down => .page_down,
        else => return false,
    };
    Host.terminalKey(translated, key.mod.shift(), key.mod.alt(), key.mod.control());
    return true;
}
