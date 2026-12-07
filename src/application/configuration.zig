const std = @import("std");
const foundation = @import("foundation");
const ports = @import("ports");
const commands = @import("commands");
pub const json = @import("config/json.zig");
pub const settings = @import("config/settings.zig");
pub const keybindings = @import("config/keybindings.zig");

pub const Resource = enum {
    user_settings,
    workspace_settings,
    user_keybindings,

    fn layer(self: Resource) ?settings.Layer {
        return switch (self) {
            .user_settings => .user,
            .workspace_settings => .workspace,
            .user_keybindings => null,
        };
    }
};

pub const Paths = std.EnumArray(Resource, ?[]const u8);
pub const FileView = struct {
    path: ?[]const u8,
    stamp: ?ports.FileStamp,
    diagnostics: []const json.Diagnostic,
    read_error: ?anyerror,
};

const Observation = union(enum) {
    unchanged,
    missing,
    failed: anyerror,
    settings: settings.Parsed,
    bindings: keybindings.Parsed,

    fn usable(self: Observation) bool {
        return switch (self) {
            .settings => |parsed| parsed.usable,
            .bindings => |parsed| parsed.usable,
            .missing => true,
            .unchanged, .failed => false,
        };
    }

    fn diagnostics(self: Observation) []const json.Diagnostic {
        return switch (self) {
            .settings => |parsed| parsed.diagnostics.items.items,
            .bindings => |parsed| parsed.diagnostics.items.items,
            else => &.{},
        };
    }

    fn deinit(self: *Observation) void {
        switch (self.*) {
            .settings => |*parsed| parsed.deinit(),
            .bindings => |*parsed| parsed.deinit(),
            else => {},
        }
        self.* = .missing;
    }
};

fn parse(allocator: std.mem.Allocator, resource: Resource, bytes: []const u8) !Observation {
    if (resource.layer()) |layer| return .{ .settings = try settings.parse(allocator, layer, bytes) };
    return .{ .bindings = try keybindings.parse(allocator, bytes) };
}

const Slot = struct {
    generation: u64 = 0,
    pending: bool = false,
    stamp: ?ports.FileStamp = null,
    active: Observation = .missing,
    rejected: ?Observation = null,

    fn releaseRejected(self: *Slot) void {
        if (self.rejected) |*rejected| rejected.deinit();
        self.rejected = null;
    }

    fn invalidate(self: *Slot) error{GenerationExhausted}!void {
        self.generation = std.math.add(u64, self.generation, 1) catch return error.GenerationExhausted;
        self.pending = false;
    }
};

/// A reload request owns its path independently of the service and workspace.
pub const Reload = struct {
    allocator: std.mem.Allocator,
    path: []const u8,
    resource: Resource,
    generation: u64,
    previous: ?ports.FileStamp,

    pub fn deinit(self: *Reload) void {
        self.allocator.free(self.path);
        self.* = undefined;
    }

    /// May run off the application thread with a dedicated file port and
    /// allocator valid through result disposal. The application owns apply.
    pub fn read(self: Reload, allocator: std.mem.Allocator, files: ports.SafeFiles) error{OutOfMemory}!ReloadResult {
        var result: ReloadResult = .{ .resource = self.resource, .generation = self.generation };
        var data = files.read(files.context, allocator, self.path) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            result.observation = switch (err) {
                error.FileNotFound => .missing,
                else => .{ .failed = err },
            };
            return result;
        };
        defer data.deinit();
        result.stamp = data.stamp;
        result.observation = if (self.previous) |previous| blk: {
            if (previous.eql(data.stamp)) break :blk .unchanged;
            break :blk try parse(allocator, self.resource, data.bytes);
        } else try parse(allocator, self.resource, data.bytes);
        return result;
    }
};

pub const ReloadResult = struct {
    resource: Resource,
    generation: u64,
    stamp: ?ports.FileStamp = null,
    observation: Observation = .missing,

    pub fn deinit(self: *ReloadResult) void {
        self.observation.deinit();
        self.* = undefined;
    }
};

const appearance_prefix: keybindings.Stroke = .{ .key = .k, .modifiers = .initOne(.cmd) };

