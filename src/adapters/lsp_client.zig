//! Application-thread owner of one local language-server connection.
const std = @import("std");
const foundation = @import("foundation");
const ports = @import("ports");
const wire = @import("lsp_wire.zig");
const results = @import("lsp_results.zig");
const diagnostic_wire = @import("lsp_diagnostics.zig");
const semantic_wire = @import("lsp_semantic.zig");
const inlay_wire = @import("lsp_inlay.zig");
const rpc = @import("protocol/rpc.zig");
const Pipe = @import("protocol/live_pipe.zig").Pipe;
const Build = @import("local_build.zig").Build;
const Executable = @import("zls_executable.zig");
const SystemClock = @import("clock.zig").SystemClock;

pub const Client = struct {
    a: std.mem.Allocator,
    io: std.Io,
    clock_adapter: SystemClock,
    server: Server = .zls,
    phase: Phase = .stopped,
    failure: ?anyerror = null,
    version: ?[]const u8 = null,
    executable: ?[:0]u8 = null,
    root_uri: ?[]u8 = null,
    root_path: ?[]u8 = null,
    zig: ?[]u8 = null,
    home: ?[]u8 = null,
    temporary: ?[]u8 = null,
    tool_environment: ?std.process.Environ.Map = null,
    probe_build: Build,
    pipe: ?Pipe = null,
    capability: wire.Capabilities = .{},
    documents: [max_documents]?Tracked = @splat(null),
    wire_revision: u31 = 0,
    diagnostic_sink: ?ports.diagnostics.Sink = null,
    requests: rpc.Correlator = .{},
    control: ?rpc.Id = null,
    control_source: foundation.cancellation.Source = .{},
    pending_probe: ?Probe = null,
    probe_source: foundation.cancellation.Source = .{},
    pointer_hover: ?HoverTarget = null,
    pending_hover: ?rpc.Id = null,
    hover_source: foundation.cancellation.Source = .{},
    hover_text: ?[]const u8 = null,
    decoration_target: ?DecorationTarget = null,
    decoration_requests: std.EnumArray(Decoration, DecorationRequest) = .initFill(.{}),
    decoration_due: i96 = 0,
    semantic_spans: ?[]ports.SourceHighlight = null,
    hints_enabled: bool = false,
    hint_result: ?inlay_wire.Result = null,
    outcome: ProbeOutcome = .idle,
    request_info: ?RequestInfo = null,
    result_arena: ?std.heap.ArenaAllocator = null,
    restart_allowed: bool = false,
    stop_wanted: bool = false,
    shutdown_acknowledged: bool = false,
    wake_at: i96 = 0,
    counters: Counters = .{},

    pub const Phase = enum { stopped, starting, initializing, ready, stopping, failed, restart_wait };
    pub const max_documents = 32;
    pub const max_document_bytes = 128 * 1024;
    /// References and workspace symbols can wait on a cold project index.
    pub const workspace_query_seconds = 20;
    pub const Counters = struct { opened: usize = 0, changed: usize = 0, saved: usize = 0, closed: usize = 0, cancelled: usize = 0, ignored: usize = 0 };
    pub const Feature = wire.Feature;
    pub const DiagnosticEvent = ports.diagnostics.Event;
    pub const Edit = results.Edit;
    pub const Location = results.Location;
    pub const Span = results.Span;
    pub const Server = enum {
        zls,
        clangd,
        rust_analyzer,
        gopls,
        sqllens,

        pub fn name(server: Server) []const u8 {
            return switch (server) {
                .zls => "ZLS",
                .clangd => "clangd",
                .rust_analyzer => "rust-analyzer",
                .gopls => "gopls",
                .sqllens => "SQLLens",
            };
        }

        pub fn languageId(path: []const u8) ?[]const u8 {
            const extension = std.fs.path.extension(path);
            if (std.ascii.eqlIgnoreCase(extension, ".zig")) return "zig";
            if (std.ascii.eqlIgnoreCase(extension, ".zon")) return "zon";
            if (ports.isRustSource(path)) return "rust";
            if (ports.isGoSource(path)) return "go";
            if (ports.isSqlSource(path)) return "sql";
            return if (ports.CFamily.fromPath(path)) |dialect| @tagName(dialect) else null;
        }

        pub fn forPath(path: []const u8) ?Server {
            const language = languageId(path) orelse return null;
            if (std.mem.eql(u8, language, "rust")) return .rust_analyzer;
            if (std.mem.eql(u8, language, "go")) return .gopls;
            if (std.mem.eql(u8, language, "sql")) return .sqllens;
            return if (std.mem.eql(u8, language, "zig") or std.mem.eql(u8, language, "zon")) .zls else .clangd;
        }
    };
    pub const Result = results.Result;
    pub const max_results = results.max_items;
    pub const ProbeOutcome = union(enum) { idle, pending, result: Result, cancelled, timed_out, invalid_response, server_error };
    pub const RequestInfo = struct { feature: Feature, document: ?u64, version: u64, caret: usize };
    pub const Options = struct {
        root: []const u8,
        configured: ?[]const u8 = null,
        path: []const u8 = "",
        zig: ?[]const u8 = null,
        home: ?[]const u8 = null,
        temporary: ?[]const u8 = null,
        cargo_home: ?[]const u8 = null,
        rustup_home: ?[]const u8 = null,
        go_bin: ?[]const u8 = null,
        go_path: ?[]const u8 = null,
        go_root: ?[]const u8 = null,
        go_cache: ?[]const u8 = null,
        go_module_cache: ?[]const u8 = null,
    };
    pub const Document = struct { id: u64, path: []const u8, version: u64, saved: u64, bytes: []const u8, saved_bytes: []const u8 = "" };
    const Tracked = struct {
        id: u64,
        path: []u8,
        uri: []u8,
        version: u64,
        saved: u64,
        revision: u31,
        end: wire.Position,
        snapshot: ?[]u8 = null,
    };
    const DecorationTarget = struct { id: u64, revision: u31 };
    const Decoration = enum { semantic, inlay };
    const DecorationRequest = struct {
        pending: ?rpc.Id = null,
        source: foundation.cancellation.Source = .{},
        attempted: bool = false,
    };
    const Probe = struct { id: rpc.Id, bytes: []const u8 };
    const HoverTarget = struct { document: u64, version: u64, offset: usize };

    pub fn init(a: std.mem.Allocator, io: std.Io) Client {
        return .{ .a = a, .io = io, .clock_adapter = .{ .io = io }, .probe_build = .{ .io = io } };
    }

    pub fn deinit(self: *Client) void {
        self.release();
        self.* = undefined;
    }

    pub fn busy(self: *const Client) bool {
        return switch (self.phase) {
            .stopped, .failed => false,
            else => true,
        };
    }

    pub fn start(self: *Client, options: Options) !void {
        if (self.busy()) return error.IllegalLanguageServerTransition;
        self.release();
        self.counters = .{};
        self.failure = null;
        self.version = null;
        self.outcome = .idle;
        self.restart_allowed = true;
        self.stop_wanted = false;
        self.phase = .starting;
        self.prepare(options) catch |err| self.fail(err);
    }

    fn prepare(self: *Client, options: Options) !void {
        self.root_uri = try wire.fileUri(self.a, options.root);
        self.root_path = try self.a.dupe(u8, options.root);
        self.executable = switch (self.server) {
            .zls => try Executable.resolve(self.a, self.io, options.configured, options.path, options.root),
            .clangd => try Executable.resolveLanguageServer(self.a, self.io, options.configured, options.path, options.root, if (@import("builtin").os.tag == .windows) "clangd.exe" else "clangd"),
            .rust_analyzer, .gopls, .sqllens => {
                try self.prepareExternalTool(options);
                return if (self.server == .gopls)
                    self.probe_build.startVersionSubcommandProbe(self.executable.?)
                else
                    self.probe_build.startVersionProbeWithEnv(self.executable.?, &self.tool_environment.?);
            },
        };
        if (options.zig) |zig| self.zig = try self.a.dupe(u8, zig);
        if (options.home) |home| self.home = try self.a.dupe(u8, home);
        if (options.temporary) |temporary| self.temporary = try self.a.dupe(u8, temporary);
        try self.probe_build.startVersionProbe(self.executable.?);
    }

    fn prepareExternalTool(self: *Client, options: Options) !void {
        const a = self.a;
        self.tool_environment = std.process.Environ.Map.init(a);
        const env = &self.tool_environment.?;
        if (options.home) |home| try env.put("HOME", home);
        if (options.temporary) |temporary| try env.put("TMPDIR", temporary);
        var path: std.ArrayList(u8) = .empty;
        defer path.deinit(a);
        var directories = std.mem.tokenizeScalar(u8, options.path, std.fs.path.delimiter);
        while (directories.next()) |directory| {
            try self.appendToolPath(&path, options.root, directory);
        }
        const fallback = switch (self.server) {
            .rust_analyzer => try self.rustToolDirectory(env, options),
            .gopls => try self.goToolDirectory(env, options),
            .sqllens => sql: {
                // SQL analysis uses schema files. Do not load workspace JavaScript.
                try env.put("SQLLENS_NO_PLUGINS", "1");
                break :sql null;
            },
            else => unreachable,
        };
        if (fallback) |bin| {
            defer a.free(bin);
            try self.appendToolPath(&path, options.root, bin);
        }
        if (@import("builtin").os.tag != .windows) {
            for ([_][]const u8{ "/usr/bin", "/bin", "/usr/sbin", "/sbin", "/opt/homebrew/bin", "/usr/local/bin" }) |directory|
                try self.appendToolPath(&path, options.root, directory);
        }
        self.executable = switch (self.server) {
            .rust_analyzer => try Executable.resolveRustAnalyzer(a, self.io, options.configured, path.items, options.root),
            .gopls => try Executable.resolveLanguageServer(a, self.io, options.configured, path.items, options.root, if (@import("builtin").os.tag == .windows) "gopls.exe" else "gopls"),
            .sqllens => try Executable.resolveLanguageServer(a, self.io, options.configured, path.items, options.root, "sqllens-language-server"),
            else => unreachable,
        };
        const bin = std.fs.path.dirname(self.executable.?) orelse return error.InvalidZlsExecutable;
        if (path.items.len == 0) return env.put("PATH", bin);
        const runtime_path = try std.fmt.allocPrint(a, "{s}{c}{s}", .{ bin, std.fs.path.delimiter, path.items });
        defer a.free(runtime_path);
        try env.put("PATH", runtime_path);
    }

    fn rustToolDirectory(self: *Client, env: *std.process.Environ.Map, options: Options) !?[]u8 {
        if (options.rustup_home) |home| try env.put("RUSTUP_HOME", home);
        if (options.cargo_home) |home| {
            try env.put("CARGO_HOME", home);
            return try std.fs.path.join(self.a, &.{ home, "bin" });
        }
        if (options.home) |home| return try std.fs.path.join(self.a, &.{ home, ".cargo", "bin" });
        return null;
    }

    fn goToolDirectory(self: *Client, env: *std.process.Environ.Map, options: Options) !?[]u8 {
        if (options.go_root) |root| try env.put("GOROOT", root);
        if (options.go_cache) |cache| try env.put("GOCACHE", cache);
        if (options.go_module_cache) |cache| try env.put("GOMODCACHE", cache);
        if (options.go_path) |path| try env.put("GOPATH", path);
        if (options.go_bin) |bin| {
            try env.put("GOBIN", bin);
            if (std.fs.path.isAbsolute(bin)) return try self.a.dupe(u8, bin);
        }
        if (options.go_path) |path| {
            var entries = std.mem.tokenizeScalar(u8, path, std.fs.path.delimiter);
            if (entries.next()) |first| return try std.fs.path.join(self.a, &.{ first, "bin" });
        }
        if (options.home) |home| return try std.fs.path.join(self.a, &.{ home, "go", "bin" });
        return null;
    }

    fn appendToolPath(self: *Client, path: *std.ArrayList(u8), root: []const u8, directory: []const u8) !void {
        if (!std.fs.path.isAbsolute(directory) or Executable.inside(root, directory)) return;
        var dir = std.Io.Dir.openDirAbsolute(self.io, directory, .{}) catch return;
        defer dir.close(self.io);
        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const len = dir.realPath(self.io, &buffer) catch return;
        if (Executable.inside(root, buffer[0..len])) return;
        if (path.items.len != 0) try path.append(self.a, std.fs.path.delimiter);
        try path.appendSlice(self.a, directory);
    }

    pub fn stop(self: *Client) void {
        self.stop_wanted = true;
        switch (self.phase) {
            .starting, .restart_wait, .failed => self.finish(),
            .ready => self.beginShutdown() catch |err| self.fail(err),
            .stopped, .initializing, .stopping => {},
        }
    }

    fn beginShutdown(self: *Client) !void {
        self.cancelProbe();
        self.cancelPointerHover();
        self.clearDecorations();
        try self.drainCancellations();
        for (&self.documents) |*entry| {
            if (entry.*) |doc| {
                try self.note("textDocument/didClose", .{ .textDocument = .{ .uri = doc.uri } });
                self.counters.closed +|= 1;
            }
        }
        self.clearDocuments();
        self.phase = .stopping;
        self.shutdown_acknowledged = false;
        self.control = try self.request("shutdown", null, &self.control_source, 2);
        self.wake_at = self.now() + 3 * std.time.ns_per_s;
    }

    fn launch(self: *Client) !void {
        var env = std.process.Environ.Map.init(self.a);
        defer env.deinit();
        if (self.home) |home| try env.put("HOME", home);
        if (self.temporary) |temporary| try env.put("TMPDIR", temporary);
        const windows = @import("builtin").os.tag == .windows;
        if (!windows) try env.put("PATH", "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin");
        const null_device = if (windows) "NUL" else "/dev/null";
        self.pipe = switch (self.server) {
            .zls => try Pipe.start(self.a, self.io, &.{ self.executable.?, "--log-file", null_device, "--enable-stderr-logs" }, &env),
            .clangd => try Pipe.startAt(self.a, self.io, &.{ self.executable.?, "--log=error" }, &env, .{ .path = self.root_path.? }),
            .rust_analyzer, .gopls => try Pipe.startAt(self.a, self.io, &.{self.executable.?}, &self.tool_environment.?, .{ .path = self.root_path.? }),
            .sqllens => try Pipe.startAt(self.a, self.io, &.{ self.executable.?, "--stdio" }, &self.tool_environment.?, .{ .path = self.root_path.? }),
        };
        self.phase = .initializing;
        switch (self.server) {
            .zls => try self.initialize(.{ .zig_exe_path = self.zig, .enable_build_on_save = false }),
            .clangd, .sqllens => try self.initialize(null),
            .rust_analyzer => try self.initialize(.{
                .cargo = .{ .buildScripts = .{ .enable = false } },
                .procMacro = .{ .enable = false },
                .checkOnSave = false,
            }),
            .gopls => try self.initialize(.{ .semanticTokens = true }),
        }
    }

    fn initialize(self: *Client, options: anytype) !void {
        const root = self.root_uri.?;
        const hover_formats: []const []const u8 = if (self.server == .rust_analyzer or self.server == .gopls or self.server == .sqllens)
            &.{ "markdown", "plaintext" }
        else
            &.{"plaintext"};
        self.control = try self.request("initialize", .{
            .processId = if (@import("builtin").os.tag == .windows) std.os.windows.GetCurrentProcessId() else std.c.getpid(),
            .clientInfo = .{ .name = "Zigide" },
            .rootUri = root,
            .workspaceFolders = .{.{ .uri = root, .name = "Workspace" }},
            .capabilities = .{
                .general = .{ .positionEncodings = .{ "utf-8", "utf-16" } },
                .textDocument = .{
                    .documentSymbol = .{ .hierarchicalDocumentSymbolSupport = true },
                    .completion = .{ .completionItem = .{ .snippetSupport = false } },
                    .definition = .{ .linkSupport = true },
                    .hover = .{ .contentFormat = hover_formats },
                    .publishDiagnostics = .{ .versionSupport = true },
                    .inlayHint = .{ .dynamicRegistration = false },
                    .semanticTokens = .{
                        .requests = .{ .full = true, .range = true },
                        .tokenTypes = .{ "namespace", "type", "class", "struct", "enum", "typeParameter", "parameter", "enumMember", "function", "method", "errorTag", "builtin", "builtinType", "interface", "macro", "property" },
                        .tokenModifiers = .{},
                        .formats = .{"relative"},
                        .overlappingTokenSupport = false,
                        .multilineTokenSupport = false,
                        .augmentsSyntaxTokens = true,
                    },
                },
            },
            .initializationOptions = options,
        }, &self.control_source, 8);
    }

    pub fn tick(self: *Client) void {
        self.step() catch |err| self.fail(err);
    }

    fn step(self: *Client) !void {
        switch (self.phase) {
            .stopped, .failed => return,
            .starting => {
                self.probe_build.tick();
                if (self.probe_build.child != null) return;
                const version = switch (self.server) {
                    .zls => try Executable.verifiedVersion(&self.probe_build),
                    .clangd => try self.clangdVersion(),
                    .rust_analyzer => try self.rustAnalyzerVersion(),
                    .gopls => try self.goplsVersion(),
                    .sqllens => try self.sqlLensVersion(),
                };
                self.version = try self.a.dupe(u8, version);
                return self.launch();
            },
            .restart_wait => {
                if (self.now() >= self.wake_at) try self.launch();
                return;
            },
            .initializing, .ready, .stopping => {},
        }
        try self.drainCancellations();
        self.requestDecorations();
        self.pipe.?.advance() catch |err| switch (err) {
            error.BrokenPipe => return error.ZlsExited,
            else => return err,
        };
        var budget: usize = 65536;
        for (0..32) |_| {
            const raw = (try self.pipe.?.receive(&budget)) orelse break;
            defer self.a.free(raw);
            try self.dispatch(raw);
            if (self.pipe == null) return;
        }
        const pipe = &self.pipe.?;
        if (try pipe.leaderExited()) {
            if (self.phase != .stopping or !self.shutdown_acknowledged) return error.ZlsExited;
            if (try pipe.reap()) |exit_code| {
                if (exit_code != 0) return error.ZlsUncleanShutdown;
                self.finish();
                return;
            }
        }
        if (self.phase == .stopping and self.now() >= self.wake_at) return error.ZlsShutdownTimeout;
    }

    fn clangdVersion(self: *const Client) ![]const u8 {
        switch (self.probe_build.completion orelse return error.ClangdVersionProbeFailed) {
            .exited => |code| if (code != 0) return error.ClangdVersionProbeFailed,
            .timed_out => return error.ClangdVersionTimeout,
            else => return error.ClangdVersionProbeFailed,
        }
        if (self.probe_build.outputIncomplete()) return error.InvalidClangdVersion;
        return identifyClangdVersion(self.probe_build.stdout.slice());
    }

    fn identifyClangdVersion(output: []const u8) ![]const u8 {
        const first = std.mem.sliceTo(output, '\n');
        const marker = "clangd version ";
        const marker_at = std.mem.indexOf(u8, first, marker) orelse return error.InvalidClangdVersion;
        if (marker_at != 0 and first[marker_at - 1] != ' ') return error.InvalidClangdVersion;
        const rest = first[marker_at + marker.len ..];
        const version = rest[0 .. std.mem.indexOfAny(u8, rest, " \r\t") orelse rest.len];
        if (version.len > 64) return error.InvalidClangdVersion;
        _ = std.SemanticVersion.parse(version) catch return error.InvalidClangdVersion;
        return version;
    }

    fn rustAnalyzerVersion(self: *const Client) ![]const u8 {
        switch (self.probe_build.completion orelse return error.RustAnalyzerVersionProbeFailed) {
            .exited => |code| if (code != 0) return error.RustAnalyzerVersionProbeFailed,
            .timed_out => return error.RustAnalyzerVersionTimeout,
            else => return error.RustAnalyzerVersionProbeFailed,
        }
        if (self.probe_build.outputIncomplete()) return error.InvalidRustAnalyzerVersion;
        return identifyRustAnalyzerVersion(self.probe_build.stdout.slice());
    }

    fn identifyRustAnalyzerVersion(output: []const u8) ![]const u8 {
        const prefix = "rust-analyzer ";
        const first = std.mem.sliceTo(output, '\n');
        if (!std.mem.startsWith(u8, first, prefix)) return error.InvalidRustAnalyzerVersion;
        const version = std.mem.sliceTo(std.mem.trim(u8, first[prefix.len..], " \t\r"), ' ');
        if (version.len > 64) return error.InvalidRustAnalyzerVersion;
        _ = std.SemanticVersion.parse(version) catch return error.InvalidRustAnalyzerVersion;
        return version;
    }

    fn goplsVersion(self: *const Client) ![]const u8 {
        switch (self.probe_build.completion orelse return error.GoplsVersionProbeFailed) {
            .exited => |code| if (code != 0) return error.GoplsVersionProbeFailed,
            .timed_out => return error.GoplsVersionTimeout,
            else => return error.GoplsVersionProbeFailed,
        }
        if (self.probe_build.outputIncomplete()) return error.InvalidGoplsVersion;
        return identifyGoplsVersion(self.probe_build.stdout.slice());
    }

    fn identifyGoplsVersion(output: []const u8) ![]const u8 {
        const first = std.mem.sliceTo(output, '\n');
        const prefix = "golang.org/x/tools/gopls v";
        if (!std.mem.startsWith(u8, first, prefix)) return error.InvalidGoplsVersion;
        const rest = first[prefix.len..];
        const version = rest[0 .. std.mem.indexOfAny(u8, rest, " \r\t") orelse rest.len];
        if (version.len > 64) return error.InvalidGoplsVersion;
        _ = std.SemanticVersion.parse(version) catch return error.InvalidGoplsVersion;
        return version;
    }

    fn sqlLensVersion(self: *const Client) ![]const u8 {
        switch (self.probe_build.completion orelse return error.SqlLensVersionProbeFailed) {
            .exited => |code| if (code != 0) return error.SqlLensVersionProbeFailed,
            .timed_out => return error.SqlLensVersionTimeout,
            else => return error.SqlLensVersionProbeFailed,
        }
        if (self.probe_build.outputIncomplete()) return error.InvalidSqlLensVersion;
        return identifySqlLensVersion(self.probe_build.stdout.slice());
    }

    fn identifySqlLensVersion(output: []const u8) ![]const u8 {
        const version = std.mem.trim(u8, output, " \t\r\n");
        if (version.len > 64) return error.InvalidSqlLensVersion;
        _ = std.SemanticVersion.parse(version) catch return error.InvalidSqlLensVersion;
        return version;
    }

    fn request(self: *Client, method: []const u8, params: anytype, source: *foundation.cancellation.Source, comptime seconds: i96) !rpc.Id {
        const id = try self.requests.begin(.{ .cancellation = source.token(), .deadline = .{ .ns = self.now() + seconds * std.time.ns_per_s } }, self.clock());
        errdefer self.requests.abandon(id);
        if (@TypeOf(params) == @TypeOf(null)) {
            try self.send(.{ .jsonrpc = "2.0", .id = @intFromEnum(id), .method = method });
        } else {
            try self.send(.{ .jsonrpc = "2.0", .id = @intFromEnum(id), .method = method, .params = params });
        }
        return id;
    }

    fn note(self: *Client, method: []const u8, params: anytype) !void {
        try self.send(.{ .jsonrpc = "2.0", .method = method, .params = params });
    }

    fn send(self: *Client, value: anytype) !void {
        const raw = try std.json.Stringify.valueAlloc(self.a, value, .{});
        defer self.a.free(raw);
        try self.pipe.?.send(raw);
    }

    fn dispatch(self: *Client, raw: []const u8) !void {
        if (!wire.withinDepth(raw)) {
            self.counters.ignored +|= 1;
            return;
        }
        var message = rpc.decode(self.a, raw, 1024 * 1024) catch |err| switch (err) {
            error.InvalidMessage => {
                self.counters.ignored +|= 1;
                return;
            },
            else => return err,
        };
        defer message.deinit();
        const value = message.parsed.value;
        switch (message.kind) {
            .notification => {
                const method = wire.field(value, "method").?.string;
                if (std.mem.eql(u8, method, "textDocument/publishDiagnostics")) {
                    self.publishDiagnostics(wire.field(value, "params") orelse return) catch {
                        self.counters.ignored +|= 1;
                    };
                }
                return;
            },
            .request => {
                const id = wire.field(value, "id").?;
                try self.send(.{ .jsonrpc = "2.0", .id = id, .@"error" = .{ .code = @as(i32, -32601), .message = "Method not supported" } });
                return;
            },
            else => {},
        }
        const disposition = self.requests.complete(message, self.clock());
        if (disposition == .ignored) {
            self.counters.ignored +|= 1;
            return;
        }
        const id = message.id().?;
        if (disposition == .cancelled or disposition == .timed_out) return self.cancelTerminal(id, disposition);
        if (self.control == id) {
            self.control = null;
            if (disposition != .result) return error.ZlsHandshakeRejected;
            const result = wire.field(value, "result").?;
            switch (self.phase) {
                .initializing => {
                    self.capability = try wire.capabilities(result);
                    try self.note("initialized", struct {}{});
                    self.phase = .ready;
                    if (self.stop_wanted) try self.beginShutdown();
                },
                .stopping => {
                    if (result != .null) return error.InvalidShutdownResult;
                    try self.send(.{ .jsonrpc = "2.0", .method = "exit" });
                    self.pipe.?.close_input = true;
                    self.shutdown_acknowledged = true;
                },
                else => return error.IllegalLanguageServerTransition,
            }
            return;
        }
        if (self.decorationFor(id)) |kind| {
            const request_slot = self.decoration_requests.getPtr(kind);
            request_slot.pending = null;
            request_slot.source = .{};
            if (disposition == .result and self.phase == .ready and self.supportsDecoration(kind))
                self.receiveDecoration(kind, wire.field(value, "result").?);
            return;
        }
        if (self.pending_hover == id) {
            self.pending_hover = null;
            self.hover_source = .{};
            if (disposition == .result) self.receivePointerHover(wire.field(value, "result").?);
            return;
        }
        const probe = self.pending_probe orelse return;
        if (probe.id != id) return;
        self.pending_probe = null;
        self.probe_source = .{};
        if (disposition != .result) {
            self.outcome = .server_error;
            return;
        }
        const info = self.request_info.?;
        const path = if (info.document) |document| path: {
            const tracked = self.find(document) orelse return error.LostLanguageDocument;
            if (tracked.version != info.version) return error.LostLanguageDocument;
            break :path tracked.path;
        } else "";
        const result = results.read(self.result_arena.?.allocator(), info.feature, wire.field(value, "result").?, .{
            .root = self.root_path.?,
            .path = path,
            .bytes = probe.bytes,
            .caret = info.caret,
            .encoding = self.capability.encoding,
        }) catch {
            self.outcome = .invalid_response;
            return;
        };
        self.outcome = .{ .result = result };
    }

    fn publishDiagnostics(self: *Client, params: std.json.Value) !void {
        if (self.phase != .ready) return;
        const sink = self.diagnostic_sink orelse return;
        const uri = wire.field(params, "uri") orelse return error.InvalidDiagnostics;
        if (uri != .string) return error.InvalidDiagnostics;
        const raw = wire.field(params, "diagnostics") orelse return error.InvalidDiagnostics;
        const revision = try diagnostic_wire.version(wire.field(params, "version"));
        for (self.documents) |maybe| {
            const doc = maybe orelse continue;
            if (!std.mem.eql(u8, doc.uri, uri.string)) continue;
            if (revision) |seen| if (seen != doc.revision) return;
            var arena = std.heap.ArenaAllocator.init(self.a);
            defer arena.deinit();
            const decoded = try diagnostic_wire.read(arena.allocator(), raw, if (revision != null) doc.snapshot else null, self.capability.encoding);
            sink.receive(sink.context, .{ .replace = .{
                .document = doc.id,
                .path = doc.path,
                .version = if (revision != null) doc.version else null,
                .entries = decoded.entries,
                .limited = decoded.limited,
            } });
            return;
        }
    }

    fn drainCancellations(self: *Client) !void {
        while (self.requests.poll(self.clock())) |done| try self.cancelTerminal(done.id, done.outcome);
    }

    fn cancelTerminal(self: *Client, id: rpc.Id, outcome: rpc.Outcome) !void {
        if (self.control == id) {
            self.control = null;
            return if (self.phase == .stopping) error.ZlsShutdownTimeout else error.ZlsStartupTimeout;
        }
        if (self.decorationFor(id)) |kind| {
            const request_slot = self.decoration_requests.getPtr(kind);
            request_slot.pending = null;
            request_slot.source = .{};
            try self.sendCancellation(id);
            return;
        }
        if (self.pending_hover == id) {
            self.pending_hover = null;
            self.hover_source = .{};
            return self.sendCancellation(id);
        }
        if (self.pending_probe) |probe| if (probe.id == id) {
            self.pending_probe = null;
            self.probe_source = .{};
            self.outcome = if (outcome == .cancelled) .cancelled else .timed_out;
            try self.sendCancellation(id);
            self.counters.cancelled +|= 1;
        };
    }

    fn sendCancellation(self: *Client, id: rpc.Id) !void {
        const bytes = try rpc.cancelPayload(self.a, id);
        defer self.a.free(bytes);
        try self.pipe.?.send(bytes);
    }

    /// Background decorations share the synchronized revision. Each request
    /// gets its own completion and cancellation independently of editing commands.
    pub fn decorateDocument(self: *Client, id: ?u64, version: u64) void {
        const doc = if (id) |document| self.find(document) else null;
        if (self.phase != .ready or doc == null or doc.?.version != version or
            (!self.supportsDecoration(.semantic) and !self.supportsDecoration(.inlay)))
        {
            self.clearDecorations();
            return;
        }
        const tracked = doc.?;
        if (self.decoration_target) |target| {
            if (target.id == tracked.id and target.revision == tracked.revision) return;
        }
        self.clearDecorations();
        self.decoration_target = .{ .id = tracked.id, .revision = tracked.revision };
        self.decoration_due = self.now() + 120 * std.time.ns_per_ms;
    }

    pub fn setInlayHints(self: *Client, enabled: bool) void {
        if (enabled == self.hints_enabled) return;
        self.hints_enabled = enabled;
        self.clearDecoration(.inlay);
    }

    pub fn semanticHighlights(self: *Client, id: u64, version: u64) ?[]const ports.SourceHighlight {
        if (!self.currentDecoration(id, version)) return null;
        return self.semantic_spans;
    }

    pub fn inlayHints(self: *Client, id: u64, version: u64) ?[]const ports.InlayHint {
        if (!self.hints_enabled or !self.currentDecoration(id, version)) return null;
        return if (self.hint_result) |result| result.hints else null;
    }

    fn currentDecoration(self: *Client, id: u64, version: u64) bool {
        const doc = self.decorationDocument() orelse return false;
        return self.phase == .ready and doc.id == id and doc.version == version;
    }

    fn decorationDocument(self: *Client) ?*Tracked {
        const target = self.decoration_target orelse return null;
        const doc = self.find(target.id) orelse return null;
        return if (doc.revision == target.revision) doc else null;
    }

    fn decorationFor(self: *const Client, id: rpc.Id) ?Decoration {
        for (std.enums.values(Decoration)) |kind| {
            if (self.decoration_requests.get(kind).pending == id) return kind;
        }
        return null;
    }

    fn supportsDecoration(self: *const Client, kind: Decoration) bool {
        return switch (kind) {
            .semantic => self.capability.semantic != null,
            .inlay => self.hints_enabled and self.capability.inlay_hints,
        };
    }

    fn clearDecoration(self: *Client, kind: Decoration) void {
        const request_slot = self.decoration_requests.getPtr(kind);
        if (request_slot.pending != null) _ = request_slot.source.cancel();
        request_slot.attempted = false;
        switch (kind) {
            .semantic => {
                if (self.semantic_spans) |spans| self.a.free(spans);
                self.semantic_spans = null;
            },
            .inlay => {
                if (self.hint_result) |*result| result.deinit();
                self.hint_result = null;
            },
        }
    }

    fn clearDecorations(self: *Client) void {
        for (std.enums.values(Decoration)) |kind| self.clearDecoration(kind);
        self.decoration_target = null;
    }

    fn requestDecorations(self: *Client) void {
        if (self.phase != .ready or self.now() < self.decoration_due or self.pipe.?.queued() > 512 * 1024) return;
        const doc = self.decorationDocument() orelse return;
        const document = .{ .uri = doc.uri };
        const range: wire.Range = .{ .start = .{}, .end = doc.end };
        for (std.enums.values(Decoration)) |kind| {
            const request_slot = self.decoration_requests.getPtr(kind);
            if (request_slot.pending != null or request_slot.attempted or !self.supportsDecoration(kind)) continue;
            request_slot.attempted = true;
            request_slot.pending = switch (kind) {
                .semantic => if (self.capability.semantic.?.mode == .full)
                    self.request("textDocument/semanticTokens/full", .{ .textDocument = document }, &request_slot.source, 5) catch continue
                else
                    self.request("textDocument/semanticTokens/range", .{ .textDocument = document, .range = range }, &request_slot.source, 5) catch continue,
                .inlay => self.request("textDocument/inlayHint", .{ .textDocument = document, .range = range }, &request_slot.source, 5) catch continue,
            };
        }
    }

    fn receiveDecoration(self: *Client, kind: Decoration, raw: std.json.Value) void {
        const doc = self.decorationDocument() orelse return;
        const snapshot = doc.snapshot orelse return;
        switch (kind) {
            .semantic => self.semantic_spans = semantic_wire.read(self.a, raw, self.capability.semantic.?, snapshot, self.capability.encoding) catch null,
            .inlay => self.hint_result = inlay_wire.read(self.a, raw, snapshot, self.capability.encoding) catch null,
        }
    }

    pub fn cancelProbe(self: *Client) void {
        if (self.pending_probe != null) _ = self.probe_source.cancel();
    }

    pub fn cancelPointerHover(self: *Client) void {
        if (self.pending_hover != null) _ = self.hover_source.cancel();
        if (self.hover_text) |text| self.a.free(text);
        self.hover_text = null;
        self.pointer_hover = null;
    }

    pub fn pointerHover(self: *Client, document: u64, version: u64, offset: usize) ![]const u8 {
        if (self.phase != .ready or self.stop_wanted or !self.capability.features.contains(.hover)) return "";
        const tracked = self.find(document) orelse return "";
        const bytes = tracked.snapshot orelse return "";
        if (tracked.version != version or offset >= bytes.len) return "";
        const target: HoverTarget = .{ .document = document, .version = version, .offset = offset };
        if (self.pointer_hover) |current| {
            if (std.meta.eql(current, target)) return self.hover_text orelse "";
        }
        self.cancelPointerHover();
        try self.drainCancellations();
        const position = try wire.endPosition(bytes[0..offset], self.capability.encoding);
        self.pending_hover = try self.request(Feature.hover.method(), .{
            .textDocument = .{ .uri = tracked.uri },
            .position = position,
        }, &self.hover_source, 3);
        self.pointer_hover = target;
        return "";
    }

    fn receivePointerHover(self: *Client, raw: std.json.Value) void {
        const target = self.pointer_hover orelse return;
        const tracked = self.find(target.document) orelse return;
        if (self.phase != .ready or tracked.version != target.version) return;
        var arena = std.heap.ArenaAllocator.init(self.a);
        defer arena.deinit();
        const result = results.read(arena.allocator(), .hover, raw, .{
            .root = self.root_path.?,
            .path = tracked.path,
            .bytes = tracked.snapshot orelse return,
            .caret = target.offset,
            .encoding = self.capability.encoding,
        }) catch return;
        if (result == .hover) self.hover_text = self.a.dupe(u8, result.hover.text) catch null;
    }

    fn cancelFor(self: *Client, document: u64) void {
        // Imports can change the roles in the active buffer.
        self.clearDecorations();
        self.cancelPointerHover();
        const info = self.request_info orelse return;
        if (info.document == document) {
            if (self.pending_probe == null) self.clearResult() else self.cancelProbe();
        } else if (self.pending_probe != null and info.feature != .formatting and info.feature != .document_symbols) {
            // A position-sensitive response can depend on another synced file.
            self.cancelProbe();
        }
    }

    pub fn observeDocument(self: *Client, id: u64, path: []const u8, version: u64) void {
        const tracked = self.find(id) orelse return;
        if (tracked.version != version or !std.mem.eql(u8, tracked.path, path)) self.cancelFor(id);
    }

    pub fn hasCurrentDocument(self: *Client, id: u64, path: []const u8, version: u64) bool {
        const tracked = self.find(id) orelse return false;
        return tracked.version == version and std.mem.eql(u8, tracked.path, path);
    }

    pub fn unavailable(self: *Client, feature: Feature, document: ?Document) ?[]const u8 {
        if (self.phase != .ready) return "Start the language server in the Language Server panel";
        if (!self.capability.features.contains(feature)) return "The connected server does not support this feature";
        if (feature == .workspace_symbols) return null;
        const doc = document orelse return "Open a supported source file in the workspace";
        if (!self.hasCurrentDocument(doc.id, doc.path, doc.version)) return "The document is unavailable or still synchronizing";
        return null;
    }

    pub const Query = struct {
        feature: Feature,
        document: ?Document = null,
        caret: usize = 0,
        symbol_query: []const u8 = "",
        tab_size: usize = 4,
        insert_spaces: bool = true,
    };

    pub fn query(self: *Client, request_data: Query) !void {
        const feature = request_data.feature;
        if (self.unavailable(feature, request_data.document) != null) return error.LanguageFeatureUnavailable;
        const doc = if (feature == .workspace_symbols) null else request_data.document.?;
        const bytes = if (doc) |d| d.bytes else "";
        if (bytes.len > max_document_bytes or request_data.caret > bytes.len or request_data.symbol_query.len > 256) return error.InvalidLanguageQuery;
        if (request_data.caret > 0 and request_data.caret < bytes.len and bytes[request_data.caret - 1] == '\r' and bytes[request_data.caret] == '\n') return error.InvalidLanguageQuery;
        const position = try wire.endPosition(bytes[0..request_data.caret], self.capability.encoding);
        self.cancelProbe();
        try self.drainCancellations();
        self.clearResult();
        self.result_arena = std.heap.ArenaAllocator.init(self.a);
        errdefer self.clearResult();
        const snapshot = try self.result_arena.?.allocator().dupe(u8, bytes);
        const uri = if (doc) |d| self.find(d.id).?.uri else "";
        const text_document = .{ .uri = uri };
        const method = feature.method();
        const id = switch (feature) {
            .workspace_symbols => try self.request(method, .{ .query = request_data.symbol_query }, &self.probe_source, workspace_query_seconds),
            .document_symbols => try self.request(method, .{ .textDocument = text_document }, &self.probe_source, 5),
            .formatting => try self.request(method, .{ .textDocument = text_document, .options = .{ .tabSize = request_data.tab_size, .insertSpaces = request_data.insert_spaces } }, &self.probe_source, 5),
            .references => try self.request(method, .{ .textDocument = text_document, .position = position, .context = .{ .includeDeclaration = true } }, &self.probe_source, workspace_query_seconds),
            else => try self.request(method, .{ .textDocument = text_document, .position = position }, &self.probe_source, 5),
        };
        self.pending_probe = .{ .id = id, .bytes = snapshot };
        self.request_info = .{ .feature = feature, .document = if (doc) |d| d.id else null, .version = if (doc) |d| d.version else 0, .caret = request_data.caret };
        self.outcome = .pending;
    }

    pub fn locationSpan(self: *const Client, bytes: []const u8, target: Location) !Span {
        if (bytes.len > max_document_bytes) return error.DocumentTooLargeForZls;
        return results.span(bytes, self.capability.encoding, target.range);
    }

    pub fn documentVersion(self: *const Client, path: []const u8) ?u64 {
        for (self.documents) |entry| {
            const doc = entry orelse continue;
            if (std.mem.eql(u8, doc.path, path)) return doc.version;
        }
        return null;
    }

    pub fn clearResult(self: *Client) void {
        std.debug.assert(self.pending_probe == null);
        if (self.result_arena) |*arena| arena.deinit();
        self.result_arena = null;
        self.outcome = .idle;
        self.request_info = null;
    }

    pub fn endSync(self: *Client, present: []const u64) !void {
        if (self.phase != .ready) return;
        for (&self.documents) |*entry| {
            const tracked = entry.* orelse continue;
            if (std.mem.indexOfScalar(u64, present, tracked.id) == null) try self.closeDocument(entry);
        }
    }

    fn closeDocument(self: *Client, entry: *?Tracked) !void {
        const tracked = entry.*.?;
        self.cancelFor(tracked.id);
        try self.drainCancellations();
        try self.note("textDocument/didClose", .{ .textDocument = .{ .uri = tracked.uri } });
        if (self.diagnostic_sink) |sink| sink.receive(sink.context, .{ .close = tracked.id });
        if (tracked.snapshot) |snapshot| self.a.free(snapshot);
        self.a.free(tracked.uri);
        self.a.free(tracked.path);
        entry.* = null;
        self.counters.closed +|= 1;
    }

    pub fn wantsDocument(self: *Client, id: u64, path: []const u8, version: u64, saved: u64) bool {
        if (self.phase != .ready or !self.capability.open_close or self.pipe.?.queued() > 512 * 1024) return false;
        const known = self.find(id) orelse return true;
        return known.version != version or known.saved != saved or !std.mem.eql(u8, known.path, path);
    }

    pub fn wantsSavedText(self: *Client, id: u64, saved: u64) bool {
        if (self.capability.save != .text) return false;
        const tracked = self.find(id) orelse return false;
        return tracked.saved != saved;
    }

    pub fn sync(self: *Client, doc: Document) !void {
        if (Server.forPath(doc.path) != self.server) return error.UnsupportedLanguageDocument;
        const language = Server.languageId(doc.path).?;
        if (!self.wantsDocument(doc.id, doc.path, doc.version, doc.saved)) return;
        if (doc.bytes.len > max_document_bytes or doc.saved_bytes.len > max_document_bytes) return error.DocumentTooLargeForZls;
        for (&self.documents) |*entry| {
            const known = entry.* orelse continue;
            if (known.id == doc.id and !std.mem.eql(u8, known.path, doc.path)) try self.closeDocument(entry);
        }
        if (self.find(doc.id)) |tracked| {
            if (tracked.version != doc.version) {
                self.cancelFor(doc.id);
                try self.drainCancellations();
                const revision = try std.math.add(u31, self.wire_revision, 1);
                const snapshot = try self.documentSnapshot(doc.bytes);
                errdefer if (snapshot) |bytes| self.a.free(bytes);
                if (self.capability.change == .none) {
                    // A server without change notifications cannot safely
                    // answer for an edited open buffer.
                    const end = try wire.endPosition(doc.bytes, self.capability.encoding);
                    try self.note("textDocument/didClose", .{ .textDocument = .{ .uri = tracked.uri } });
                    try self.note("textDocument/didOpen", .{ .textDocument = .{ .uri = tracked.uri, .languageId = language, .version = revision, .text = doc.bytes } });
                    tracked.end = end;
                    tracked.revision = revision;
                } else {
                    const end = try wire.endPosition(doc.bytes, self.capability.encoding);
                    const range: ?wire.Range = if (self.capability.change == .incremental) .{ .start = .{}, .end = tracked.end } else null;
                    const change = struct {
                        range: ?wire.Range,
                        text: []const u8,
                        pub fn jsonStringify(value: @This(), stream: anytype) !void {
                            try stream.beginObject();
                            if (value.range) |r| {
                                try stream.objectField("range");
                                try stream.write(r);
                            }
                            try stream.objectField("text");
                            try stream.write(value.text);
                            try stream.endObject();
                        }
                    }{ .range = range, .text = doc.bytes };
                    try self.note("textDocument/didChange", .{ .textDocument = .{ .uri = tracked.uri, .version = revision }, .contentChanges = .{change} });
                    tracked.revision = revision;
                    tracked.end = end;
                    self.counters.changed +|= 1;
                }
                if (tracked.snapshot) |previous| self.a.free(previous);
                tracked.snapshot = snapshot;
                tracked.version = doc.version;
                self.wire_revision = revision;
            }
            if (tracked.saved != doc.saved) {
                switch (self.capability.save) {
                    .none => {},
                    .notification => try self.note("textDocument/didSave", .{ .textDocument = .{ .uri = tracked.uri } }),
                    .text => try self.note("textDocument/didSave", .{ .textDocument = .{ .uri = tracked.uri }, .text = doc.saved_bytes }),
                }
                if (self.capability.save != .none) self.counters.saved +|= 1;
                tracked.saved = doc.saved;
            }
            return;
        }
        for (&self.documents) |*entry| {
            if (entry.* != null) continue;
            const end = try wire.endPosition(doc.bytes, self.capability.encoding);
            const uri = try wire.fileUri(self.a, doc.path);
            errdefer self.a.free(uri);
            const root = self.root_uri.?;
            if (!std.mem.startsWith(u8, uri, root) or uri.len == root.len or (root[root.len - 1] != '/' and uri[root.len] != '/')) return error.InvalidDocumentPath;
            const path = try self.a.dupe(u8, doc.path);
            errdefer self.a.free(path);
            const revision = try std.math.add(u31, self.wire_revision, 1);
            const snapshot = try self.documentSnapshot(doc.bytes);
            errdefer if (snapshot) |bytes| self.a.free(bytes);
            try self.note("textDocument/didOpen", .{ .textDocument = .{ .uri = uri, .languageId = language, .version = revision, .text = doc.bytes } });
            entry.* = .{ .id = doc.id, .path = path, .uri = uri, .version = doc.version, .saved = doc.saved, .revision = revision, .end = end, .snapshot = snapshot };
            self.wire_revision = revision;
            self.counters.opened +|= 1;
            return;
        }
    }

    fn find(self: *Client, id: u64) ?*Tracked {
        for (&self.documents) |*entry| if (entry.*) |*doc| {
            if (doc.id == id) return doc;
        };
        return null;
    }

    fn clock(self: *Client) foundation.clock.Clock {
        return self.clock_adapter.clock();
    }

    fn now(self: *Client) i96 {
        return self.clock().monotonic().ns;
    }

    fn documentSnapshot(self: *Client, bytes: []const u8) !?[]u8 {
        if (self.diagnostic_sink != null or self.capability.semantic != null or self.capability.inlay_hints or self.capability.features.contains(.hover))
            return try self.a.dupe(u8, bytes);
        return null;
    }

    fn clearDocuments(self: *Client) void {
        for (&self.documents) |*entry| {
            if (entry.*) |doc| {
                self.a.free(doc.uri);
                self.a.free(doc.path);
                if (doc.snapshot) |snapshot| self.a.free(snapshot);
            }
            entry.* = null;
        }
        if (self.diagnostic_sink) |sink| sink.receive(sink.context, .reset);
    }

    fn closeConnection(self: *Client) void {
        self.probe_build.deinit();
        if (self.pipe) |*pipe| pipe.deinit();
        self.pipe = null;
        self.clearDocuments();
        self.requests.disconnect();
        self.decoration_requests = .initFill(.{});
        self.clearDecorations();
        self.control = null;
        self.cancelPointerHover();
        self.pending_hover = null;
        self.hover_source = .{};
        self.pending_probe = null;
        self.probe_source = .{};
        self.control_source = .{};
        self.capability = .{};
        self.wire_revision = 0;
        self.clearResult();
    }

    fn release(self: *Client) void {
        self.closeConnection();
        if (self.tool_environment) |*env| env.deinit();
        self.tool_environment = null;
        if (self.executable) |path| self.a.free(path);
        if (self.root_uri) |uri| self.a.free(uri);
        if (self.root_path) |path| self.a.free(path);
        if (self.zig) |path| self.a.free(path);
        if (self.home) |path| self.a.free(path);
        if (self.temporary) |path| self.a.free(path);
        if (self.version) |version| self.a.free(version);
        self.executable = null;
        self.root_uri = null;
        self.root_path = null;
        self.zig = null;
        self.home = null;
        self.temporary = null;
        self.version = null;
    }

    fn finish(self: *Client) void {
        self.release();
        self.failure = null;
        self.phase = .stopped;
    }

    fn fail(self: *Client, err: anyerror) void {
        self.failure = err;
        if (err == error.ZlsExited and self.phase == .ready and self.restart_allowed and !self.stop_wanted) {
            self.closeConnection();
            self.restart_allowed = false;
            self.phase = .restart_wait;
            self.wake_at = self.now() + 500 * std.time.ns_per_ms;
        } else {
            self.release();
            self.phase = .failed;
        }
    }

    pub fn reportSyncFailure(self: *Client, err: anyerror) void {
        if (err != error.ServerBackpressure) self.fail(err);
    }

    pub fn status(self: *const Client) []const u8 {
        if (self.server == .sqllens) return switch (self.phase) {
            .stopped => "SQLLens stopped",
            .starting => "Checking the SQLLens executable…",
            .initializing => "Initializing SQLLens…",
            .ready => "SQLLens ready",
            .stopping => "Stopping SQLLens…",
            .restart_wait => "SQLLens exited. Retrying once…",
            .failed => switch (self.failure orelse unreachable) {
                error.ZlsNotFound => "Install sqllens-language-server and make it available on PATH.",
                error.ZlsInsideWorkspace => "Choose a SQLLens executable located outside the workspace.",
                error.ExpectedAbsoluteZlsPath => "Provide an absolute path to sqllens-language-server.",
                error.ZlsPermissionDenied => "Check execute permissions on the SQLLens executable.",
                error.SqlLensVersionTimeout => "The SQLLens version check timed out.",
                error.SqlLensVersionProbeFailed => "Could not run SQLLens. Check that Node.js is on PATH.",
                error.InvalidSqlLensVersion => "The SQLLens executable could not be identified.",
                else => "SQLLens failed. Use Start SQLLens to retry.",
            },
        };
        if (self.server == .gopls) return switch (self.phase) {
            .stopped => "gopls stopped",
            .starting => "Checking the gopls executable…",
            .initializing => "Initializing gopls…",
            .ready => "gopls ready",
            .stopping => "Stopping gopls…",
            .restart_wait => "gopls exited. Retrying once…",
            .failed => switch (self.failure orelse unreachable) {
                error.ZlsNotFound => "Install gopls and make it available on PATH or in your Go bin directory.",
                error.ZlsInsideWorkspace => "Choose a gopls executable located outside the workspace.",
                error.ExpectedAbsoluteZlsPath => "Provide an absolute path to gopls.",
                error.ZlsPermissionDenied => "Check execute permissions on gopls.",
                error.GoplsVersionTimeout => "The gopls version check timed out.",
                error.InvalidGoplsVersion, error.GoplsVersionProbeFailed => "The gopls executable could not be identified.",
                else => "gopls failed. Use Start gopls to retry.",
            },
        };
        if (self.server == .rust_analyzer) return switch (self.phase) {
            .stopped => "rust-analyzer stopped",
            .starting => "Checking the rust-analyzer executable…",
            .initializing => "Initializing rust-analyzer…",
            .ready => "rust-analyzer ready",
            .stopping => "Stopping rust-analyzer…",
            .restart_wait => "rust-analyzer exited. Retrying once…",
            .failed => switch (self.failure orelse unreachable) {
                error.ZlsNotFound, error.RustAnalyzerVersionProbeFailed => "Install the rust-analyzer component for your Rust toolchain.",
                error.ZlsInsideWorkspace => "Choose a rust-analyzer executable located outside the workspace.",
                error.ExpectedAbsoluteZlsPath => "Provide an absolute path to rust-analyzer.",
                error.ZlsPermissionDenied => "Check execute permissions on rust-analyzer.",
                error.RustAnalyzerVersionTimeout => "The rust-analyzer version check timed out.",
                error.InvalidRustAnalyzerVersion => "The rust-analyzer executable could not be identified.",
                else => "rust-analyzer failed. Use Start rust-analyzer to retry.",
            },
        };
        if (self.server == .clangd) return switch (self.phase) {
            .stopped => "clangd stopped",
            .starting => "Checking the clangd executable…",
            .initializing => "Initializing clangd…",
            .ready => "clangd ready",
            .stopping => "Stopping clangd…",
            .restart_wait => "clangd exited. Retrying once…",
            .failed => switch (self.failure orelse unreachable) {
                error.ZlsNotFound => "Install clangd and make it available on PATH.",
                error.ZlsInsideWorkspace => "Choose a clangd executable located outside the workspace.",
                error.ExpectedAbsoluteZlsPath => "Provide an absolute path to clangd.",
                error.ZlsPermissionDenied => "Check execute permissions on clangd.",
                error.ClangdVersionTimeout => "The clangd version check timed out.",
                error.InvalidClangdVersion, error.ClangdVersionProbeFailed => "The clangd executable could not be identified.",
                else => "clangd failed. Use Start clangd to retry.",
            },
        };
        return switch (self.phase) {
            .stopped => "ZLS stopped",
            .starting => "Checking the ZLS executable…",
            .initializing => if (self.stop_wanted) "Waiting to stop ZLS…" else "Initializing ZLS…",
            .ready => "ZLS ready",
            .stopping => "Stopping ZLS…",
            .restart_wait => "ZLS exited. Retrying once…",
            .failed => switch (self.failure orelse unreachable) {
                error.ZlsExited => "ZLS exited. Use Start ZLS to retry.",
                error.ZlsStartupTimeout => "ZLS did not initialize before the deadline.",
                error.ZlsShutdownTimeout => "ZLS shutdown exceeded the deadline. The process was stopped.",
                error.ZlsUncleanShutdown => "ZLS reported an unsuccessful shutdown.",
                error.InvalidInitializeResult, error.UnsupportedPositionEncoding, error.ZlsHandshakeRejected => "ZLS could not negotiate a supported session.",
                error.ZlsNotFound, error.ExpectedAbsoluteZlsPath, error.ZlsInsideWorkspace, error.ZlsPermissionDenied, error.InvalidZlsExecutable, error.InvalidZlsVersion, error.UnsupportedZlsVersion, error.ZlsVersionTimeout => Executable.failureMessage(self.failure.?),
                else => "ZLS failed. Use Start ZLS to retry.",
            },
        };
    }
};

