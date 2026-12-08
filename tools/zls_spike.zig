//! Opt-in round trip through the production client and the pinned real ZLS.
const std = @import("std");
const Client = @import("adapters").LspClient;
const options = @import("spike_options");

pub fn main(init: std.process.Init) !void {
    const a = init.gpa;
    const io = init.io;
    const cwd = std.Io.Dir.cwd();
    var random: [16]u8 = undefined;
    io.random(&random);
    const name = "zigide-zls-integration-" ++ std.fmt.bytesToHex(random, .lower);
    const temporary = try std.Io.Dir.openDirAbsolute(io, init.environ_map.get("TMPDIR") orelse "/tmp", .{});
    defer temporary.close(io);
    try temporary.createDir(io, name, .fromMode(0o700));
    defer temporary.deleteTree(io, name) catch {};
    var workspace = try temporary.openDir(io, name, .{});
    defer workspace.close(io);
    try workspace.createDir(io, "src", .default_dir);
    var source: []const u8 = undefined;
    const fixture = try cwd.openDir(io, "tests/fixtures/zig-work-loop", .{});
    defer fixture.close(io);
    var file_arena = std.heap.ArenaAllocator.init(a);
    defer file_arena.deinit();
    for ([_][]const u8{ "build.zig", "src/main.zig", "src/greeting.zig", "src/نص.zig" }) |path| {
        const bytes = try fixture.readFileAlloc(io, path, file_arena.allocator(), .limited(16384));
        try workspace.writeFile(io, .{ .sub_path = path, .data = bytes });
        if (std.mem.eql(u8, path, "src/نص.zig")) source = bytes;
    }
    const root = try temporary.realPathFileAlloc(io, name, a);
    defer a.free(root);
    const filename = try std.fs.path.join(a, &.{ root, "src", "نص.zig" });
    defer a.free(filename);
    const changed = try std.mem.concat(a, u8, &.{ source, "\npub const lifecycle_probe = \"تزامن\";\n" });
    defer a.free(changed);

    const config: Client.Options = .{
        .root = root,
        .configured = if (std.mem.eql(u8, options.zls, "zls")) null else options.zls,
        .path = init.environ_map.get("PATH") orelse "",
        .zig = options.zig,
        .home = root,
    };
    var client = Client.init(a, io);
    defer client.deinit();
    var measured = std.Io.Clock.awake.now(io).nanoseconds;
    try client.start(config);
    try waitPhase(&client, .ready);
    previewTiming(io, "zls_start", measured);
    var arabic: Client.Document = .{ .id = 1, .path = filename, .version = 1, .saved = 1, .bytes = source };
    if (client.pipe == null or client.version == null or client.unavailable(.document_symbols, arabic) == null or client.counters.opened != 0)
        return error.InvalidStartupState;

    measured = std.Io.Clock.awake.now(io).nanoseconds;
    try client.sync(arabic);
    try client.query(.{ .feature = .document_symbols, .document = arabic });
    const original = try waitSymbols(&client);
    previewTiming(io, "zls_first_arabic_symbols", measured);
    if (original == 0) return error.MissingArabicFixtureSymbols;
    arabic.version = 2;
    arabic.bytes = changed;
    try client.sync(arabic);
    try client.query(.{ .feature = .document_symbols, .document = arabic });
    const updated = try waitSymbols(&client);
    if (updated != original + 1) return error.UnsavedArabicChangeNotObserved;

    try workspace.writeFile(io, .{ .sub_path = "src/نص.zig", .data = changed });
    arabic.saved = 2;
    arabic.saved_bytes = changed;
    try client.sync(arabic);
    try client.query(.{ .feature = .document_symbols, .document = arabic });
    measured = std.Io.Clock.awake.now(io).nanoseconds;
    client.cancelProbe();
    client.tick();
    if (client.outcome != .cancelled or client.pending_probe != null or client.requests.count() != 0)
        return error.LanguageRequestNotCancelled;
    previewTiming(io, "zls_cancel", measured);
    try client.query(.{ .feature = .document_symbols, .document = arabic });
    if (try waitSymbols(&client) != updated) return error.CancelledRequestDisplacedCurrentResult;
    try waitForProbeDeadline(&client, arabic);
    try client.endSync(&.{});
    if (client.unavailable(.document_symbols, arabic) == null or client.counters.closed != 1) return error.ClosedDocumentStillTracked;
    client.stop();
    try waitPhase(&client, .stopped);
    if (client.pipe != null or client.requests.count() != 0 or client.counters.opened != 1 or client.counters.changed != 1 or client.counters.saved != 1 or client.counters.cancelled != 2)
        return error.UncleanLifecycleShutdown;

    try client.start(config);
    try waitPhase(&client, .ready);
    try verifyFeatures(&client, file_arena.allocator(), fixture, root, arabic);
    try verifyDiagnostics(&client, file_arena.allocator(), arabic);
    try verifySemanticHighlighting(&client, file_arena.allocator(), workspace, root);
    try verifyInlayHints(&client, file_arena.allocator(), workspace, root);
    const old_pid = client.pipe.?.child.id.?;
    measured = std.Io.Clock.awake.now(io).nanoseconds;
    try std.posix.kill(old_pid, .KILL);
    try waitPhase(&client, .restart_wait);
    try waitPhase(&client, .ready);
    const new_pid = client.pipe.?.child.id.?;
    previewTiming(io, "zls_crash_restart", measured);
    if (new_pid == old_pid) return error.ServerWasNotRestarted;
    try std.posix.kill(new_pid, .KILL);
    try waitPhase(&client, .failed);
    if (client.pipe != null or client.requests.count() != 0 or client.restart_allowed)
        return error.UnboundedCrashRestart;
    std.debug.print("ZLS lifecycle PASS: Arabic didOpen/didChange/didSave/didClose; symbols {d} to {d}; cancellation; timeout; clean shutdown; one restart\n", .{ original, updated });
}