pub const defaults: []const keybindings.Binding = &.{
    .{ .chord = keybindings.Chord.parse("cmd+comma") catch unreachable, .command = "zigide.configuration.editUser", .entry = 1 },
    .{
        .chord = .{ .first = appearance_prefix, .second = .{ .key = .t, .modifiers = .init(.{ .cmd = true, .shift = true }) } },
        .command = "zigide.theme.select",
        .entry = 2,
    },
    .{
        .chord = .{ .first = appearance_prefix, .second = .{ .key = .t, .modifiers = .initOne(.cmd) } },
        .command = "zigide.theme.toggle",
        .entry = 3,
    },
};

/// Single application-thread owner. Paths are absolute, explicitly provided by
/// composition, and borrowed for this lifetime except a replaced workspace path.
pub const Configuration = struct {
    allocator: std.mem.Allocator,
    paths: Paths,
    files: ports.SafeFiles,
    settings: settings.Settings,
    slots: std.EnumArray(Resource, Slot) = .initFill(.{}),
    input: keybindings.Input = .{},
    last_poll: ?foundation.clock.MonotonicTime = null,
    busy: bool = false,

    pub fn init(allocator: std.mem.Allocator, paths: Paths, files: ports.SafeFiles) Configuration {
        return .{ .allocator = allocator, .paths = paths, .files = files, .settings = .init(allocator) };
    }

    pub fn deinit(self: *Configuration) void {
        std.debug.assert(!self.busy);
        for (&self.slots.values) |*slot| {
            slot.active.deinit();
            slot.releaseRejected();
        }
        self.settings.deinit();
        self.* = undefined;
    }

    /// Invalidates in-flight results before changing which workspace is active.
    pub fn setWorkspacePath(self: *Configuration, path: ?[]const u8) !void {
        if (self.busy) return error.Busy;
        self.busy = true;
        defer self.busy = false;
        const slot = self.slots.getPtr(.workspace_settings);
        try slot.invalidate();
        self.paths.set(.workspace_settings, path);
        self.last_poll = null;
        self.input.pending = null;
        self.install(.workspace_settings, slot, .missing, null);
    }

    pub fn file(self: *const Configuration, resource: Resource) FileView {
        const slot = self.slots.get(resource);
        const observed = slot.rejected orelse slot.active;
        return .{
            .path = self.paths.get(resource),
            .stamp = slot.stamp,
            .diagnostics = observed.diagnostics(),
            .read_error = if (observed == .failed) observed.failed else null,
        };
    }

    pub fn candidates(self: *const Configuration) keybindings.Candidates {
        const active = self.slots.get(.user_keybindings).active;
        return .{ .user = if (active == .bindings) active.bindings.bindings.items else &.{}, .defaults = defaults };
    }

    pub fn press(self: *Configuration, registry: *commands.Registry, stroke: keybindings.Stroke, now: foundation.clock.MonotonicTime, token: foundation.cancellation.Token) (commands.DispatchError || error{Busy})!keybindings.Input.Result {
        return self.pressWithExtensions(registry, stroke, now, token, &.{});
    }

    pub fn pressWithExtensions(self: *Configuration, registry: *commands.Registry, stroke: keybindings.Stroke, now: foundation.clock.MonotonicTime, token: foundation.cancellation.Token, extensions: []const keybindings.Binding) (commands.DispatchError || error{Busy})!keybindings.Input.Result {
        if (self.busy) return error.Busy;
        self.busy = true;
        defer self.busy = false;
        var bindings = self.candidates();
        bindings.extensions = extensions;
        return self.input.press(bindings, registry, stroke, now, token);
    }

    pub fn beginReload(self: *Configuration, resource: Resource) !?Reload {
        if (self.busy) return error.Busy;
        const path = self.paths.get(resource) orelse return null;
        const owned = try self.allocator.dupe(u8, path);
        errdefer self.allocator.free(owned);
        const slot = self.slots.getPtr(resource);
        try slot.invalidate();
        slot.pending = true;
        return .{ .allocator = self.allocator, .path = owned, .resource = resource, .generation = slot.generation, .previous = slot.stamp };
    }

    /// Returns false for stale or already consumed results. Caller always
    /// disposes the result, including on Busy and stale completion.
    pub fn apply(self: *Configuration, result: *ReloadResult) error{Busy}!bool {
        if (self.busy) return error.Busy;
        const slot = self.slots.getPtr(result.resource);
        if (!slot.pending or slot.generation != result.generation) return false;
        slot.pending = false;
        if (result.observation == .unchanged) return true;
        if (result.observation == .missing and slot.active == .missing and slot.rejected == null) return true;
        self.busy = true;
        defer self.busy = false;
        self.install(result.resource, slot, result.observation, result.stamp);
        result.observation = .missing;
        return true;
    }

    /// The headless watch path polls bounded files. GUI hosts may instead
    /// arrange reads on a worker using beginReload/read/apply.
    pub fn poll(self: *Configuration, now: foundation.clock.MonotonicTime) !void {
        if (self.busy) return error.Busy;
        if (self.last_poll) |previous| {
            if (now.ns >= previous.ns and now.ns -| previous.ns < 250 * std.time.ns_per_ms) return;
        }
        for (std.enums.values(Resource)) |resource| {
            var request = (try self.beginReload(resource)) orelse continue;
            defer request.deinit();
            var result = try request.read(self.allocator, self.files);
            defer result.deinit();
            _ = try self.apply(&result);
        }
        self.last_poll = now;
    }

    /// Saves a complete validated file. Expected is the editor's base stamp,
    /// null for create-only. Existing invalid content is left for explicit
    /// repair in the normal document editor.
    pub fn save(self: *Configuration, resource: Resource, bytes: []const u8, expected: ?ports.FileStamp) !ports.FileStamp {
        if (self.busy) return error.Busy;
        const path = self.paths.get(resource) orelse return error.NoConfigurationResource;
        self.busy = true;
        defer self.busy = false;
        var proposed = try parse(self.allocator, resource, bytes);
        defer proposed.deinit();
        if (!proposed.usable() or proposed.diagnostics().len != 0) return error.InvalidConfiguration;

        if (expected) |stamp| {
            var existing = self.files.read(self.files.context, self.allocator, path) catch |err| switch (err) {
                error.FileNotFound => return error.ExternalChange,
                else => return err,
            };
            defer existing.deinit();
            if (!stamp.eql(existing.stamp)) return error.ExternalChange;
            var previous = try parse(self.allocator, resource, existing.bytes);
            defer previous.deinit();
            if (!previous.usable() or previous.diagnostics().len != 0) return error.InvalidExistingConfiguration;
        }

        const slot = self.slots.getPtr(resource);
        try slot.invalidate();
        const stamp = try self.files.save(self.files.context, path, bytes, expected);
        self.install(resource, slot, proposed, stamp);
        proposed = .missing;
        return stamp;
    }

    /// Change one value using the validated layer and its last observed stamp.
    pub fn saveSetting(self: *Configuration, layer: settings.Layer, key: settings.Key, value: ?settings.Value) !void {
        const resource: Resource = switch (layer) {
            .user => .user_settings,
            .workspace => .workspace_settings,
        };
        const file_view = self.file(resource);
        if (file_view.path == null) return error.NoConfigurationResource;
        if (file_view.read_error != null or file_view.diagnostics.len != 0) return error.InvalidExistingConfiguration;
        var values = switch (layer) {
            .user => self.settings.user,
            .workspace => self.settings.workspace,
        };
        if (std.meta.eql(values.get(key), value)) return;
        values.set(key, value);

        var buffer: std.Io.Writer.Allocating = .init(self.allocator);
        defer buffer.deinit();
        var document: std.json.Stringify = .{ .writer = &buffer.writer, .options = .{ .whitespace = .indent_2 } };
        try document.beginObject();
        for (std.enums.values(settings.Key)) |setting| {
            const present = values.get(setting) orelse continue;
            try document.objectField(settings.descriptors.get(setting).name);
            switch (present) {
                .integer => |number| try document.write(number),
                .boolean => |flag| try document.write(flag),
                .file_icon_theme => |choice| try document.write(@tagName(choice)),
            }
        }
        try document.endObject();
        try buffer.writer.writeByte('\n');
        _ = try self.save(resource, buffer.written(), file_view.stamp);
    }

    fn install(self: *Configuration, resource: Resource, slot: *Slot, observation: Observation, stamp: ?ports.FileStamp) void {
        slot.stamp = stamp;
        slot.releaseRejected();
        if (!observation.usable()) {
            slot.rejected = observation;
            return;
        }
        slot.active.deinit();
        slot.active = observation;
        if (resource.layer()) |layer| {
            const values = if (observation == .settings) observation.settings.values else settings.empty_values;
            self.settings.replace(layer, values) catch unreachable;
        } else self.input.pending = null;
    }
};

test {
    _ = settings;
    _ = keybindings;
}
