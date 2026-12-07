//! Owns application registrations and scoped data for validated extensions.
const std = @import("std");
const foundation = @import("foundation");
const commands = @import("commands");
const workspace = @import("workspace");
const ports = @import("ports");
const discovery = @import("extension_discovery.zig");
const manifest = @import("extension_manifest.zig");
const sup = @import("extension_supervisor.zig");
const wire = @import("extension_wire.zig");
const work_loop = @import("work_loop.zig");
const diagnostics = @import("diagnostics.zig");
const output = @import("output.zig");
const keys = @import("config/keybindings.zig");

const operation_timeout = 5 * std.time.ns_per_s;
const root_id = "workspace";
const grants = [_][]const u8{ "commands:execute", "tasks:provide", "documents:read", "diagnostics:publish", "notifications:show", "output:write" };

pub fn permissionLabel(permission: []const u8) []const u8 {
    const labels = [_][]const u8{
        "Run this extension’s commands in Zigide",
        "Offer Zig build tasks for the workspace",
        "Read open documents in the selected workspace",
        "Publish diagnostics for open workspace documents",
        "Show notifications in Zigide",
        "Write to the extension’s Output channel",
    };
    for (grants, labels) |known, label| if (wire.eq(permission, known)) return label;
    return permission;
}

pub const Consent = struct {
    name: []const u8,
    id: []const u8,
    version: []const u8,
    executable: []const u8,
    workspace_name: []const u8,
    permissions: []const []const u8,
};
pub const Notice = struct { owner: []const u8, severity: sup.NoticeSeverity, text: []const u8 };
pub const TaskOffer = struct { label: []const u8 };
pub const TaskAuthorization = struct { owner: u64, epoch: u64, generation: u64 };
const DocumentRef = struct { id: workspace.DocumentId, revision: u64, version: u64 };
const Request = struct { route: *Route, deadline: i96, document: ?DocumentRef = null, sent: bool = false };
const RouteKind = enum { command, tasks, stop };
const Route = struct {
    owner: *Owner,
    id: []const u8,
    title: []const u8,
    kind: RouteKind,
    target: []const u8 = "",
    activates: bool = false,
    handle: ?commands.Registration = null,

    fn enabled(raw: *anyopaque) bool {
        const route: *Route = @ptrCast(@alignCast(raw));
        const owner = route.owner;
        const host = owner.host;
        if (host.closing or host.session.root == null or host.generation != host.session.generation) return false;
        if (route.kind == .stop) return owner.worker != null;
        if (owner.request != null or host.approval != null or owner.stopping) return false;
        if (owner.worker) |worker| return worker.granted(if (route.kind == .tasks) "tasks:provide" else "commands:execute");
        return route.kind == .command and route.activates;
    }

    fn call(raw: *anyopaque, _: commands.Arguments, token: foundation.cancellation.Token) !void {
        const route: *Route = @ptrCast(@alignCast(raw));
        try token.check();
        const owner = route.owner;
        const host = owner.host;
        switch (route.kind) {
            .stop => owner.stopping = true,
            .command => if (owner.worker == null) {
                host.approval = route;
            } else try owner.queue(route),
            .tasks => try owner.queue(route),
        }
    }
};

