//! Bounded validation of the public v1 manifest and its declarative data.
const std = @import("std");
const commands = @import("commands");
const Chord = @import("config/keybindings.zig").Chord;
const Value = std.json.Value;
const Object = std.json.ObjectMap;

pub const max_bytes = 64 * 1024;
pub const max_depth = 24;

pub const Contribution = struct {
    id: []const u8,
    title: []const u8,
};
pub const Binding = struct {
    command: []const u8,
    key: Chord,
};
pub const Language = struct {
    id: []const u8,
    name: []const u8,
    extensions: []const []const u8,
    filenames: []const []const u8,
};
pub const Activation = union(enum) {
    command: []const u8,
    language: []const u8,
    startup,
};
pub const Version = struct { major: u16, minor: u16 };
pub const Identity = struct {
    id: []const u8,
    version: []const u8,
    name: []const u8,
};
pub const Manifest = struct {
    identity: Identity,
    protocol: Version,
    native: ?[]const u8,
    executable_package: bool,
    commands: []const Contribution,
    task_providers: []const Contribution,
    keybindings: []const Binding,
    languages: []const Language,
    activation: []const Activation,
    permissions: []const []const u8,
    required: []const []const u8,
};

pub const ParseError = std.mem.Allocator.Error || error{
    ManifestTooLarge,
    ManifestTooDeep,
    MalformedManifest,
    InvalidManifest,
    InvalidPackagePath,
    UnsupportedManifestVersion,
};

pub fn decode(allocator: std.mem.Allocator, bytes: []const u8) ParseError!Value {
    try validateJson(bytes, max_bytes);
    return std.json.parseFromSliceLeaky(Value, allocator, bytes, .{ .allocate = .alloc_always, .duplicate_field_behavior = .@"error" }) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.MalformedManifest,
    };
}

pub fn validateJson(bytes: []const u8, limit: usize) ParseError!void {
    if (bytes.len > limit) return error.ManifestTooLarge;
    if (!std.unicode.utf8ValidateSlice(bytes) or std.mem.startsWith(u8, bytes, "\xef\xbb\xbf")) return error.MalformedManifest;
    var depth: usize = 0;
    var in_string = false;
    var escaped = false;
    for (bytes) |byte| {
        if (in_string) {
            if (escaped) {
                escaped = false;
            } else if (byte == '\\') {
                escaped = true;
            } else if (byte == '"') in_string = false;
            continue;
        }
        switch (byte) {
            '"' => in_string = true,
            '{', '[' => {
                depth += 1;
                if (depth > max_depth) return error.ManifestTooDeep;
            },
            '}', ']' => depth -|= 1,
            else => {},
        }
    }
}

pub fn supports(permission: []const u8) bool {
    const known: []const []const u8 = &.{ "commands:execute", "tasks:provide", "documents:read", "diagnostics:publish", "notifications:show", "output:write" };
    return includes(known, permission);
}

pub fn identity(value: Value) ?Identity {
    const input = object(value) catch return null;
    const id = packageId(input.get("id")) catch return null;
    const version = text(input.get("version"), 64) catch return null;
    if (!validVersion(version)) return null;
    const name = text(input.get("displayName"), 160) catch return null;
    return .{ .id = id, .version = version, .name = name };
}

fn validVersion(version: []const u8) bool {
    // The schema bounds the text length, while SemVer does not bound numeric identifiers.
    const build = std.mem.indexOfScalar(u8, version, '+');
    const release = version[0..(build orelse version.len)];
    if (build) |index| if (!versionIdentifiers(version[index + 1 ..], false)) return false;
    const prerelease = std.mem.indexOfScalar(u8, release, '-');
    if (prerelease) |index| if (!versionIdentifiers(release[index + 1 ..], true)) return false;
    var components = std.mem.splitScalar(u8, release[0..(prerelease orelse release.len)], '.');
    for (0..3) |_| {
        const component = components.next() orelse return false;
        if (component.len == 0 or (component.len > 1 and component[0] == '0')) return false;
        for (component) |byte| if (!std.ascii.isDigit(byte)) return false;
    }
    return components.next() == null;
}

