//! A workspace shell and VT screen owned by the application thread.
const std = @import("std");
const c = @cImport({
    @cInclude("util.h");
    @cInclude("sys/ioctl.h");
    @cInclude("unistd.h");
    @cInclude("terminal_cells.h");
});

pub const max_columns = 300;
pub const max_rows = 120;
const history_limit = 1000;
const input_limit = 64 * 1024;
const HistoryLine = struct { cells: []align(@alignOf(usize)) u8, columns: c_int };

pub const CellStyle = struct {
    start: usize,
    end: usize,
    column: usize,
    width: usize,
    foreground: u32,
    background: u32,
    rendition: packed struct(u8) { bold: bool, italic: bool, underline: bool, strike: bool, reserved: u4 = 0 },
};

pub const Row = struct { text: []const u8, styles: []const CellStyle };
pub const Cursor = struct {
    row: usize,
    column: usize,
    shape: Shape = .block,

    pub const Shape = enum { block, underline, bar };
};
pub const Key = enum { enter, backspace, tab, escape, up, down, left, right, home, end, delete, insert, page_up, page_down };

pub const Terminal = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    vt: ?*c.VTerm = null,
    screen: ?*c.VTermScreen = null,
    pid: ?std.c.pid_t = null,
    fd: ?std.c.fd_t = null,
    rows: u16 = 12,
    columns: u16 = 80,
    cursor_visible: bool = true,
    cursor_shape: Cursor.Shape = .block,
    palette: ?[16]u32 = null,
    history: [history_limit]HistoryLine = undefined,
    history_head: usize = 0,
    history_len: usize = 0,
    input: std.ArrayList(u8) = .empty,
    input_start: usize = 0,
    status: []const u8 = "",
    stop_at: ?i96 = null,
    stopped_group: ?std.c.pid_t = null,

    pub fn init(a: std.mem.Allocator, io: std.Io) Terminal {
        return .{ .allocator = a, .io = io };
    }

    pub fn deinit(self: *Terminal) void {
        self.stop();
        if (self.pid) |pid| {
            self.signalGroups(.KILL);
            while (std.c.waitpid(pid, null, 0) < 0 and std.posix.errno(-1) == .INTR) {}
            self.pid = null;
        }
        self.input.deinit(self.allocator);
    }

    pub fn start(self: *Terminal, root: []const u8, parent: *const std.process.Environ.Map) !void {
        if (self.pid != null) return error.TerminalStillClosing;
        const shell = parent.get("SHELL") orelse "/bin/zsh";
        if (!std.fs.path.isAbsolute(shell)) return error.InvalidShellPath;
        const a = self.allocator;
        const exe = try a.dupeZ(u8, shell);
        defer a.free(exe);
        const cwd = try a.dupeZ(u8, root);
        defer a.free(cwd);
        var env = try parent.clone(a);
        defer env.deinit();
        try env.put("TERM", "xterm-256color");
        try env.put("COLORTERM", "truecolor");
        if (!env.contains("LANG")) try env.put("LANG", "en_US.UTF-8");
        if (!env.contains("CLICOLOR")) try env.put("CLICOLOR", "1");
        const block = try env.createPosixBlock(a, .{});
        defer block.deinit(a);

        self.clearScreen();
        const vt = c.vterm_new(self.rows, self.columns) orelse return error.TerminalAllocationFailed;
        self.vt = vt;
        errdefer self.clearScreen();
        self.screen = c.vterm_obtain_screen(vt) orelse return error.TerminalAllocationFailed;
        c.vterm_set_utf8(vt, 1);
        c.vterm_output_set_callback(vt, writeOutput, self);
        c.vterm_screen_set_callbacks(self.screen, &callbacks, self);
        c.vterm_screen_enable_altscreen(self.screen, 1);
        c.vterm_screen_enable_reflow(self.screen, true);
        c.vterm_screen_reset(self.screen, 1);
        self.cursor_visible = true;
        self.cursor_shape = .block;
        var size: c.struct_winsize = .{ .ws_row = self.rows, .ws_col = self.columns, .ws_xpixel = 0, .ws_ypixel = 0 };
        const argv = [_:null]?[*:0]const u8{ exe.ptr, "-l" };
        var fd: c_int = -1;
        const pid = c.forkpty(&fd, null, null, &size);
        if (pid < 0) return error.TerminalSpawnFailed;
        if (pid == 0) {
            // A GUI process has other threads. Only async-signal-safe calls
            // belong between fork and exec.
            if (std.c.chdir(cwd) != 0) std.c._exit(126);
            _ = std.c.execve(exe, &argv, block.slice.ptr);
            std.c._exit(127);
        }
        self.pid = pid;
        self.fd = fd;
        if (std.c.fcntl(fd, std.c.F.SETFD, @as(c_int, std.c.FD_CLOEXEC)) < 0 or
            std.c.fcntl(fd, std.c.F.SETFL, @as(c_int, @bitCast(@as(u32, @bitCast(std.posix.O{ .NONBLOCK = true }))))) < 0)
        {
            self.stop();
            return error.TerminalDescriptorFailed;
        }
        self.status = "";
    }

    pub fn resize(self: *Terminal, rows: u16, columns: u16) void {
        const h = std.math.clamp(rows, 1, max_rows);
        const w = std.math.clamp(columns, 2, max_columns);
        if (self.rows == h and self.columns == w) return;
        self.rows = h;
        self.columns = w;
        if (self.vt) |vt| c.vterm_set_size(vt, h, w);
        if (self.fd) |fd| {
            const size: c.struct_winsize = .{ .ws_row = h, .ws_col = w, .ws_xpixel = 0, .ws_ypixel = 0 };
            if (c.ioctl(fd, c.TIOCSWINSZ, &size) < 0) self.status = "Could not resize the terminal.";
        }
    }

    pub fn stop(self: *Terminal) void {
        if (self.pid != null and self.stop_at == null) {
            if (self.fd) |fd| {
                const group = c.tcgetpgrp(fd);
                if (group > 0) self.stopped_group = group;
            }
            self.signalGroups(.HUP);
            self.stop_at = std.Io.Clock.awake.now(self.io).nanoseconds + 250 * std.time.ns_per_ms;
        }
        self.closeMaster();
        self.clearScreen();
        self.status = if (self.pid == null) "" else "Closing terminal…";
    }

    fn signalGroups(self: *Terminal, signal: std.posix.SIG) void {
        const pid = self.pid orelse return;
        if (self.stopped_group) |group| if (group != pid) {
            _ = std.c.kill(-group, signal);
        };
        if (std.c.kill(-pid, signal) != 0) _ = std.c.kill(pid, signal);
    }

    fn closeMaster(self: *Terminal) void {
        if (self.fd) |fd| _ = c.close(fd);
        self.fd = null;
        self.input.clearRetainingCapacity();
        self.input_start = 0;
    }

    fn clearScreen(self: *Terminal) void {
        if (self.vt) |vt| c.vterm_free(vt);
        self.vt = null;
        self.screen = null;
        self.palette = null;
        _ = clearHistory(self);
    }

    pub fn tick(self: *Terminal) void {
        if (self.fd) |fd| {
            var output: [8192]u8 = undefined;
            for (0..8) |_| {
                const len = std.c.read(fd, &output, output.len);
                if (len > 0) {
                    _ = c.vterm_input_write(self.vt, &output, @intCast(len));
                    continue;
                }
                if (len < 0 and std.posix.errno(len) == .INTR) continue;
                if (len == 0 or std.posix.errno(len) != .AGAIN) self.closeMaster();
                break;
            }
            self.flushInput();
        }
        const pid = self.pid orelse return;
        if (self.stop_at) |deadline| {
            if (std.Io.Clock.awake.now(self.io).nanoseconds >= deadline) self.signalGroups(.KILL);
        }
        var wait_status: c_int = 0;
        const result = std.c.waitpid(pid, &wait_status, std.c.W.NOHANG);
        if (result == 0 or (result < 0 and std.posix.errno(result) == .INTR)) return;
        if (self.stop_at != null) {
            // The foreground job may ignore HUP even if the shell has exited.
            if (self.stopped_group) |group| if (group != pid) {
                _ = std.c.kill(-group, .KILL);
            };
            self.status = "";
        } else {
            self.status = if (wait_status == 0) "Shell exited" else "Shell exited with an error";
        }
        self.pid = null;
        self.stop_at = null;
        self.stopped_group = null;
        self.closeMaster();
    }

    fn flushInput(self: *Terminal) void {
        const fd = self.fd orelse return;
        const pending = self.input.items[self.input_start..];
        if (pending.len == 0) return;
        const written = std.c.write(fd, pending.ptr, pending.len);
        if (written < 0) {
            switch (std.posix.errno(written)) {
                .AGAIN, .INTR => return,
                else => {
                    self.status = "Could not write to the terminal.";
                    self.closeMaster();
                    return;
                },
            }
        }
        self.input_start += @intCast(written);
        if (self.input_start == self.input.items.len) {
            self.input.clearRetainingCapacity();
            self.input_start = 0;
        }
    }

    fn queueInput(self: *Terminal, bytes: []const u8) void {
        if (self.fd == null) return;
        if (bytes.len > input_limit - (self.input.items.len - self.input_start)) {
            self.status = "Terminal input is full. Wait for the shell and try again.";
            return;
        }
        if (self.input_start != 0) {
            const rest = self.input.items[self.input_start..];
            std.mem.copyForwards(u8, self.input.items, rest);
            self.input.shrinkRetainingCapacity(rest.len);
            self.input_start = 0;
        }
        self.input.appendSlice(self.allocator, bytes) catch {
            self.status = "Could not queue terminal input.";
        };
    }

    pub fn text(self: *Terminal, bytes: []const u8, paste: bool) void {
        const vt = self.vt orelse return;
        if (bytes.len == 0) return;
        // Account for both bracketed paste markers before queuing any part.
        if (bytes.len > input_limit - 12 -| (self.input.items.len - self.input_start)) {
            self.status = "Terminal input is too large.";
            return;
        }
        if (paste) c.vterm_keyboard_start_paste(vt);
        self.queueInput(bytes);
        if (paste) c.vterm_keyboard_end_paste(vt);
        self.flushInput();
    }

    pub fn control(self: *Terminal, letter: u8) void {
        const vt = self.vt orelse return;
        c.vterm_keyboard_unichar(vt, letter, c.VTERM_MOD_CTRL);
        self.flushInput();
    }

    pub fn key(self: *Terminal, value: Key, shift: bool, alt: bool, ctrl: bool) void {
        const vt = self.vt orelse return;
        const code: c.VTermKey = switch (value) {
            .enter => c.VTERM_KEY_ENTER,
            .backspace => c.VTERM_KEY_BACKSPACE,
            .tab => c.VTERM_KEY_TAB,
            .escape => c.VTERM_KEY_ESCAPE,
            .up => c.VTERM_KEY_UP,
            .down => c.VTERM_KEY_DOWN,
            .left => c.VTERM_KEY_LEFT,
            .right => c.VTERM_KEY_RIGHT,
            .home => c.VTERM_KEY_HOME,
            .end => c.VTERM_KEY_END,
            .delete => c.VTERM_KEY_DEL,
            .insert => c.VTERM_KEY_INS,
            .page_up => c.VTERM_KEY_PAGEUP,
            .page_down => c.VTERM_KEY_PAGEDOWN,
        };
        const mod = @as(c.VTermModifier, if (shift) c.VTERM_MOD_SHIFT else 0) |
            @as(c.VTermModifier, if (alt) c.VTERM_MOD_ALT else 0) |
            @as(c.VTermModifier, if (ctrl) c.VTERM_MOD_CTRL else 0);
        c.vterm_keyboard_key(vt, code, mod);
        self.flushInput();
    }

    pub fn cursor(self: *const Terminal) ?Cursor {
        const vt = self.vt orelse return null;
        if (!self.cursor_visible or self.fd == null) return null;
        var position: c.VTermPos = undefined;
        c.vterm_state_get_cursorpos(c.vterm_obtain_state(vt), &position);
        return .{ .row = @intCast(position.row), .column = @intCast(position.col), .shape = self.cursor_shape };
    }

    pub fn setPalette(self: *Terminal, colors: [16]u32) void {
        const vt = self.vt orelse return;
        if (self.palette) |previous| if (std.mem.eql(u32, &previous, &colors)) return;
        self.palette = colors;
        const state = c.vterm_obtain_state(vt);
        for (colors, 0..) |rgb, index| {
            var color: c.VTermColor = undefined;
            c.vterm_color_rgb(&color, @truncate(rgb >> 16), @truncate(rgb >> 8), @truncate(rgb));
            c.vterm_state_set_palette_color(state, @intCast(index), &color);
        }
    }

    pub fn row(self: *const Terminal, index: usize, a: std.mem.Allocator) !Row {
        const screen = self.screen orelse return .{ .text = "", .styles = &.{} };
        const history: ?HistoryLine = if (index < self.history_len) self.history[(self.history_head + index) % history_limit] else null;
        const row_index = index -| self.history_len;
        if (history == null and row_index >= self.rows) return .{ .text = "", .styles = &.{} };
        const cols: usize = if (history) |line| @intCast(line.columns) else self.columns;
        var bytes: std.ArrayList(u8) = .empty;
        var styles: std.ArrayList(CellStyle) = .empty;
        var text_end: usize = 0;
        var column: usize = 0;
        while (column < cols) {
            var cell: c.ZigideTerminalCell = undefined;
            c.zigide_vterm_cell(screen, if (history) |line| line.cells.ptr else null, @intCast(row_index), @intCast(column), &cell);
            const byte_start = bytes.items.len;
            const width: usize = @max(1, cell.width);
            if (cell.chars[0] == 0) {
                try bytes.append(a, ' ');
            } else {
                for (cell.chars) |point| {
                    if (point == 0) break;
                    var utf8: [4]u8 = undefined;
                    const len = if (point <= 0x10ffff) std.unicode.utf8Encode(@intCast(point), &utf8) catch 0 else 0;
                    try bytes.appendSlice(a, utf8[0..len]);
                }
                text_end = bytes.items.len;
            }
            if (cell.foreground != std.math.maxInt(u32) or cell.background != std.math.maxInt(u32) or cell.rendition != 0) {
                const last = styles.items.len;
                if (last != 0 and styles.items[last - 1].foreground == cell.foreground and
                    styles.items[last - 1].background == cell.background and
                    @as(u8, @bitCast(styles.items[last - 1].rendition)) == cell.rendition and
                    styles.items[last - 1].column + styles.items[last - 1].width == column)
                {
                    styles.items[last - 1].end = bytes.items.len;
                    styles.items[last - 1].width += width;
                } else try styles.append(a, .{ .start = byte_start, .end = bytes.items.len, .column = column, .width = width, .foreground = cell.foreground, .background = cell.background, .rendition = @bitCast(cell.rendition) });
            }
            column += width;
        }
        return .{ .text = bytes.items[0..text_end], .styles = styles.items };
    }

    const callbacks: c.VTermScreenCallbacks = .{ .damage = null, .moverect = null, .movecursor = moveCursor, .settermprop = setProperty, .bell = null, .resize = null, .sb_pushline = pushHistory, .sb_popline = popHistory, .sb_clear = clearHistory };

    fn setProperty(property: c.VTermProp, value: ?*c.VTermValue, user: ?*anyopaque) callconv(.c) c_int {
        const self: *Terminal = @ptrCast(@alignCast(user));
        switch (property) {
            c.VTERM_PROP_CURSORVISIBLE => self.cursor_visible = c.zigide_vterm_property_number(property, value) != 0,
            c.VTERM_PROP_CURSORSHAPE => self.cursor_shape = switch (c.zigide_vterm_property_number(property, value)) {
                c.VTERM_PROP_CURSORSHAPE_UNDERLINE => .underline,
                c.VTERM_PROP_CURSORSHAPE_BAR_LEFT => .bar,
                else => .block,
            },
            else => {},
        }
        return 1;
    }

    fn writeOutput(bytes: [*c]const u8, len: usize, user: ?*anyopaque) callconv(.c) void {
        const self: *Terminal = @ptrCast(@alignCast(user));
        self.queueInput(bytes[0..len]);
    }

    fn moveCursor(_: c.VTermPos, _: c.VTermPos, visible: c_int, user: ?*anyopaque) callconv(.c) c_int {
        const self: *Terminal = @ptrCast(@alignCast(user));
        self.cursor_visible = visible != 0;
        return 1;
    }

    fn pushHistory(cols: c_int, cells: ?*const c.VTermScreenCell, user: ?*anyopaque) callconv(.c) c_int {
        const self: *Terminal = @ptrCast(@alignCast(user));
        const len = @as(usize, @intCast(cols)) * c.zigide_vterm_cell_size();
        const copied = self.allocator.alignedAlloc(u8, .of(usize), len) catch return 0;
        @memcpy(copied, @as([*]const u8, @ptrCast(cells))[0..len]);
        if (self.history_len == history_limit) {
            self.allocator.free(self.history[self.history_head].cells);
            self.history_head = (self.history_head + 1) % history_limit;
            self.history_len -= 1;
        }
        self.history[(self.history_head + self.history_len) % history_limit] = .{ .cells = copied, .columns = cols };
        self.history_len += 1;
        return 1;
    }

    fn popHistory(cols: c_int, cells: ?*c.VTermScreenCell, user: ?*anyopaque) callconv(.c) c_int {
        const self: *Terminal = @ptrCast(@alignCast(user));
        if (self.history_len == 0) return 0;
        self.history_len -= 1;
        const line = self.history[(self.history_head + self.history_len) % history_limit];
        c.zigide_vterm_restore_line(cells, cols, line.cells.ptr, line.columns);
        self.allocator.free(line.cells);
        return 1;
    }

    fn clearHistory(user: ?*anyopaque) callconv(.c) c_int {
        const self: *Terminal = @ptrCast(@alignCast(user));
        for (0..self.history_len) |index| self.allocator.free(self.history[(self.history_head + index) % history_limit].cells);
        self.history_head = 0;
        self.history_len = 0;
        return 1;
    }
};

