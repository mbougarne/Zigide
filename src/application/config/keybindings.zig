const std = @import("std");
const commands = @import("commands");
const foundation = @import("foundation");
const json = @import("json.zig");

pub const Key = enum {
    a,
    b,
    c,
    d,
    e,
    f,
    g,
    h,
    i,
    j,
    k,
    l,
    m,
    n,
    o,
    p,
    q,
    r,
    s,
    t,
    u,
    v,
    w,
    x,
    y,
    z,
    @"0",
    @"1",
    @"2",
    @"3",
    @"4",
    @"5",
    @"6",
    @"7",
    @"8",
    @"9",
    f1,
    f2,
    f3,
    f4,
    f5,
    f6,
    f7,
    f8,
    f9,
    f10,
    f11,
    f12,
    left,
    right,
    up,
    down,
    home,
    end,
    pageup,
    pagedown,
    enter,
    escape,
    space,
    tab,
    backspace,
    delete,
    comma,
    period,
    slash,
    backslash,
    minus,
    plus,
    equal,
    semicolon,
    quote,
    leftbracket,
    rightbracket,
    backtick,
};

pub const Modifier = enum { ctrl, alt, shift, cmd };
pub const Stroke = struct {
    key: Key,
    modifiers: std.EnumSet(Modifier) = .initEmpty(),

    pub fn eql(self: Stroke, other: Stroke) bool {
        return self.key == other.key and self.modifiers.eql(other.modifiers);
    }
};

pub const Chord = struct {
    first: Stroke,
    second: ?Stroke = null,

    pub fn parse(text: []const u8) error{InvalidChord}!Chord {
        var parts = std.mem.tokenizeAny(u8, text, " \t");
        const first = try parseStroke(parts.next() orelse return error.InvalidChord);
        const second = if (parts.next()) |part| try parseStroke(part) else null;
        if (parts.next() != null) return error.InvalidChord;
        return .{ .first = first, .second = second };
    }

    pub fn eql(self: Chord, other: Chord) bool {
        if (!self.first.eql(other.first)) return false;
        if (self.second) |second| return if (other.second) |candidate| second.eql(candidate) else false;
        return other.second == null;
    }
};

fn parseStroke(text: []const u8) error{InvalidChord}!Stroke {
    var buffer: [32]u8 = undefined;
    if (text.len > buffer.len) return error.InvalidChord;
    const lower = std.ascii.lowerString(&buffer, text);
    var parts = std.mem.splitScalar(u8, lower, '+');
    var modifiers: std.EnumSet(Modifier) = .initEmpty();
    while (parts.next()) |part| {
        if (parts.peek() == null) {
            const key = std.meta.stringToEnum(Key, part) orelse return error.InvalidChord;
            return .{ .key = key, .modifiers = modifiers };
        }
        const modifier = std.meta.stringToEnum(Modifier, part) orelse return error.InvalidChord;
        if (modifiers.contains(modifier)) return error.InvalidChord;
        modifiers.insert(modifier);
    }
    return error.InvalidChord;
}

pub const Binding = struct { chord: Chord, command: []const u8, entry: usize };
pub const Source = enum { user, default };
pub const Candidate = struct {
    binding: Binding,
    source: Source,

    pub fn conflict(self: Candidate, other: Candidate) ?enum { same_chord, prefix } {
        if (!self.binding.chord.first.eql(other.binding.chord.first)) return null;
        if (self.binding.chord.eql(other.binding.chord)) return .same_chord;
        if (self.binding.chord.second == null or other.binding.chord.second == null) return .prefix;
        return null;
    }
};

pub const Parsed = struct {
    usable: bool = true,
    bindings: std.ArrayList(Binding) = .empty,
    diagnostics: json.Diagnostics,

    pub fn deinit(self: *Parsed) void {
        self.diagnostics.deinit();
        self.* = undefined;
    }
};

pub fn parse(allocator: std.mem.Allocator, bytes: []const u8) error{OutOfMemory}!Parsed {
    var result: Parsed = .{ .diagnostics = .init(allocator) };
    errdefer result.deinit();
    if (bytes.len > json.max_bytes) {
        result.usable = false;
        try result.diagnostics.add(.{ .code = .too_large });
        return result;
    }
    var doc = json.Document.init(allocator, bytes);
    defer doc.scanner.deinit();
    doc.scanner.enableDiagnostics(&doc.location);
    parseDocument(&result, &doc, allocator) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        result.deinit();
        result = .{ .usable = false, .diagnostics = .init(allocator) };
        try result.diagnostics.add(doc.diagnostic(switch (err) {
            error.ExpectedArray => .expected_array,
            error.EntryLimit => .too_many_entries,
            else => .malformed_json,
        }));
    };
    return result;
}