fn versionIdentifiers(input: []const u8, reject_numeric_leading_zero: bool) bool {
    var parts = std.mem.splitScalar(u8, input, '.');
    while (parts.next()) |part| {
        if (part.len == 0) return false;
        var numeric = true;
        for (part) |byte| {
            if (!std.ascii.isAlphanumeric(byte) and byte != '-') return false;
            numeric = numeric and std.ascii.isDigit(byte);
        }
        if (reject_numeric_leading_zero and numeric and part.len > 1 and part[0] == '0') return false;
    }
    return true;
}

pub fn parse(a: std.mem.Allocator, root: Value, declared_identity: Identity) ParseError!Manifest {
    const input = try object(root);
    const generation = input.get("manifestVersion") orelse return error.InvalidManifest;
    if (generation != .integer or generation.integer < 1) return error.InvalidManifest;
    if (generation.integer != 1) return error.UnsupportedManifestVersion;
    try closed(input, &.{ "manifestVersion", "id", "version", "displayName", "description", "protocol", "entrypoints", "activationEvents", "contributes", "permissions", "requiredPermissions", "metadata" });
    if (input.get("description")) |description| _ = try text(description, 600);
    if (input.get("metadata")) |metadata| try checkMetadata(metadata);
    const version = try object(input.get("protocol"));
    try closed(version, &.{ "major", "minor" });
    const major = try integer(version.get("major"), 1, 65535);
    const minor = try integer(version.get("minor"), 0, 65535);
    const contributions = try object(input.get("contributes"));
    try closed(contributions, &.{ "commands", "keybindings", "languages", "taskProviders" });
    const command_list = try contributionsOf(a, contributions.get("commands"), declared_identity.id, 32);
    const providers = try contributionsOf(a, contributions.get("taskProviders"), declared_identity.id, 16);
    const bindings = try parseBindings(a, contributions.get("keybindings"), command_list);
    const permissions = try parseStrings(a, input.get("permissions"), 16, 64);
    for (permissions) |permission| try capability(permission);
    const required = try parseStrings(a, input.get("requiredPermissions"), 16, 64);
    for (required) |permission| if (!includes(permissions, permission)) return error.InvalidManifest;
    if (command_list.len > 0 and !includes(permissions, "commands:execute")) return error.InvalidManifest;
    if (providers.len > 0 and !includes(permissions, "tasks:provide")) return error.InvalidManifest;

    const entrypoints = input.get("entrypoints");
    const native = if (entrypoints) |map| try parseEntrypoints(map) else null;
    const actions = try parseActivation(a, input.get("activationEvents"), command_list);
    if (entrypoints != null) {
        if (actions.len == 0) return error.InvalidManifest;
    } else if (actions.len != 0 or permissions.len != 0 or command_list.len != 0 or providers.len != 0 or bindings.len != 0) {
        return error.InvalidManifest;
    }
    return .{
        .identity = declared_identity,
        .protocol = .{ .major = major, .minor = minor },
        .native = native,
        .executable_package = entrypoints != null,
        .commands = command_list,
        .task_providers = providers,
        .keybindings = bindings,
        .languages = try parseLanguages(a, contributions.get("languages")),
        .activation = actions,
        .permissions = permissions,
        .required = required,
    };
}

pub fn supportsRequired(permissions: []const []const u8) bool {
    for (permissions) |permission| if (!supports(permission)) return false;
    return true;
}

fn object(optional: ?Value) ParseError!Object {
    const raw = optional orelse return error.InvalidManifest;
    return if (raw == .object) raw.object else error.InvalidManifest;
}

fn closed(input: Object, names: []const []const u8) ParseError!void {
    for (input.keys()) |key| if (!includes(names, key)) return error.InvalidManifest;
}

fn integer(optional: ?Value, low: i64, high: i64) ParseError!u16 {
    const raw = optional orelse return error.InvalidManifest;
    if (raw != .integer or raw.integer < low or raw.integer > high) return error.InvalidManifest;
    return @intCast(raw.integer);
}

fn list(optional: ?Value, max: usize) ParseError![]const Value {
    const raw = optional orelse return &.{};
    if (raw != .array or raw.array.items.len > max) return error.InvalidManifest;
    return raw.array.items;
}

