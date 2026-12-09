const std = @import("std");
const foundation = @import("foundation");
const json = @import("json.zig");

pub const Key = enum { tab_size, insert_spaces, font_size, word_wrap, build_timeout_seconds, file_icon_theme, inlay_hints, minimap, suggest_on_type };
pub const Layer = enum { user, workspace };
pub const Source = enum { default, user, workspace };
pub const FileIconTheme = enum { minimal, colorful };
pub const Value = union(enum) { integer: i64, boolean: bool, file_icon_theme: FileIconTheme };
pub const Range = struct { min: i64, max: i64 };
pub const Descriptor = struct {
    name: []const u8,
    default: Value,
    scope: Layer,
    range: ?Range = null,

    fn validate(self: Descriptor, value: Value) ?json.Code {
        if (std.meta.activeTag(self.default) != std.meta.activeTag(value)) return .wrong_type;
        if (self.range) |range| {
            if (value.integer < range.min or value.integer > range.max) return .out_of_range;
        }
        return null;
    }
};

pub const descriptors: std.EnumArray(Key, Descriptor) = .init(.{
    .tab_size = .{ .name = "editor.tabSize", .default = .{ .integer = 4 }, .scope = .workspace, .range = .{ .min = 1, .max = 16 } },
    .insert_spaces = .{ .name = "editor.insertSpaces", .default = .{ .boolean = true }, .scope = .workspace },
    .font_size = .{ .name = "editor.fontSize", .default = .{ .integer = 14 }, .scope = .user, .range = .{ .min = 8, .max = 72 } },
    .inlay_hints = .{ .name = "editor.inlayHints", .default = .{ .boolean = false }, .scope = .user },
    .minimap = .{ .name = "editor.minimap", .default = .{ .boolean = true }, .scope = .user },
    .suggest_on_type = .{ .name = "editor.suggestOnType", .default = .{ .boolean = true }, .scope = .user },
    .word_wrap = .{ .name = "editor.wordWrap", .default = .{ .boolean = false }, .scope = .workspace },
    .file_icon_theme = .{ .name = "workbench.iconTheme", .default = .{ .file_icon_theme = .minimal }, .scope = .user },
    .build_timeout_seconds = .{ .name = "tasks.buildTimeoutSeconds", .default = .{ .integer = 120 }, .scope = .workspace, .range = .{ .min = 0, .max = 3600 } },
});

fn descriptorTableValid(table: std.EnumArray(Key, Descriptor)) bool {
    for (table.values, 0..) |descriptor, index| {
        if (descriptor.name.len == 0) return false;
        if (descriptor.range != null and descriptor.default != .integer) return false;
        if (descriptor.validate(descriptor.default) != null) return false;
        for (table.values[0..index]) |previous| {
            if (std.mem.eql(u8, previous.name, descriptor.name)) return false;
        }
    }
    return true;
}

comptime {
    if (!descriptorTableValid(descriptors)) @compileError("Invalid built-in setting descriptors");
}

pub fn findKey(name: []const u8) ?Key {
    for (std.enums.values(Key)) |key| {
        if (std.mem.eql(u8, name, descriptors.get(key).name)) return key;
    }
    return null;
}

pub const Values = std.EnumArray(Key, ?Value);
pub const empty_values: Values = .initFill(null);
pub const Effective = struct { value: Value, source: Source };
pub const Change = struct {
    layer: Layer,
    layer_keys: std.EnumSet(Key),
    effective_keys: std.EnumSet(Key),
};
pub const Event = foundation.events.Event(Change);