fn previewTiming(io: std.Io, name: []const u8, started: i96) void {
    if (options.preview_timings)
        std.debug.print("preview,{s},0,{d},0\n", .{ name, std.Io.Clock.awake.now(io).nanoseconds - started });
}

fn verifyDiagnostics(client: *Client, a: std.mem.Allocator, arabic: Client.Document) !void {
    const Capture = struct {
        path: []const u8,
        document: u64,
        nonempty: bool = false,
        cleared: bool = false,
        closed: bool = false,
        fn receive(raw: *anyopaque, event: Client.DiagnosticEvent) void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            switch (event) {
                .replace => |report| {
                    if (report.document != self.document or !std.mem.eql(u8, report.path, self.path)) return;
                    if (self.nonempty and report.entries.len == 0) self.cleared = true;
                    for (report.entries) |entry| {
                        if (entry.severity == .err and entry.message.len != 0 and entry.line != null) self.nonempty = true;
                    }
                },
                .close => |id| if (id == self.document) {
                    self.closed = true;
                },
                .reset => {},
            }
        }
    };
    var capture: Capture = .{ .path = arabic.path, .document = arabic.id };
    client.diagnostic_sink = .{ .context = &capture, .receive = Capture.receive };
    defer client.diagnostic_sink = null;
    var document = arabic;
    document.version += 1;
    document.bytes = try std.mem.concat(a, u8, &.{ arabic.bytes, "\npub const broken = ;\n" });
    try client.sync(document);
    var until = std.Io.Clock.awake.now(client.io).nanoseconds + 5 * std.time.ns_per_s;
    while (!capture.nonempty and std.Io.Clock.awake.now(client.io).nanoseconds < until) {
        client.tick();
        try std.Io.sleep(client.io, .fromMilliseconds(5), .awake);
    }
    if (!capture.nonempty) return error.MissingArabicDiagnostics;
    document.version += 1;
    document.bytes = arabic.bytes;
    try client.sync(document);
    until = std.Io.Clock.awake.now(client.io).nanoseconds + 5 * std.time.ns_per_s;
    while (!capture.cleared and std.Io.Clock.awake.now(client.io).nanoseconds < until) {
        client.tick();
        try std.Io.sleep(client.io, .fromMilliseconds(5), .awake);
    }
    if (!capture.cleared) return error.ArabicDiagnosticsNotCleared;
    try client.endSync(&.{2});
    if (!capture.closed) return error.ArabicDiagnosticOwnerStillActive;
    std.debug.print("ZLS diagnostics PASS: unsaved Arabic syntax error, correction, and owner cleanup\n", .{});
}