test {
    _ = wire;
}

test "route C, C++, Go, Rust, SQL, Zig and ZON to their language servers" {
    try std.testing.expectEqual(Client.Server.clangd, Client.Server.forPath("/work/counter.c").?);
    try std.testing.expectEqualStrings("c", Client.Server.languageId("/work/counter.c").?);
    try std.testing.expectEqualStrings("cpp", Client.Server.languageId("/work/counter.C").?);
    try std.testing.expectEqualStrings("cpp", Client.Server.languageId("/work/counter.hpp").?);
    try std.testing.expectEqual(Client.Server.zls, Client.Server.forPath("/work/نص.zig").?);
    try std.testing.expectEqual(Client.Server.rust_analyzer, Client.Server.forPath("/work/تحية.rs").?);
    try std.testing.expectEqualStrings("rust", Client.Server.languageId("/work/تحية.rs").?);
    try std.testing.expectEqual(Client.Server.gopls, Client.Server.forPath("/work/تحية.go").?);
    try std.testing.expectEqualStrings("go", Client.Server.languageId("/work/تحية.go").?);
    try std.testing.expectEqual(Client.Server.sqllens, Client.Server.forPath("/work/تحية.SQL").?);
    try std.testing.expectEqualStrings("sql", Client.Server.languageId("/work/تحية.SQL").?);
    try std.testing.expectEqualStrings("zon", Client.Server.languageId("/work/build.zig.zon").?);
    try std.testing.expectEqual(null, Client.Server.forPath("/work/notes.md"));
}