const Owner = struct {
    host: *Manager,
    serial: u64,
    entry: *const discovery.Entry,
    package_root: []const u8,
    executable: []const u8,
    permissions: []const []const u8,
    scope: [1]sup.Root = .{.{ .id = root_id, .name = "Workspace" }},
    routes: []Route = &.{},
    worker: ?*sup.Supervisor = null,
    request: ?Request = null,
    cancellation: foundation.cancellation.Source = .{},
    snapshot: ?workspace.Snapshot = null,
    visible: bool = true,
    stopping: bool = false,
    renew: bool = false,
    epoch: u64 = 1,
    ready_registered: bool = false,

    fn queue(self: *Owner, route: *Route) !void {
        const host = self.host;
        const doc = if (route.kind == .command and wire.includes(self.permissions, "documents:read"))
            try host.currentDocument()
        else
            null;
        self.cancellation = .{};
        self.request = .{ .route = route, .deadline = host.now() + operation_timeout, .document = doc };
    }

    fn launch(self: *Owner, route: *Route) !void {
        const host = self.host;
        try self.queue(route);
        errdefer self.request = null;
        const worker = try host.a.create(sup.Supervisor);
        errdefer host.a.destroy(worker);
        worker.* = .{
            .a = host.a,
            .clock = host.clock,
            .factory = host.factory,
            .ide_version = host.ide_version,
            .host = .{ .context = self, .document = read, .publish = publish, .notify = notify, .clear = clear },
        };
        errdefer worker.deinit();
        try worker.prepare(self.entry, self.package_root, .{ .trusted = true, .permissions = self.permissions, .roots = &self.scope });
        try worker.start();
        self.worker = worker;
    }

    fn read(raw: *anyopaque, reference: sup.Document) error{ Unavailable, StaleDocument }![]const u8 {
        const self: *Owner = @ptrCast(@alignCast(raw));
        const view = try self.host.resolve(reference);
        if (view.model.len() > wire.limits.documentBytes) return error.Unavailable;
        if (self.snapshot) |*previous| previous.deinit();
        self.snapshot = null;
        self.snapshot = view.model.snapshot(self.host.a) catch return error.Unavailable;
        return self.snapshot.?.bytes;
    }

    fn publish(raw: *anyopaque, reference: sup.Document, entries: []const sup.Diagnostic) error{ Unavailable, StaleDocument }!void {
        const self: *Owner = @ptrCast(@alignCast(raw));
        const host = self.host;
        const view = try host.resolve(reference);
        var rows: [wire.limits.diagnosticsPerSet]diagnostics.Diagnostic = undefined;
        if (entries.len > rows.len) return error.Unavailable;
        for (entries, rows[0..entries.len]) |entry, *row| {
            const span: diagnostics.Span = .{ .start = entry.range.startByte, .end = entry.range.endByte };
            const position = view.model.position(span.start) catch return error.Unavailable;
            _ = view.model.position(span.end) catch return error.Unavailable;
            row.* = .{
                .path = reference.path,
                .entry = .{
                    .severity = switch (entry.severity) {
                        .@"error" => .err,
                        .warning => .warning,
                        .information => .information,
                        .hint => .hint,
                    },
                    .message = entry.message,
                    .code = entry.code orelse "",
                    .source = self.entry.identity.?.id,
                    .span = span,
                    .line = position.line + 1,
                    .column = position.column + 1,
                },
                .target = .{ .buffer = .{ .id = view.id, .version = view.model.version, .revision = view.revision, .span = span } },
            };
        }
        const key: diagnostics.Key = .{ .owner = .extension, .extension = self.serial, .resource = @intFromEnum(view.id) };
        _ = host.problems.replace(key, view.revision, rows[0..entries.len], false) catch return error.Unavailable;
    }

    fn notify(raw: *anyopaque, severity: sup.NoticeSeverity, message: []const u8) void {
        const self: *Owner = @ptrCast(@alignCast(raw));
        self.host.setNotice(self, severity, message);
    }

    fn clear(raw: *anyopaque) void {
        const self: *Owner = @ptrCast(@alignCast(raw));
        self.unregister();
        self.epoch +|= 1;
        if (self.snapshot) |*snapshot| snapshot.deinit();
        self.snapshot = null;
        const host = self.host;
        host.problems.clearExtension(self.serial);
        if (host.task_owner == self.serial) host.dismissTasks();
        if (host.notice_owner == self.serial) host.clearNotice();
    }

    fn unregister(self: *Owner) void {
        self.visible = false;
        self.ready_registered = false;
        for (self.routes) |*route| {
            if (route.handle) |handle| handle.dispose() catch unreachable;
            route.handle = null;
        }
    }

    fn register(self: *Owner, ready: bool) !void {
        for (self.routes) |*route| {
            if (route.handle != null or (route.kind != .command and !ready)) continue;
            route.handle = self.host.registry.register(route.id, .{
                .context = route,
                .title = route.title,
                .enabled = Route.enabled,
                .call = Route.call,
            }) catch |err| switch (err) {
                error.DuplicateCommand => continue,
                else => return err,
            };
        }
        self.visible = true;
        self.ready_registered = ready;
    }

    fn deliver(self: *Owner, worker: *sup.Supervisor) !void {
        const pending = self.request orelse return;
        if (pending.sent) return;
        const input: ports.Request = .{ .cancellation = self.cancellation.token(), .deadline = .{ .ns = pending.deadline } };
        try input.check(self.host.clock);
        if (worker.state != .active) return;
        const completion: sup.Completion = .{ .context = self, .done = done };
        switch (pending.route.kind) {
            .command => {
                const document = if (worker.granted("documents:read")) if (pending.document) |ref| try self.host.toWire(ref) else null else null;
                _ = try worker.execute(pending.route.target, document, input, completion);
            },
            .tasks => _ = try worker.provide(pending.route.target, root_id, input, completion),
            .stop => unreachable,
        }
        self.request.?.sent = true;
    }

    fn done(raw: *anyopaque, _: u64, result: sup.Outcome) void {
        const self: *Owner = @ptrCast(@alignCast(raw));
        self.request = null;
        switch (result) {
            .command => {},
            .tasks => |tasks| self.host.offerTasks(self, tasks) catch self.host.setNotice(self, .@"error", "Extension tasks could not be displayed."),
            .cancelled => self.host.setNotice(self, .information, "Extension request cancelled."),
            .timed_out => self.host.setNotice(self, .warning, "Extension request timed out."),
            .disconnected => self.host.setNotice(self, .warning, "Extension disconnected."),
            .remote_error, .invalid_response => self.host.setNotice(self, .@"error", "Extension request failed."),
        }
    }
};