/// Application-thread state. Update commits the complete layer before notifying.
pub const Settings = struct {
    user: Values = empty_values,
    workspace: Values = empty_values,
    changed: Event,

    pub fn init(allocator: std.mem.Allocator) Settings {
        return .{ .changed = Event.init(allocator) };
    }

    pub fn get(self: *const Settings, key: Key) Effective {
        if (self.workspace.get(key)) |value| return .{ .value = value, .source = .workspace };
        if (self.user.get(key)) |value| return .{ .value = value, .source = .user };
        return .{ .value = descriptors.get(key).default, .source = .default };
    }

    pub fn replace(self: *Settings, layer: Layer, values: Values) error{InvalidSetting}!void {
        const target = switch (layer) {
            .user => &self.user,
            .workspace => &self.workspace,
        };
        var change: Change = .{ .layer = layer, .layer_keys = .initEmpty(), .effective_keys = .initEmpty() };
        var before: std.EnumArray(Key, Effective) = undefined;
        for (std.enums.values(Key)) |key| {
            const descriptor = descriptors.get(key);
            if (values.get(key)) |value| {
                if (descriptor.validate(value) != null or (layer == .workspace and descriptor.scope == .user))
                    return error.InvalidSetting;
            }
            if (!std.meta.eql(target.get(key), values.get(key))) change.layer_keys.insert(key);
            before.set(key, self.get(key));
        }
        if (change.layer_keys.count() == 0) return;
        target.* = values;
        var iter = change.layer_keys.iterator();
        while (iter.next()) |key| {
            if (!std.meta.eql(before.get(key), self.get(key))) change.effective_keys.insert(key);
        }
        self.changed.dispatch(change);
    }

    pub fn deinit(self: *Settings) void {
        self.changed.deinit();
        self.* = undefined;
    }
};

pub const Parsed = struct {
    values: Values = empty_values,
    usable: bool = true,
    diagnostics: json.Diagnostics,

    pub fn deinit(self: *Parsed) void {
        self.diagnostics.deinit();
        self.* = undefined;
    }
};

pub fn parse(allocator: std.mem.Allocator, layer: Layer, bytes: []const u8) error{OutOfMemory}!Parsed {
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
    parseDocument(&result, &doc, allocator, layer) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        result.diagnostics.deinit();
        result = .{ .usable = false, .diagnostics = .init(allocator) };
        try result.diagnostics.add(doc.diagnostic(switch (err) {
            error.ExpectedObject => .expected_object,
            error.EntryLimit => .too_many_entries,
            else => .malformed_json,
        }));
    };
    return result;
}

fn parseDocument(result: *Parsed, doc: *json.Document, allocator: std.mem.Allocator, layer: Layer) !void {
    if (try doc.scanner.peekNextTokenType() != .object_begin) return error.ExpectedObject;
    _ = try doc.scanner.next();
    var seen: std.EnumSet(Key) = .initEmpty();
    var count: usize = 0;
    while (true) : (count += 1) {
        switch (try doc.scanner.peekNextTokenType()) {
            .object_end => break,
            .string => {},
            else => return error.SyntaxError,
        }
        if (count == json.max_entries) return error.EntryLimit;
        var diagnostic = doc.diagnostic(.unknown_setting);
        const token = try doc.scanner.nextAllocMax(allocator, .alloc_always, json.max_bytes);
        const name = token.allocated_string;
        defer allocator.free(name);
        diagnostic.key = name;
        const value_type = try doc.scanner.peekNextTokenType();
        const raw = try doc.valueBytes();
        diagnostic.code = if (findKey(name)) |key| (try decode(result, allocator, layer, &seen, key, value_type, raw)) orelse continue else .unknown_setting;
        try result.diagnostics.add(diagnostic);
    }
    _ = try doc.scanner.next();
    if (try doc.scanner.next() != .end_of_document) return error.SyntaxError;
}

fn decode(result: *Parsed, allocator: std.mem.Allocator, layer: Layer, seen: *std.EnumSet(Key), key: Key, token: std.json.TokenType, raw: []const u8) error{OutOfMemory}!?json.Code {
    if (seen.contains(key)) {
        result.values.set(key, null);
        return .duplicate_setting;
    }
    seen.insert(key);
    const descriptor = descriptors.get(key);
    if (layer == .workspace and descriptor.scope == .user) return .wrong_scope;
    const value: Value = switch (token) {
        .true => .{ .boolean = true },
        .false => .{ .boolean = false },
        .number => blk: {
            if (descriptor.default != .integer or std.mem.indexOfAny(u8, raw, ".eE") != null) return .wrong_type;
            break :blk .{ .integer = std.fmt.parseInt(i64, raw, 10) catch return .out_of_range };
        },
        .string => blk: {
            if (descriptor.default != .file_icon_theme) return .wrong_type;
            const parsed = std.json.parseFromSlice(FileIconTheme, allocator, raw, .{}) catch |err| {
                if (err == error.OutOfMemory) return error.OutOfMemory;
                return .invalid_setting_value;
            };
            defer parsed.deinit();
            break :blk .{ .file_icon_theme = parsed.value };
        },
        else => return .wrong_type,
    };
    if (descriptor.validate(value)) |reason| return reason;
    result.values.set(key, value);
    return null;
}