test "identify the SQLLens executable version" {
    try std.testing.expectEqualStrings("0.5.0", try Client.identifySqlLensVersion("0.5.0\r\n"));
    try std.testing.expectError(error.InvalidSqlLensVersion, Client.identifySqlLensVersion("node v22.14.0"));
}

test "identify gopls version subcommand output" {
    try std.testing.expectEqualStrings("0.23.0", try Client.identifyGoplsVersion("golang.org/x/tools/gopls v0.23.0\n"));
    try std.testing.expectEqualStrings("0.23.0-pre.1", try Client.identifyGoplsVersion("golang.org/x/tools/gopls v0.23.0-pre.1\r\n"));
    try std.testing.expectError(error.InvalidGoplsVersion, Client.identifyGoplsVersion("go version go1.27.1 darwin/arm64"));
}

test "identify both toolchain and standalone rust-analyzer releases" {
    try std.testing.expectEqualStrings("1.85.0", try Client.identifyRustAnalyzerVersion("rust-analyzer 1.85.0 (4d91de4e 2025-02-17)\n"));
    try std.testing.expectEqualStrings("0.3.2282-standalone", try Client.identifyRustAnalyzerVersion("rust-analyzer 0.3.2282-standalone (example)\n"));
    try std.testing.expectError(error.InvalidRustAnalyzerVersion, Client.identifyRustAnalyzerVersion("rustup 1.28.1"));
}