fn waitForProbeDeadline(client: *Client, document: Client.Document) !void {
    const pid = client.pipe.?.child.id.?;
    try std.posix.kill(pid, .STOP);
    defer if (client.pipe) |pipe| {
        if (pipe.child.id == pid) std.posix.kill(pid, .CONT) catch {};
    };
    try client.query(.{ .feature = .document_symbols, .document = document });
    const until = std.Io.Clock.awake.now(client.io).nanoseconds + 7 * std.time.ns_per_s;
    while (std.Io.Clock.awake.now(client.io).nanoseconds < until) {
        client.tick();
        if (client.outcome == .timed_out and client.requests.count() == 0) return;
        if (client.phase != .ready) return client.failure orelse error.UnexpectedServerStateDuringTimeout;
        try std.Io.sleep(client.io, .fromMilliseconds(5), .awake);
    }
    return error.LanguageRequestDidNotTimeOut;
}

fn waitPhase(client: *Client, target: Client.Phase) !void {
    const until = std.Io.Clock.awake.now(client.io).nanoseconds + 10 * std.time.ns_per_s;
    while (std.Io.Clock.awake.now(client.io).nanoseconds < until) {
        client.tick();
        if (client.phase == target) return;
        if (client.failure) |err| if (client.phase == .failed) return err;
        try std.Io.sleep(client.io, .fromMilliseconds(5), .awake);
    }
    return error.FixtureDeadlineExceeded;
}

fn waitSymbols(client: *Client) !usize {
    const result = try waitResult(client);
    return switch (result) {
        .items => |items| items.entries.len,
        else => error.MissingSymbolResult,
    };
}

fn waitResult(client: *Client) !Client.Result {
    const until = std.Io.Clock.awake.now(client.io).nanoseconds + (Client.workspace_query_seconds + 3) * std.time.ns_per_s;
    while (std.Io.Clock.awake.now(client.io).nanoseconds < until) {
        client.tick();
        if (client.phase == .failed or client.phase == .restart_wait) return client.failure orelse error.SymbolRequestLost;
        switch (client.outcome) {
            .pending => {},
            .result => |result| return result,
            .invalid_response => return error.InvalidLanguageResult,
            .server_error => return error.LanguageRequestFailed,
            .timed_out => return error.LanguageRequestTimedOut,
            .cancelled => return error.LanguageRequestCancelled,
            .idle => return error.LanguageRequestLost,
        }
        try std.Io.sleep(client.io, .fromMilliseconds(5), .awake);
    }
    return error.FixtureDeadlineExceeded;
}