fn text(optional: ?Value, max: usize) ParseError![]const u8 {
    const raw = optional orelse return error.InvalidManifest;
    if (raw != .string or raw.string.len == 0 or raw.string.len > 4 * max) return error.InvalidManifest;
    for (raw.string) |byte| if (std.ascii.isControl(byte)) return error.InvalidManifest;
    if ((std.unicode.utf8CountCodepoints(raw.string) catch return error.InvalidManifest) > max) return error.InvalidManifest;
    return raw.string;
}

fn includes(items: []const []const u8, target: []const u8) bool {
    for (items) |item| if (std.mem.eql(u8, item, target)) return true;
    return false;
}

fn lowerLetter(byte: u8) bool {
    return byte >= 'a' and byte <= 'z';
}

fn lowerAlphanumeric(byte: u8) bool {
    return lowerLetter(byte) or std.ascii.isDigit(byte);
}

fn lowerToken(value: []const u8) bool {
    if (value.len == 0 or !lowerLetter(value[0])) return false;
    for (value[1..]) |byte| if (!lowerAlphanumeric(byte) and byte != '-') return false;
    return true;
}

fn packageId(raw: ?Value) ParseError![]const u8 {
    const id = try text(raw, 96);
    var segments = std.mem.splitScalar(u8, id, '.');
    var count: usize = 0;
    while (segments.next()) |segment| : (count += 1) {
        if (!lowerToken(segment) or segment[segment.len - 1] == '-' or std.mem.indexOf(u8, segment, "--") != null) return error.InvalidManifest;
    }
    if (count < 2) return error.InvalidManifest;
    return id;
}

fn capability(value: []const u8) ParseError!void {
    const colon = std.mem.indexOfScalar(u8, value, ':') orelse return error.InvalidManifest;
    if (!lowerToken(value[0..colon]) or !lowerToken(value[colon + 1 ..])) return error.InvalidManifest;
}

pub fn checkMetadata(value: Value) ParseError!void {
    const metadata = try object(value);
    if (metadata.count() > 8) return error.InvalidManifest;
    for (metadata.keys(), metadata.values()) |key, item| {
        if (key.len < 3 or key.len > 32 or !std.mem.startsWith(u8, key, "x-") or !lowerToken(key[2..])) return error.InvalidManifest;
        switch (item) {
            .string => if (item.string.len != 0) {
                _ = try text(item, 128);
            },
            .integer => if (item.integer < 0 or item.integer > 2147483647) return error.InvalidManifest,
            .bool, .null => {},
            else => return error.InvalidManifest,
        }
    }
}

fn parseStrings(a: std.mem.Allocator, raw: ?Value, limit: usize, length: usize) ParseError![]const []const u8 {
    const values = try list(raw, limit);
    const out = try a.alloc([]const u8, values.len);
    for (values, 0..) |item, i| {
        out[i] = try text(item, length);
        if (includes(out[0..i], out[i])) return error.InvalidManifest;
    }
    return out;
}

fn ownedId(raw: ?Value, owner: []const u8) ParseError![]const u8 {
    const id = try text(raw, 120);
    if (!commands.validId(id) or id.len <= owner.len or id[owner.len] != '.' or !std.mem.startsWith(u8, id, owner)) return error.InvalidManifest;
    return id;
}

fn hasContribution(items: []const Contribution, id: []const u8) bool {
    for (items) |item| if (std.mem.eql(u8, item.id, id)) return true;
    return false;
}

fn contributionsOf(a: std.mem.Allocator, optional: ?Value, owner: []const u8, limit: usize) ParseError![]const Contribution {
    const values = try list(optional, limit);
    const out = try a.alloc(Contribution, values.len);
    for (values, 0..) |raw, i| {
        const item = try object(raw);
        try closed(item, &.{ "id", "title" });
        const id = try ownedId(item.get("id"), owner);
        if (hasContribution(out[0..i], id)) return error.InvalidManifest;
        out[i] = .{ .id = id, .title = try text(item.get("title"), 160) };
    }
    return out;
}

fn parseBindings(a: std.mem.Allocator, optional: ?Value, owned: []const Contribution) ParseError![]const Binding {
    const values = try list(optional, 32);
    const out = try a.alloc(Binding, values.len);
    for (values, out) |raw, *binding| {
        const item = try object(raw);
        try closed(item, &.{ "command", "key" });
        const id = try text(item.get("command"), 120);
        if (!hasContribution(owned, id)) return error.InvalidManifest;
        const key = try text(item.get("key"), 48);
        for (key) |byte| if (!lowerAlphanumeric(byte) and std.mem.indexOfScalar(u8, "+_-", byte) == null) return error.InvalidManifest;
        const chord = Chord.parse(key) catch return error.InvalidManifest;
        if (chord.second != null) return error.InvalidManifest;
        binding.* = .{ .command = id, .key = chord };
    }
    return out;
}