test "identify upstream and vendor clangd versions independently of ZLS" {
    try std.testing.expectEqualStrings("21.0.0", try Client.identifyClangdVersion("Apple clangd version 21.0.0 (clang-2100.3.34.2)\nFeatures: mac+xpc"));
    try std.testing.expectEqualStrings("19.1.7", try Client.identifyClangdVersion("Debian clangd version 19.1.7\n"));
    try std.testing.expectEqualStrings("20.1.8", try Client.identifyClangdVersion("clangd version 20.1.8"));
    try std.testing.expectError(error.InvalidClangdVersion, Client.identifyClangdVersion("0.16.0"));
}

test "illegal starts and unknown or malformed messages preserve ready state" {
    const a = std.testing.allocator;
    var client = Client.init(a, std.testing.io);
    defer client.deinit();
    client.phase = .ready;
    client.counters.opened = 3;
    try std.testing.expectError(error.IllegalLanguageServerTransition, client.start(.{ .root = "/work" }));
    try client.dispatch(&([_]u8{'['} ** 65));
    try client.dispatch("{\"jsonrpc\":\"2.0\",\"id\":19,\"result\":null}");
    try client.dispatch("{\"jsonrpc\":\"2.0\",\"id\":1,\"id\":2,\"result\":null}");
    try std.testing.expectEqual(Client.Phase.ready, client.phase);
    try std.testing.expectEqual(@as(usize, 3), client.counters.opened);
    try std.testing.expectEqual(@as(usize, 3), client.counters.ignored);
    try std.testing.expectEqual(@as(usize, 0), client.requests.count());
}