fn parseDocument(result: *Parsed, doc: *json.Document, allocator: std.mem.Allocator) !void {
    if (try doc.scanner.peekNextTokenType() != .array_begin) return error.ExpectedArray;
    _ = try doc.scanner.next();
    var index: usize = 0;
    while (try doc.scanner.peekNextTokenType() != .array_end) : (index += 1) {
        if (index == json.max_entries) return error.EntryLimit;
        var diagnostic = doc.diagnostic(.invalid_binding);
        diagnostic.entry = index + 1;
        const raw = try doc.valueBytes();
        const record = std.json.parseFromSlice(struct { key: []const u8, command: []const u8 }, allocator, raw, .{}) catch |err| {
            if (err == error.OutOfMemory) return err;
            try result.diagnostics.add(diagnostic);
            continue;
        };
        defer record.deinit();
        const chord = Chord.parse(record.value.key) catch {
            diagnostic.code = .invalid_chord;
            try result.diagnostics.add(diagnostic);
            continue;
        };
        if (record.value.command.len > 128 or !commands.validId(record.value.command)) {
            diagnostic.code = .invalid_command_id;
            try result.diagnostics.add(diagnostic);
            continue;
        }
        const owned = result.diagnostics.arena.allocator();
        try result.bindings.append(owned, .{
            .chord = chord,
            .command = try owned.dupe(u8, record.value.command),
            .entry = index + 1,
        });
    }
    _ = try doc.scanner.next();
    if (try doc.scanner.next() != .end_of_document) return error.SyntaxError;
}

pub const Candidates = struct {
    user: []const Binding,
    defaults: []const Binding,
    extensions: []const Binding = &.{},

    pub fn at(self: Candidates, index: usize) ?Candidate {
        if (index < self.user.len) return .{ .binding = self.user[self.user.len - 1 - index], .source = .user };
        const default_index = index - self.user.len;
        if (default_index < self.defaults.len) return .{ .binding = self.defaults[default_index], .source = .default };
        const extension_index = default_index - self.defaults.len;
        if (extension_index < self.extensions.len) return .{ .binding = self.extensions[extension_index], .source = .default };
        return null;
    }
};

pub const Input = struct {
    const timeout_ns = std.time.ns_per_s;
    pub const Result = enum { unmatched, waiting, dispatched };

    pending: ?struct { stroke: Stroke, since: foundation.clock.MonotonicTime } = null,

    /// Exact, eligible bindings take priority over prefixes. Within an exact
    /// match, later user entries win, followed by defaults in declaration order.
    /// The caller keeps candidate storage stable until this call returns.
    pub fn press(self: *Input, candidates: Candidates, registry: *commands.Registry, stroke: Stroke, now: foundation.clock.MonotonicTime, token: foundation.cancellation.Token) commands.DispatchError!Result {
        const pending = self.pending;
        self.pending = null;
        try token.check();
        if (pending) |previous| {
            if (now.ns >= previous.since.ns and now.ns -| previous.since.ns < timeout_ns) {
                if (try dispatchExact(candidates, registry, .{ .first = previous.stroke, .second = stroke }, token)) return .dispatched;
                if (stroke.key == .escape and stroke.modifiers.count() == 0) return .unmatched;
            }
        }
        if (try dispatchExact(candidates, registry, .{ .first = stroke }, token)) return .dispatched;
        var index: usize = 0;
        while (candidates.at(index)) |candidate| : (index += 1) {
            const chord = candidate.binding.chord;
            if (chord.second == null or !chord.first.eql(stroke)) continue;
            const registration = registry.lookup(candidate.binding.command) catch continue;
            registration.check(.none, token) catch |err| switch (err) {
                error.UnknownCommand, error.DisabledCommand, error.InvalidArguments => continue,
                else => return err,
            };
            self.pending = .{ .stroke = stroke, .since = now };
            return .waiting;
        }
        return .unmatched;
    }
};

fn dispatchExact(candidates: Candidates, registry: *commands.Registry, chord: Chord, token: foundation.cancellation.Token) commands.DispatchError!bool {
    var index: usize = 0;
    while (candidates.at(index)) |candidate| : (index += 1) {
        if (!candidate.binding.chord.eql(chord)) continue;
        registry.dispatch(candidate.binding.command, .none, token) catch |err| switch (err) {
            error.UnknownCommand, error.DisabledCommand, error.InvalidArguments => continue,
            else => return err,
        };
        return true;
    }
    return false;
}

test "normalizes modifiers and rejects repeated modifiers, missing keys and excess strokes" {
    const one = try Chord.parse("Shift+CMD+K ctrl+x");
    const two = try Chord.parse("cmd+shift+k Ctrl+X");
    try std.testing.expect(one.eql(two));
    for ([_][]const u8{ "cmd+cmd+k", "cmd+", "hyper+a", "cmd+q foo", "a b c", "a+cmd", "cmd++", " " }) |invalid|
        try std.testing.expectError(error.InvalidChord, Chord.parse(invalid));
}

test "keybinding JSON rejects bad siblings including duplicate fields" {
    var result = try parse(std.testing.allocator,
        \\[
        \\ {"key":"cmd+k cmd+x","command":"zigide.run"},
        \\ {"key":"cmd++","command":"zigide.run"},
        \\ {"key":"a","command":"unqualified"},
        \\ {"key":"a","key":"b","command":"zigide.run"},
        \\ 42,
        \\ {"key":"cmd+comma","command":"zigide.configure"}
        \\]
    );
    defer result.deinit();
    try std.testing.expect(result.usable);
    try std.testing.expectEqual(@as(usize, 2), result.bindings.items.len);
    try std.testing.expectEqual(@as(usize, 4), result.diagnostics.items.items.len);
    try std.testing.expectEqual(.invalid_chord, result.diagnostics.items.items[0].code);
    try std.testing.expectEqual(.invalid_binding, result.diagnostics.items.items[2].code);
    try std.testing.expectEqual(@as(?usize, 4), result.diagnostics.items.items[2].entry);
}