fn verifyFeatures(client: *Client, a: std.mem.Allocator, fixture: std.Io.Dir, root: []const u8, arabic: Client.Document) !void {
    const greeting_path = try std.fs.path.join(a, &.{ root, "src", "greeting.zig" });
    const greeting = try fixture.readFileAlloc(client.io, "src/greeting.zig", a, .limited(16384));
    var document: Client.Document = .{ .id = 2, .path = greeting_path, .version = 1, .saved = 1, .bytes = greeting };
    try client.sync(arabic);
    try client.sync(document);
    const message = std.mem.indexOf(u8, greeting, "arabic.message") orelse return error.MissingFixtureTarget;
    const caret = message + "arabic.".len + 1;
    const welcome = std.mem.indexOf(u8, greeting, "fn welcome") orelse return error.MissingFixtureTarget;
    try client.query(.{ .feature = .hover, .document = document, .caret = welcome + "fn w".len });
    try client.query(.{ .feature = .hover, .document = document, .caret = caret });
    const hover = try waitResult(client);
    if (hover != .hover or std.mem.indexOf(u8, hover.hover.text, "message") == null) return error.MissingArabicHover;
    if (client.counters.cancelled != 1 or client.requests.count() != 0) return error.SupersededHoverNotCancelled;

    try client.query(.{ .feature = .definition, .document = document, .caret = caret });
    const definition = try waitResult(client);
    if (definition != .items or definition.items.entries.len == 0) return error.MissingArabicDefinition;
    const target = definition.items.entries[0].location orelse return error.MissingArabicDefinition;
    if (!std.mem.eql(u8, target.path, arabic.path)) return error.WrongArabicDefinition;
    const at = try client.locationSpan(arabic.bytes, target);
    if (!std.mem.startsWith(u8, arabic.bytes[at.start..], "message")) return error.WrongArabicDefinitionRange;

    try client.query(.{ .feature = .references, .document = document, .caret = caret });
    const references = try waitResult(client);
    if (references != .items or references.items.entries.len < 2) return error.MissingArabicReferences;

    try client.query(.{ .feature = .completion, .document = document, .caret = message + "arabic.".len });
    const completions = try waitResult(client);
    if (completions != .items) return error.MissingArabicCompletion;
    for (completions.items.entries) |item| {
        if (std.mem.eql(u8, item.label, "message") and item.edits.len > 0) break;
    } else return error.MissingArabicCompletion;
    try client.query(.{ .feature = .completion, .document = document, .caret = message + "arabic.".len });
    client.observeDocument(document.id, document.path, document.version + 1);
    client.tick();
    if (client.outcome != .cancelled or client.requests.count() != 0) return error.StaleCompletionStillCurrent;

    try client.query(.{ .feature = .workspace_symbols, .symbol_query = "message" });
    const workspace_symbols = try waitResult(client);
    if (workspace_symbols != .items) return error.MissingWorkspaceSymbols;
    for (workspace_symbols.items.entries) |item| {
        if (std.mem.eql(u8, item.label, "message") and item.location != null and std.mem.eql(u8, item.location.?.path, arabic.path)) break;
    } else return error.MissingWorkspaceSymbols;
    try client.query(.{ .feature = .workspace_symbols, .symbol_query = "zigide_fixture_symbol_that_does_not_exist" });
    const empty = try waitResult(client);
    if (empty != .empty and (empty != .items or empty.items.entries.len != 0)) return error.ExpectedEmptyWorkspaceSymbols;

    document.bytes = "const arabic=@import(\"نص.zig\");\npub const message=arabic.message;\n";
    document.version = 2;
    try client.sync(document);
    try client.query(.{ .feature = .formatting, .document = document });
    const formatting = try waitResult(client);
    if (formatting != .formatting or formatting.formatting.len == 0) return error.MissingArabicFormatting;
    var rendered: std.ArrayList(u8) = .empty;
    var cursor: usize = 0;
    for (formatting.formatting) |edit| {
        try rendered.appendSlice(a, document.bytes[cursor..edit.start]);
        try rendered.appendSlice(a, edit.inserted);
        cursor = edit.end;
    }
    try rendered.appendSlice(a, document.bytes[cursor..]);
    if (!std.mem.eql(u8, rendered.items, "const arabic = @import(\"نص.zig\");\npub const message = arabic.message;\n")) return error.InvalidArabicFormatting;
    std.debug.print("ZLS features PASS: Arabic hover, definition, references, completion, formatting, and workspace symbols; superseded hover, stale completion, and empty results\n", .{});
}

fn verifySemanticHighlighting(client: *Client, a: std.mem.Allocator, fixture: std.Io.Dir, root: []const u8) !void {
    const path = try std.fs.path.join(a, &.{ root, "src", "semantic.zig" });
    const source =
        \\const std = @import("std");
        \\const Sample = struct { value: usize };
        \\pub fn @"تحية"(count: usize) !std.ArrayList(Sample) {
        \\    if (count == 0) return error.MissingField;
        \\    return .empty; // تعليق
        \\}
    ;
    try fixture.writeFile(client.io, .{ .sub_path = "src/semantic.zig", .data = source });
    var doc: Client.Document = .{ .id = 55, .path = path, .version = 1, .saved = 1, .bytes = source };
    try client.sync(doc);
    client.decorateDocument(doc.id, doc.version);
    const reference = std.mem.indexOf(u8, doc.bytes, "ArrayList") orelse unreachable;
    try client.query(.{ .feature = .hover, .document = doc, .caret = reference });
    if (try waitResult(client) != .hover) return error.MissingSemanticFixtureHover;
    try expectSemanticRoles(client, doc);
    if (client.outcome != .result or client.outcome.result != .hover) return error.SemanticRequestDisplacedHover;

    doc.version += 1;
    doc.bytes = "// إضافة 😀\n" ++ source;
    try client.sync(doc);
    if (client.semanticHighlights(doc.id, doc.version - 1) != null or client.semanticHighlights(doc.id, doc.version) != null)
        return error.StaleSemanticHighlight;
    client.decorateDocument(doc.id, doc.version);
    try expectSemanticRoles(client, doc);
    client.decorateDocument(null, 0);
    if (client.semanticHighlights(doc.id, doc.version) != null) return error.ClosedSemanticHighlight;
    std.debug.print("ZLS semantic highlighting PASS: resolved types, parameters and errors, Arabic source, fresh revision and independent hover\n", .{});
}