test "a newer document version invalidates the old probe even before it is queued" {
    const a = std.testing.allocator;
    var client = Client.init(a, std.testing.io);
    defer client.deinit();
    const path = try a.dupe(u8, "/work/نص.zig");
    const uri = wire.fileUri(a, path) catch |err| {
        a.free(path);
        return err;
    };
    client.documents[0] = .{ .id = 1, .path = path, .uri = uri, .version = 5, .saved = 4, .revision = 2, .end = .{} };
    client.pending_probe = .{ .id = @enumFromInt(1), .bytes = "" };
    client.request_info = .{ .feature = .document_symbols, .document = 1, .version = 5, .caret = 0 };
    client.observeDocument(1, path, 5);
    try std.testing.expect(!client.probe_source.token().isCancelled());
    client.observeDocument(1, path, 6);
    try std.testing.expect(client.probe_source.token().isCancelled());
    try std.testing.expect(!client.hasCurrentDocument(1, path, 6));
}

test "pointer hover decodes Arabic documentation without taking the completion slot" {
    const a = std.testing.allocator;
    var client = Client.init(a, std.testing.io);
    defer client.deinit();
    client.phase = .ready;
    client.root_path = try a.dupe(u8, "/work");
    const path = try a.dupe(u8, "/work/نص.zig");
    const uri = try wire.fileUri(a, path);
    client.documents[0] = .{ .id = 1, .path = path, .uri = uri, .version = 9, .saved = 9, .revision = 3, .end = .{}, .snapshot = try a.dupe(u8, "أ😀 @ptrCast") };
    client.capability.encoding = .utf16;
    const deadline: foundation.clock.MonotonicTime = .{ .ns = client.now() + std.time.ns_per_s };
    const completion_id = try client.requests.begin(.{ .cancellation = client.probe_source.token(), .deadline = deadline }, client.clock());
    client.pending_probe = .{ .id = completion_id, .bytes = "" };
    client.outcome = .pending;
    client.pointer_hover = .{ .document = 1, .version = 9, .offset = 7 };
    const response = "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":{{\"contents\":\"وصف الدالة\",\"range\":{{\"start\":{{\"line\":0,\"character\":4}},\"end\":{{\"line\":0,\"character\":12}}}}}}}}";
    var message: [512]u8 = undefined;
    const hover_id = try client.requests.begin(.{ .cancellation = client.hover_source.token(), .deadline = deadline }, client.clock());
    client.pending_hover = hover_id;
    try client.dispatch(try std.fmt.bufPrint(&message, response, .{@intFromEnum(hover_id)}));
    try std.testing.expectEqualStrings("وصف الدالة", client.hover_text.?);
    try std.testing.expectEqual(completion_id, client.pending_probe.?.id);
    try std.testing.expect(client.outcome == .pending);

    client.cancelPointerHover();
    const stale_id = try client.requests.begin(.{ .cancellation = client.hover_source.token(), .deadline = deadline }, client.clock());
    client.pending_hover = stale_id;
    client.pointer_hover = .{ .document = 1, .version = 9, .offset = 7 };
    client.documents[0].?.version = 10;
    try client.dispatch(try std.fmt.bufPrint(&message, response, .{@intFromEnum(stale_id)}));
    try std.testing.expectEqual(null, client.hover_text);
    try std.testing.expectEqual(completion_id, client.pending_probe.?.id);
}

test "late diagnostics are ignored across revisions and reopened documents" {
    const Capture = struct {
        total: usize = 0,
        version: ?u64 = null,
        span: ?ports.diagnostics.Span = null,
        fn receive(raw: *anyopaque, event: Client.DiagnosticEvent) void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            if (event != .replace) return;
            self.total += 1;
            self.version = event.replace.version;
            self.span = if (event.replace.entries.len == 0) null else event.replace.entries[0].span;
        }
    };
    const a = std.testing.allocator;
    var capture: Capture = .{};
    var client = Client.init(a, std.testing.io);
    defer client.deinit();
    client.phase = .ready;
    client.diagnostic_sink = .{ .context = &capture, .receive = Capture.receive };
    const path = try a.dupe(u8, "/work/نص.zig");
    const uri = try wire.fileUri(a, path);
    client.documents[0] = .{ .id = 1, .path = path, .uri = uri, .version = 9, .saved = 8, .revision = 4, .end = .{}, .snapshot = try a.dupe(u8, "ن😀") };
    const template = "{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{{\"uri\":\"{s}\",\"version\":{d},\"diagnostics\":[{{\"message\":\"خطأ\",\"range\":{{\"start\":{{\"line\":0,\"character\":1}},\"end\":{{\"line\":0,\"character\":3}}}}}}]}}}}";
    var buffer: [650]u8 = undefined;
    try client.dispatch(try std.fmt.bufPrint(&buffer, template, .{ uri, 3 }));
    try client.dispatch(try std.fmt.bufPrint(&buffer, template, .{ uri, 5 }));
    try std.testing.expectEqual(@as(usize, 0), capture.total);
    try client.dispatch(try std.fmt.bufPrint(&buffer, template, .{ uri, 4 }));
    try std.testing.expectEqual(@as(usize, 1), capture.total);
    try std.testing.expectEqual(@as(?u64, 9), capture.version);
    try std.testing.expectEqualDeep(ports.diagnostics.Span{ .start = 2, .end = 6 }, capture.span.?);
    client.documents[0].?.revision = 6;
    client.documents[0].?.id = 2;
    try client.dispatch(try std.fmt.bufPrint(&buffer, template, .{ uri, 4 }));
    try std.testing.expectEqual(@as(usize, 1), capture.total);
}