test "descriptors reject duplicate names, invalid defaults and ranges on booleans" {
    try std.testing.expect(descriptorTableValid(descriptors));
    var broken = descriptors;
    broken.set(.word_wrap, broken.get(.insert_spaces));
    try std.testing.expect(!descriptorTableValid(broken));
    broken = descriptors;
    broken.getPtr(.tab_size).default = .{ .integer = 17 };
    try std.testing.expect(!descriptorTableValid(broken));
    broken = descriptors;
    broken.getPtr(.word_wrap).range = .{ .min = 0, .max = 1 };
    try std.testing.expect(!descriptorTableValid(broken));
}

test "JSON settings preserve valid siblings and reject duplicate keys, scope and type errors" {
    var parsed = try parse(std.testing.allocator, .workspace,
        \\{
        \\ "editor.tabSize": 2,
        \\ "editor.fontSize": 15,
        \\ "editor.insertSpaces": [false],
        \\ "editor.wordWrap": true,
        \\ "extension.unknown": {"nested": [1]},
        \\ "editor.tab\u0053ize": 8
        \\}
    );
    defer parsed.deinit();
    try std.testing.expect(parsed.usable);
    try std.testing.expectEqual(Value{ .boolean = true }, parsed.values.get(.word_wrap).?);
    try std.testing.expectEqual(null, parsed.values.get(.tab_size));
    const messages = parsed.diagnostics.items.items;
    try std.testing.expectEqual(@as(usize, 4), messages.len);
    try std.testing.expectEqual(.wrong_scope, messages[0].code);
    try std.testing.expectEqual(.wrong_type, messages[1].code);
    try std.testing.expectEqual(.unknown_setting, messages[2].code);
    try std.testing.expectEqual(.duplicate_setting, messages[3].code);
    try std.testing.expectEqual(@as(u64, 7), messages[3].line);
}

test "malformed and trailing settings never expose a partial document" {
    for ([_][]const u8{ "", "{\"editor.tabSize\":2,", "{\"editor.tabSize\":2} {}", "{\"editor.tabSize\":2,}" }) |input| {
        var parsed = try parse(std.testing.allocator, .user, input);
        defer parsed.deinit();
        try std.testing.expect(!parsed.usable);
        try std.testing.expectEqual(null, parsed.values.get(.tab_size));
        try std.testing.expectEqual(.malformed_json, parsed.diagnostics.items.items[0].code);
    }
}

test "file icon theme accepts the two theme names in user settings" {
    const Case = struct { layer: Layer, input: []const u8, choice: ?FileIconTheme = null, issue: ?json.Code = null };
    const cases = [_]Case{
        .{ .layer = .user, .input = "\"minimal\"", .choice = .minimal },
        .{ .layer = .user, .input = "\"colo\\u0072ful\"", .choice = .colorful },
        .{ .layer = .user, .input = "\"unknown\"", .issue = .invalid_setting_value },
        .{ .layer = .user, .input = "false", .issue = .wrong_type },
        .{ .layer = .workspace, .input = "\"colorful\"", .issue = .wrong_scope },
    };
    inline for (cases) |case| {
        var parsed = try parse(std.testing.allocator, case.layer, "{\"workbench.iconTheme\":" ++ case.input ++ "}");
        defer parsed.deinit();
        try std.testing.expect(parsed.usable);
        if (case.choice) |choice| {
            try std.testing.expectEqual(choice, parsed.values.get(.file_icon_theme).?.file_icon_theme);
            try std.testing.expectEqual(@as(usize, 0), parsed.diagnostics.items.items.len);
        } else {
            try std.testing.expectEqual(null, parsed.values.get(.file_icon_theme));
            try std.testing.expectEqual(case.issue.?, parsed.diagnostics.items.items[0].code);
        }
    }
}