fn expectSemanticRoles(client: *Client, doc: Client.Document) !void {
    const spans = for (0..1000) |_| {
        client.tick();
        if (client.phase != .ready) return client.failure orelse error.SemanticConnectionLost;
        if (client.semanticHighlights(doc.id, doc.version)) |result| break result;
        try std.Io.sleep(client.io, .fromMilliseconds(5), .awake);
    } else return error.SemanticHighlightDeadline;

    const expected = .{
        .{ "Sample", .type_name },
        .{ "ArrayList", .type_name },
        .{ "count", .parameter },
        .{ "MissingField", .type_name },
    };
    inline for (expected) |pair| {
        const found = for (spans) |span| {
            if (span.kind == pair[1] and std.mem.eql(u8, doc.bytes[span.start..span.end], pair[0])) break true;
        } else false;
        if (!found) {
            std.debug.print("ZLS did not classify {s} as {s}\n", .{ pair[0], @tagName(pair[1]) });
            return error.MissingSemanticRole;
        }
    }
}

fn verifyInlayHints(client: *Client, a: std.mem.Allocator, fixture: std.Io.Dir, root: []const u8) !void {
    try fixture.createDir(client.io, "tools", .default_dir);
    const comparison = "tools/production_text_summary.zig";
    const working = std.Io.Dir.cwd();
    const bytes = try working.readFileAlloc(client.io, comparison, a, .limited(16384));
    const workloads = try working.readFileAlloc(client.io, "tools/text_workloads.zig", a, .limited(16384));
    try fixture.writeFile(client.io, .{ .sub_path = comparison, .data = bytes });
    try fixture.writeFile(client.io, .{ .sub_path = "tools/text_workloads.zig", .data = workloads });
    const path = try std.fs.path.join(a, &.{ root, comparison });
    const benchmark: Client.Document = .{ .id = 56, .path = path, .version = 1, .saved = 1, .bytes = bytes };
    try client.sync(benchmark);
    client.decorateDocument(benchmark.id, benchmark.version);
    if (client.inlayHints(benchmark.id, benchmark.version) != null) return error.InlayHintsNotOptIn;
    client.setInlayHints(true);
    try expectHint(client, benchmark, "const Sample", ": type");
    try expectHint(client, benchmark, "const check", ": bool");

    const arabic_path = try std.fs.path.join(a, &.{ root, "src", "تلميحات.zig" });
    const source =
        \\fn greet(first: []const u8, second: usize) void {
        \\    _ = first;
        \\    _ = second;
        \\}
        \\pub fn sample() void {
        \\    greet("أهلًا 😀", 42);
        \\}
    ;
    try fixture.writeFile(client.io, .{ .sub_path = "src/تلميحات.zig", .data = source });
    var arabic: Client.Document = .{ .id = 57, .path = arabic_path, .version = 1, .saved = 1, .bytes = source };
    try client.sync(arabic);
    client.decorateDocument(arabic.id, arabic.version);
    if (client.inlayHints(benchmark.id, benchmark.version) != null) return error.WrongDocumentInlayHints;
    try expectHint(client, arabic, "greet(\"أهلًا 😀\", ", "second:");
    arabic.version += 1;
    arabic.bytes = "// مراجعة\n" ++ source;
    try client.sync(arabic);
    if (client.inlayHints(arabic.id, arabic.version - 1) != null) return error.StaleInlayHints;
    client.decorateDocument(arabic.id, arabic.version);
    try expectHint(client, arabic, "greet(\"أهلًا 😀\", ", "second:");
    client.setInlayHints(false);
    if (client.inlayHints(arabic.id, arabic.version) != null) return error.InlayHintsStillVisible;
    std.debug.print("ZLS inlay hints PASS: benchmark type locations, Arabic argument offsets, active document, revision and opt-in setting\n", .{});
}

fn expectHint(client: *Client, doc: Client.Document, prefix: []const u8, label: []const u8) !void {
    const hints = for (0..1000) |_| {
        client.tick();
        if (client.phase != .ready) return client.failure orelse error.HintConnectionLost;
        if (client.inlayHints(doc.id, doc.version)) |result| break result;
        try std.Io.sleep(client.io, .fromMilliseconds(5), .awake);
    } else return error.InlayHintDeadline;
    const offset = (std.mem.indexOf(u8, doc.bytes, prefix) orelse return error.MissingHintSource) + prefix.len;
    for (hints) |hint| if (hint.offset == offset and std.mem.eql(u8, std.mem.trim(u8, hint.label, " "), label)) return;
    std.debug.print("Missing inlay {s} at byte {d} in test fixture ({d} hints)\n", .{ label, offset, hints.len });
    return error.MissingInlayHint;
}