/// Single-threaded. The registry, workspace, diagnostics, and discovery
/// snapshot outlive this manager. Keep its address stable after install.
pub const Manager = struct {
    a: std.mem.Allocator,
    registry: *commands.Registry,
    session: *workspace.Session,
    problems: *diagnostics.Store,
    clock: foundation.clock.Clock,
    factory: ports.extension_process.Factory,
    ide_version: []const u8,
    storage: ?std.heap.ArenaAllocator = null,
    owners: []Owner = &.{},
    generation: u64 = 0,
    closing: bool = false,
    approval: ?*Route = null,
    references: [32]?DocumentRef = @splat(null),
    next_version: u64 = 1,
    notice_owner: ?u64 = null,
    notice_name: []const u8 = "",
    notice_text: [240]u8 = undefined,
    notice_len: usize = 0,
    notice_severity: sup.NoticeSeverity = .information,
    task_storage: ?std.heap.ArenaAllocator = null,
    task_owner: ?u64 = null,
    tasks: []const TaskOffer = &.{},

    pub fn packageState(self: *const Manager, entry: *const discovery.Entry) ?sup.State {
        for (self.owners) |owner| {
            if (owner.entry == entry) return if (owner.worker) |worker| worker.state else null;
        }
        return null;
    }

    pub fn install(self: *Manager, catalog: *const discovery.Catalog, roots: discovery.Roots) !void {
        if (self.storage != null) return error.ExtensionsAlreadyInstalled;
        self.generation = self.session.generation;
        self.storage = .init(self.a);
        errdefer self.deinit();
        const a = self.storage.?.allocator();
        const owners = try a.alloc(Owner, catalog.entries.len);
        for (catalog.entries) |*entry| {
            if (entry.status != .inactive) continue;
            const root = switch (entry.origin) {
                .development => roots.development,
                .user => roots.user,
            } orelse continue;
            const info = entry.manifest.?;
            const owner = &owners[self.owners.len];
            var approved: std.ArrayList([]const u8) = .empty;
            for (info.permissions) |permission| if (manifest.supports(permission)) try approved.append(a, permission);
            owner.* = .{
                .host = self,
                .serial = self.owners.len + 1,
                .entry = entry,
                .package_root = root,
                .executable = if (entry.entrypoint) |executable| try std.fs.path.join(a, &.{ root, entry.name, executable.path }) else "",
                .permissions = approved.items,
            };
            self.owners = owners[0 .. self.owners.len + 1];
            if (entry.entrypoint != null) try buildRoutes(a, owner, catalog, info);
            try owner.register(false);
        }
    }

    pub fn deinit(self: *Manager) void {
        for (self.owners) |*owner| {
            if (owner.worker) |worker| {
                worker.deinit();
                self.a.destroy(worker);
            }
            owner.unregister();
        }
        self.owners = &.{};
        self.approval = null;
        self.dismissTasks();
        self.clearNotice();
        if (self.storage) |*a| a.deinit();
        self.storage = null;
    }

    pub fn consent(self: *const Manager) ?Consent {
        const route = self.approval orelse return null;
        const identity = route.owner.entry.identity.?;
        return .{ .name = identity.name, .id = identity.id, .version = identity.version, .executable = route.owner.executable, .permissions = route.owner.permissions, .workspace_name = std.fs.path.basename((self.session.root orelse return null).path) };
    }

    pub fn confirm(self: *Manager, approved: bool) void {
        const route = self.approval orelse return;
        self.approval = null;
        if (!approved or self.closing or self.generation != self.session.generation or self.session.root == null) return;
        route.owner.launch(route) catch self.setNotice(route.owner, .@"error", "Extension could not start. Check the package and its required permissions.");
    }

    pub fn stopAll(self: *Manager) void {
        self.closing = true;
        self.approval = null;
        self.dismissTasks();
        for (self.owners) |*owner| {
            owner.renew = false;
            owner.stopping = true;
        }
    }

    pub fn busy(self: *const Manager) bool {
        for (self.owners) |owner| if (owner.worker != null) return true;
        return false;
    }

    pub fn actionPending(self: *const Manager) bool {
        if (self.approval != null) return true;
        for (self.owners) |owner| if (owner.request != null or owner.stopping) return true;
        return false;
    }

    pub fn transportPending(self: *const Manager) bool {
        for (self.owners) |owner| {
            const worker = owner.worker orelse continue;
            if (owner.request != null or owner.stopping or worker.state == .starting or worker.state == .stopping) return true;
        }
        return false;
    }

    pub fn tick(self: *Manager) void {
        if (self.generation != self.session.generation) {
            self.generation = self.session.generation;
            self.approval = null;
            self.dismissTasks();
            self.references = @splat(null);
            for (self.owners) |*owner| {
                owner.unregister();
                owner.renew = !self.closing;
                owner.stopping = true;
            }
        }
        self.problems.pruneExtensions(self.session);
        for (self.owners) |*owner| {
            if (owner.worker) |worker| {
                if (owner.stopping) {
                    _ = owner.cancellation.cancel();
                    worker.stop() catch {};
                }
                worker.tick();
                switch (worker.state) {
                    .active => if (!owner.stopping) {
                        if (!owner.ready_registered) owner.register(true) catch self.setNotice(owner, .@"error", "Extension commands could not be registered.");
                        owner.deliver(worker) catch {
                            owner.request = null;
                            self.setNotice(owner, .@"error", "Extension request expired or its document changed.");
                        };
                    },
                    .starting => owner.deliver(worker) catch {
                        owner.request = null;
                        self.setNotice(owner, .warning, "Extension startup exceeded the command deadline.");
                    },
                    .stopped, .failed => {
                        const failed = worker.state == .failed;
                        worker.deinit();
                        self.a.destroy(worker);
                        owner.worker = null;
                        owner.request = null;
                        Owner.clear(owner);
                        if (failed and !self.closing) self.setNotice(owner, .@"error", "Extension stopped after a process or protocol failure.");
                    },
                    else => {},
                }
            }
            if (owner.worker == null and owner.stopping) {
                owner.unregister();
                owner.stopping = false;
                if (owner.renew) owner.register(false) catch self.setNotice(owner, .@"error", "Extension commands could not be restored.");
                owner.renew = false;
            }
        }
    }

    pub fn keybindings(self: *const Manager, a: std.mem.Allocator) []const keys.Binding {
        var found: std.ArrayList(keys.Binding) = .empty;
        for (self.owners) |owner| {
            if (!owner.visible) continue;
            for (owner.entry.manifest.?.keybindings) |binding| {
                const modifiers = binding.key.first.modifiers;
                if (!modifiers.contains(.cmd) and !modifiers.contains(.ctrl) and !modifiers.contains(.alt)) continue;
                for (owner.routes) |route| {
                    if (route.kind != .command or route.handle == null or !wire.eq(route.id, binding.command)) continue;
                    found.append(a, .{ .chord = binding.key, .command = binding.command, .entry = 0 }) catch return found.items;
                    break;
                }
            }
        }
        return found.items;
    }

    pub fn language(self: *const Manager, path: []const u8) ?[]const u8 {
        const name = std.fs.path.basename(path);
        if (std.mem.endsWith(u8, name, ".zig") or std.mem.endsWith(u8, name, ".zon")) return "Zig";
        return self.matchLanguage(name, true) orelse self.matchLanguage(name, false);
    }

    fn matchLanguage(self: *const Manager, name: []const u8, exact: bool) ?[]const u8 {
        for (self.owners, 0..) |owner, i| {
            if (!owner.visible) continue;
            for (owner.entry.manifest.?.languages) |language_entry| {
                if (wire.eq(language_entry.id, "zig") or wire.eq(language_entry.id, "zon") or self.languageClaimed(i, language_entry.id)) continue;
                if (exact) {
                    if (wire.includes(language_entry.filenames, name)) return language_entry.name;
                } else {
                    for (language_entry.extensions) |suffix| {
                        if (std.mem.endsWith(u8, name, suffix)) return language_entry.name;
                    }
                }
            }
        }
        return null;
    }

    fn languageClaimed(self: *const Manager, index: usize, id: []const u8) bool {
        for (self.owners[0..index]) |owner| {
            if (!owner.visible) continue;
            for (owner.entry.manifest.?.languages) |entry| if (wire.eq(entry.id, id)) return true;
        }
        return false;
    }

    pub fn notice(self: *const Manager) ?Notice {
        if (self.notice_owner == null) return null;
        return .{ .owner = self.notice_name, .severity = self.notice_severity, .text = self.notice_text[0..self.notice_len] };
    }

    pub fn clearNotice(self: *Manager) void {
        self.notice_owner = null;
        self.notice_name = "";
        self.notice_len = 0;
    }

    fn setNotice(self: *Manager, owner: *const Owner, severity: sup.NoticeSeverity, text: []const u8) void {
        const length = @min(text.len, self.notice_text.len);
        @memcpy(self.notice_text[0..length], text[0..length]);
        self.notice_len = length;
        self.notice_owner = owner.serial;
        self.notice_name = owner.entry.identity.?.id;
        self.notice_severity = severity;
    }

    pub fn outputView(self: *const Manager, a: std.mem.Allocator) output.View {
        var rows: std.ArrayList([]const u8) = .empty;
        var dropped: usize = 0;
        var clipped = false;
        for (self.owners) |owner| {
            const worker = owner.worker orelse continue;
            const view = worker.logs.view(a, .extension);
            dropped +|= view.dropped;
            clipped = clipped or view.clipped;
            for (view.lines) |line| {
                if (rows.items.len == output.max_lines) {
                    dropped +|= 1;
                    continue;
                }
                const label = std.fmt.allocPrint(a, "{s} · {s}", .{ owner.entry.identity.?.id, line }) catch return .{ .lines = rows.items, .clipped = true };
                rows.append(a, label) catch return .{ .lines = rows.items, .clipped = true };
            }
        }
        return .{ .lines = rows.items, .dropped = dropped, .clipped = clipped };
    }

    fn offerTasks(self: *Manager, owner: *Owner, tasks: []const sup.Task) !void {
        self.dismissTasks();
        if (tasks.len == 0) {
            self.setNotice(owner, .information, "This extension offered no tasks.");
            return;
        }
        var arena: std.heap.ArenaAllocator = .init(self.a);
        errdefer arena.deinit();
        const a = arena.allocator();
        const rows = try a.alloc(TaskOffer, tasks.len);
        for (tasks, rows) |task, *row| row.* = .{ .label = try a.dupe(u8, task.label) };
        self.task_storage = arena;
        self.task_owner = owner.serial;
        self.tasks = rows;
    }

    pub fn dismissTasks(self: *Manager) void {
        if (self.task_storage) |*arena| arena.deinit();
        self.task_storage = null;
        self.task_owner = null;
        self.tasks = &.{};
    }

    pub fn chooseTask(self: *Manager, index: usize) ?TaskAuthorization {
        const owner = self.task_owner orelse return null;
        if (index >= self.tasks.len) return null;
        const authorization: TaskAuthorization = .{ .owner = owner, .epoch = self.owners[owner - 1].epoch, .generation = self.generation };
        if (!self.taskAllowed(authorization)) return null;
        self.dismissTasks();
        return authorization;
    }

    pub fn taskSource(self: *const Manager, serial: u64) ?[]const u8 {
        if (serial == 0 or serial > self.owners.len) return null;
        return self.owners[serial - 1].entry.identity.?.id;
    }

    pub fn taskAllowed(self: *const Manager, authorization: TaskAuthorization) bool {
        if (self.closing or self.generation != self.session.generation or authorization.generation != self.generation or
            authorization.owner == 0 or authorization.owner > self.owners.len) return false;
        const owner = self.owners[authorization.owner - 1];
        const worker = owner.worker orelse return false;
        return owner.epoch == authorization.epoch and !owner.stopping and worker.granted("tasks:provide");
    }

    fn currentDocument(self: *Manager) !?DocumentRef {
        const id = self.session.active orelse return null;
        const view = try self.session.view(id);
        const root = self.session.root orelse return null;
        const relative = work_loop.relativePath(root.path, view.resource) orelse return null;
        if (!manifest.validPath(relative) or view.external_changed or view.model.len() > wire.limits.documentBytes) return null;
        var found: ?*?DocumentRef = null;
        for (&self.references) |*slot| {
            if (slot.*) |old| {
                if (old.id == id) {
                    if (old.revision == view.revision) return old;
                    found = slot;
                    break;
                }
                _ = self.session.view(old.id) catch {
                    slot.* = null;
                };
            }
            if (slot.* == null and found == null) found = slot;
        }
        const slot = found orelse return error.ExtensionDocumentLimit;
        if (self.next_version > wire.max_id) return error.ExtensionDocumentLimit;
        const item: DocumentRef = .{ .id = id, .revision = view.revision, .version = self.next_version };
        self.next_version += 1;
        slot.* = item;
        return item;
    }

    fn toWire(self: *const Manager, reference: DocumentRef) !sup.Document {
        const root = self.session.root orelse return error.Unavailable;
        const view = self.session.view(reference.id) catch return error.Unavailable;
        if (view.revision != reference.revision or view.external_changed) return error.StaleDocument;
        return .{ .root = root_id, .path = work_loop.relativePath(root.path, view.resource) orelse return error.Unavailable, .version = reference.version };
    }

    fn resolve(self: *const Manager, reference: sup.Document) error{ Unavailable, StaleDocument }!workspace.lifecycle.View {
        if (self.closing or self.session.generation != self.generation or !wire.eq(reference.root, root_id)) return error.Unavailable;
        for (self.references) |slot| {
            const item = slot orelse continue;
            if (reference.version != item.version) continue;
            const document = try self.toWire(item);
            if (!wire.eq(document.path, reference.path)) return error.Unavailable;
            return self.session.view(item.id) catch error.Unavailable;
        }
        return error.StaleDocument;
    }

    fn now(self: *const Manager) i96 {
        return self.clock.monotonic().ns;
    }
};