test "interactive PTY uses workspace cwd, resizes, interrupts and retains Arabic scrollback" {
    const a = std.testing.allocator;
    const io = std.testing.io;
    var dir = std.testing.tmpDir(.{});
    defer dir.cleanup();
    var root_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root = root_buffer[0..try dir.dir.realPath(io, &root_buffer)];
    var environment: std.process.Environ.Map = .init(a);
    defer environment.deinit();
    try environment.put("SHELL", "/bin/sh");
    try environment.put("HOME", root);
    try environment.put("PATH", "/usr/bin:/bin");

    var term = Terminal.init(a, io);
    defer term.deinit();
    term.resize(8, 86);
    try term.start(root, &environment);
    term.text("stty size; pwd; printf '%s%s\\n' 'مرحبا' '😀'\r", false);
    try awaitOutput(&term, "8 86");
    try awaitOutput(&term, root);
    try awaitOutput(&term, "مرحبا😀");
    term.resize(6, 70);
    term.text("stty size; i=0; while [ \"$i\" -lt 15 ]; do echo item-$i; i=$((i+1)); done\r", false);
    try awaitOutput(&term, "6 70");
    try awaitOutput(&term, "item-14");
    try std.testing.expect(term.history_len != 0);
    try awaitOutput(&term, "مرحبا😀");

    term.text("echo signal-ready; sleep 60\r", false);
    try awaitOutput(&term, "signal-ready");
    try std.Io.sleep(io, .fromMilliseconds(100), .awake);
    term.control('c');
    term.text("printf 'interrupt-%s\\n' ok\r", false);
    try awaitOutput(&term, "interrupt-ok");

    var colors = [_]u32{0} ** 16;
    colors[1] = 0xce572b;
    term.setPalette(colors);
    term.text("printf '\\033[1;3;4;31mstyled-%s\\033[0m\\n\\033[5 q' output\r", false);
    try awaitOutput(&term, "styled-output");
    {
        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();
        for (0..term.history_len + term.rows) |index| {
            const line = try term.row(index, arena.allocator());
            if (!std.mem.eql(u8, line.text, "styled-output")) continue;
            try std.testing.expectEqual(@as(usize, 1), line.styles.len);
            const style = line.styles[0];
            try std.testing.expectEqual(colors[1], style.foreground);
            try std.testing.expect(style.rendition.bold and style.rendition.italic and style.rendition.underline);
            break;
        } else return error.MissingStyledTerminalRow;
        try std.testing.expectEqual(Cursor.Shape.bar, term.cursor().?.shape);
    }

    term.stop();
    for (0..100) |_| {
        term.tick();
        if (term.pid == null) break;
        try std.Io.sleep(io, .fromMilliseconds(10), .awake);
    }
    try std.testing.expectEqual(@as(?std.c.pid_t, null), term.pid);
    try std.testing.expectEqual(@as(usize, 0), term.history_len);
}

fn awaitOutput(terminal: *Terminal, wanted: []const u8) !void {
    for (0..200) |_| {
        terminal.tick();
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        for (0..terminal.history_len + terminal.rows) |index| {
            const line = try terminal.row(index, arena.allocator());
            if (std.mem.indexOf(u8, line.text, wanted) != null) return;
        }
        try std.Io.sleep(terminal.io, .fromMilliseconds(10), .awake);
    }
    std.debug.print("Terminal did not display: {s}\n", .{wanted});
    return error.MissingTerminalOutput;
}