fn baseName(name: []const u8) bool {
    return name.len != 0 and !std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..") and std.mem.indexOfAny(u8, name, "/\\:") == null;
}

pub fn validPath(path: []const u8) bool {
    if (path.len == 0 or path.len > 1024 or !std.unicode.utf8ValidateSlice(path)) return false;
    for (path) |byte| if (std.ascii.isControl(byte)) return false;
    var segments = std.mem.splitScalar(u8, path, '/');
    while (segments.next()) |part| if (!baseName(part)) return false;
    return true;
}

fn parseEntrypoints(raw: Value) ParseError!?[]const u8 {
    const entries = try object(raw);
    if (entries.count() == 0 or entries.count() > 8) return error.InvalidManifest;
    var chosen: ?[]const u8 = null;
    for (entries.keys(), entries.values()) |platform, path| {
        const dash = std.mem.indexOfScalar(u8, platform, '-') orelse return error.InvalidManifest;
        if (dash == 0 or dash > 16 or platform.len - dash - 1 == 0 or platform.len - dash - 1 > 12 or !lowerLetter(platform[0])) return error.InvalidManifest;
        for (platform[1..dash]) |byte| if (!lowerAlphanumeric(byte)) return error.InvalidManifest;
        for (platform[dash + 1 ..]) |byte| if (!lowerAlphanumeric(byte) and byte != '_') return error.InvalidManifest;
        if (path != .string or !validPath(path.string)) return error.InvalidPackagePath;
        if (std.mem.eql(u8, platform, "macos-arm64")) chosen = path.string;
    }
    return chosen;
}

fn parseActivation(a: std.mem.Allocator, optional: ?Value, owned: []const Contribution) ParseError![]const Activation {
    const actions = try parseStrings(a, optional, 32, 132);
    const out = try a.alloc(Activation, actions.len);
    for (actions, out) |action, *item| {
        if (std.mem.eql(u8, action, "onStartup")) {
            item.* = .startup;
        } else if (std.mem.startsWith(u8, action, "onCommand:")) {
            const target = action["onCommand:".len..];
            if (!hasContribution(owned, target)) return error.InvalidManifest;
            item.* = .{ .command = target };
        } else if (std.mem.startsWith(u8, action, "onLanguage:")) {
            const target = action["onLanguage:".len..];
            if (target.len > 32 or !lowerToken(target)) return error.InvalidManifest;
            item.* = .{ .language = target };
        } else return error.InvalidManifest;
    }
    return out;
}

fn parseLanguages(a: std.mem.Allocator, optional: ?Value) ParseError![]const Language {
    const values = try list(optional, 16);
    const out = try a.alloc(Language, values.len);
    for (values, 0..) |raw, i| {
        const item = try object(raw);
        try closed(item, &.{ "id", "name", "extensions", "filenames" });
        const id = try text(item.get("id"), 32);
        if (!lowerToken(id)) return error.InvalidManifest;
        for (out[0..i]) |previous| if (std.mem.eql(u8, previous.id, id)) return error.InvalidManifest;
        const extensions = try parseStrings(a, item.get("extensions"), 16, 24);
        const filenames = try parseStrings(a, item.get("filenames"), 16, 128);
        if (extensions.len == 0 and filenames.len == 0) return error.InvalidManifest;
        for (extensions) |extension| {
            if (extension.len < 2 or extension[0] != '.' or !std.ascii.isAlphanumeric(extension[1])) return error.InvalidManifest;
            for (extension[2..]) |byte| if (!std.ascii.isAlphanumeric(byte) and std.mem.indexOfScalar(u8, "._-", byte) == null) return error.InvalidManifest;
        }
        for (filenames) |name| if (!baseName(name)) return error.InvalidManifest;
        out[i] = .{ .id = id, .name = try text(item.get("name"), 160), .extensions = extensions, .filenames = filenames };
    }
    return out;
}