fn buildRoutes(a: std.mem.Allocator, owner: *Owner, catalog: *const discovery.Catalog, info: manifest.Manifest) !void {
    const routes = try a.alloc(Route, info.commands.len + info.task_providers.len + 1);
    var count: usize = 0;
    for (info.commands) |command| {
        if (std.mem.startsWith(u8, command.id, "zigide.")) continue;
        _ = (catalog.command(command.id) catch continue) orelse continue;
        var activates = false;
        for (info.activation) |event| if (event == .command and wire.eq(event.command, command.id)) {
            activates = true;
            break;
        };
        routes[count] = .{ .owner = owner, .kind = .command, .id = command.id, .title = command.title, .target = command.id, .activates = activates };
        count += 1;
    }
    for (info.task_providers) |provider| {
        routes[count] = .{
            .owner = owner,
            .kind = .tasks,
            .id = try std.fmt.allocPrint(a, "zigide.extensions.tasks.{s}", .{provider.id}),
            .title = try std.fmt.allocPrint(a, "Show Tasks · {s}", .{provider.title}),
            .target = provider.id,
        };
        count += 1;
    }
    routes[count] = .{
        .owner = owner,
        .kind = .stop,
        .id = try std.fmt.allocPrint(a, "zigide.extensions.stop.{s}", .{info.identity.id}),
        .title = try std.fmt.allocPrint(a, "Stop Extension · {s}", .{info.identity.name}),
    };
    owner.routes = routes[0 .. count + 1];
}
