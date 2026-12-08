const std = @import("std");

const ModuleSpec = struct {
    name: []const u8,
    root: []const u8,
    imports: []const []const u8 = &.{},
};

const product_modules = [_]ModuleSpec{
    .{ .name = "foundation", .root = "src/foundation/module.zig" },
    .{ .name = "text", .root = "src/text/module.zig", .imports = &.{"foundation"} },
    .{ .name = "workspace", .root = "src/workspace/module.zig", .imports = &.{ "foundation", "text" } },
    .{ .name = "commands", .root = "src/commands/module.zig", .imports = &.{"foundation"} },
    .{ .name = "ports", .root = "src/ports/module.zig", .imports = &.{ "foundation", "text", "workspace" } },
    .{ .name = "application", .root = "src/application/module.zig", .imports = &.{ "foundation", "workspace", "commands", "ports" } },
    .{ .name = "adapters", .root = "src/adapters/module.zig", .imports = &.{ "foundation", "ports" } },
    .{ .name = "ui", .root = "src/ui/module.zig", .imports = &.{ "application", "ports" } },
    .{ .name = "composition", .root = "src/composition/main.zig", .imports = &.{ "application", "adapters", "foundation", "ui" } },
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const extension_sdk = b.dependency("extension_sdk", .{ .target = target, .optimize = optimize });
    const example_command = b.dependency("extension_example_command", .{ .target = target, .optimize = optimize }).artifact("zigide-hello");
    const example_arabic = b.dependency("extension_example_arabic", .{ .target = target, .optimize = optimize }).artifact("zigide-arabic-diagnostics");

    var modules = std.StringHashMap(*std.Build.Module).init(b.allocator);
    for (product_modules) |spec| {
        const module = b.createModule(.{
            .root_source_file = b.path(spec.root),
            .target = target,
            .optimize = optimize,
        });
        modules.put(spec.name, module) catch @panic("OOM");
    }
    for (product_modules) |spec| {
        const module = modules.get(spec.name).?;
        for (spec.imports) |import_name| {
            module.addImport(import_name, modules.get(import_name).?);
        }
    }
    modules.get("adapters").?.addImport("extension_framing", extension_sdk.module("framing"));
    const project = b.addOptions();
    project.addOption([]const u8, "version", @import("build.zig.zon").version);
    const release_native = b.option(bool, "release-native", "Strip the native executable and omit the development smoke entry point") orelse false;
    project.addOption(bool, "release_native", release_native);
    const project_module = project.createModule();
    modules.get("composition").?.addImport("project", project_module);
    if (target.result.os.tag == .macos) {
        const adapters = modules.get("adapters").?;
        adapters.linkFramework("CoreServices", .{});
        adapters.linkFramework("CoreFoundation", .{});
    }

    const native_step = b.step("native-shell", "Build the macOS DVUI app (enable with -Dnative-shell)");
    const native_smoke = b.step("native-shell-smoke", "Run the offscreen native shell lifecycle smoke test");
    const native_benchmark = b.step("preview-native-benchmark", "Record native preview startup, rendering, and memory samples");
    const shaping_test = b.step("native-shaping-test", "Test macOS Arabic layout and rasterization");
    const terminal_test = b.step("native-terminal-test", "Test the macOS terminal emulator and pseudoterminal");
    const native_sdk = b.option([]const u8, "native-sdk", "macOS SDK path for a deployment-targeted native build");
    if (b.option(bool, "native-shell", "Enable the macOS DVUI build") orelse false) {
        if (target.result.os.tag != .macos or target.result.cpu.arch != .aarch64) @panic("The native shell targets macOS arm64");
        if (b.lazyDependency("dvui", .{
            .target = target,
            .optimize = optimize,
            .backend = .sdl3,
            .accesskit = .static,
            .freetype = false,
            .tvg = false,
            .@"tiny-file-dialogs" = false,
            .@"tree-sitter" = false,
        })) |dvui| {
            const vterm = b.lazyDependency("libvterm", .{}) orelse return;
            const terminal = b.createModule(.{ .root_source_file = b.path("src/adapters/macos_terminal.zig"), .target = target, .optimize = optimize, .link_libc = true });
            terminal.addIncludePath(vterm.path("include"));
            terminal.addIncludePath(b.path("src/adapters"));
            if (native_sdk) |sdk| terminal.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/include" }) });
            terminal.addCSourceFiles(.{
                .root = vterm.path("src"),
                .files = &.{ "encoding.c", "keyboard.c", "mouse.c", "parser.c", "pen.c", "screen.c", "state.c", "unicode.c", "vterm.c" },
                .flags = &.{"-std=c99"},
            });
            terminal.addCSourceFile(.{ .file = b.path("src/adapters/terminal_cells.c") });
            terminal_test.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = terminal })).step);
            const native = b.createModule(.{ .root_source_file = b.path("src/ui/macos/shell.zig"), .target = target, .optimize = optimize, .link_libc = true });
            native.addImport("ui", modules.get("ui").?);
            native.addImport("dvui", dvui.module("dvui_sdl3"));
            native.addImport("project", project_module);
            native.addCSourceFile(.{ .file = b.path("src/ui/macos/activation.m"), .flags = &.{ "-fobjc-arc", "-Wall", "-Wextra", "-Werror" } });
            native.linkFramework("Cocoa", .{});
            native.linkFramework("CoreText", .{});
            native.linkFramework("CoreGraphics", .{});
            if (native_sdk) |sdk| {
                native.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/lib" }) });
                native.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/include" }) });
                native.addSystemFrameworkPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "System/Library/Frameworks" }) });
            }
            native.linkSystemLibrary("objc", .{});
            const main = b.createModule(.{ .root_source_file = b.path("src/composition/native_main.zig"), .target = target, .optimize = optimize, .strip = if (release_native) true else null });
            for ([_][]const u8{ "application", "adapters", "foundation", "ui" }) |name| main.addImport(name, modules.get(name).?);
            main.addImport("native_shell", native);
            main.addImport("terminal", terminal);
            main.addImport("project", project_module);
            const exe = b.addExecutable(.{ .name = "zigide-native", .root_module = main });
            exe.headerpad_max_install_names = release_native;
            native_step.dependOn(&b.addInstallArtifact(exe, .{}).step);
            const run_smoke = b.addRunArtifact(exe);
            run_smoke.addArg("--smoke");
            native_smoke.dependOn(&run_smoke.step);
            const run_benchmark = b.addRunArtifact(exe);
            run_benchmark.addArg("--preview-benchmark");
            native_benchmark.dependOn(&run_benchmark.step);
            const shaping = b.createModule(.{ .root_source_file = b.path("src/ui/macos/shaping.zig"), .target = target, .optimize = optimize });
            shaping.addImport("dvui", dvui.module("dvui_sdl3"));
            shaping.addImport("ui", modules.get("ui").?);
            shaping.linkFramework("CoreText", .{});
            shaping.linkFramework("Cocoa", .{});
            shaping.linkFramework("CoreFoundation", .{});
            shaping.linkFramework("CoreGraphics", .{});
            shaping_test.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = shaping })).step);
        }
    } else {
        const disabled = b.addFail("Pass -Dnative-shell to enable the native shell build");
        native_step.dependOn(&disabled.step);
        native_smoke.dependOn(&disabled.step);
        native_benchmark.dependOn(&disabled.step);
        shaping_test.dependOn(&disabled.step);
        terminal_test.dependOn(&disabled.step);
    }

    const release_step = b.step("macos-release", "Build or verify a macOS arm64 preview archive and its integrity files");
    if (b.graph.host.result.os.tag == .macos and b.graph.host.result.cpu.arch == .aarch64) {
        const release_options = b.addOptions();
        const dvui = @import("build.zig.zon").dependencies.dvui;
        release_options.addOption([]const u8, "version", @import("build.zig.zon").version);
        release_options.addOption([]const u8, "zig_version", @import("build.zig.zon").minimum_zig_version);
        release_options.addOption([]const u8, "dvui_url", dvui.url);
        release_options.addOption([]const u8, "dvui_hash", dvui.hash);
        const vterm = @import("build.zig.zon").dependencies.libvterm;
        release_options.addOption([]const u8, "vterm_url", vterm.url);
        release_options.addOption([]const u8, "vterm_hash", vterm.hash);
        const release_tool = b.addExecutable(.{ .name = "zigide-macos-release", .root_module = b.createModule(.{
            .root_source_file = b.path("tools/macos_release.zig"),
            .target = b.graph.host,
            .optimize = .ReleaseSafe,
            .link_libc = true,
        }) });
        release_tool.root_module.addOptions("release_options", release_options);
        const run_release = b.addRunArtifact(release_tool);
        run_release.setCwd(b.path("."));
        run_release.addArg(b.graph.zig_exe);
        if (b.args) |args| run_release.addArgs(args);
        release_step.dependOn(&run_release.step);
    } else {
        release_step.dependOn(&b.addFail("The macOS release requires a macOS arm64 host").step);
    }

    const zigide = b.addExecutable(.{
        .name = "zigide",
        .root_module = modules.get("composition").?,
    });
    b.installArtifact(zigide);

    const run_zigide = b.addRunArtifact(zigide);
    if (b.args) |args| run_zigide.addArgs(args);
    const run_step = b.step("run", "Run the Zigide executable");
    run_step.dependOn(&run_zigide.step);

    const check_exe = b.addExecutable(.{
        .name = "zigide-check",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/check.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });

    const fmt_check = b.addFmt(.{
        .paths = &.{ "build.zig", "build.zig.zon", "src", "tests", "tools", "extensions", "spikes/ui-native/build.zig", "spikes/ui-native/build.zig.zon" },
        .check = true,
    });

    const run_check = b.addRunArtifact(check_exe);
    // The checker resolves repository paths relative to its working directory.
    run_check.setCwd(b.path("."));

    const check_tests = b.addTest(.{
        .root_module = check_exe.root_module,
    });
    const run_tests = b.addRunArtifact(check_tests);

    const unit_module = b.createModule(.{
        .root_source_file = b.path("tests/unit.zig"),
        .target = target,
        .optimize = optimize,
    });
    for (product_modules) |spec| {
        unit_module.addImport(spec.name, modules.get(spec.name).?);
    }
    const unit_tests = b.addTest(.{ .root_module = unit_module });
    const run_unit_tests = b.addRunArtifact(unit_tests);
    const run_shell_tests = b.addRunArtifact(b.addTest(.{ .root_module = modules.get("ui").? }));

    // Imported modules compile lazily; run their test roots explicitly so the
    // public-module smoke test cannot silently omit behavioral tests.
    const foundation_tests = b.addTest(.{ .root_module = modules.get("foundation").? });
    const run_foundation_tests = b.addRunArtifact(foundation_tests);
    const task_child = b.addExecutable(.{
        .name = "task-child",
        .root_module = b.createModule(.{ .root_source_file = b.path("tests/fixtures/task-process/child.zig"), .target = target, .optimize = optimize, .link_libc = true }),
    });
    const task_options = b.addOptions();
    const preview_service_timings = b.option(bool, "preview-service-timings", "Report daemon and Mac adapter timing samples") orelse false;
    task_options.addOptionPath("task_child", task_child.getEmittedBin());
    task_options.addOption(bool, "preview_timings", preview_service_timings);
    const adapter_test_module = b.createModule(.{ .root_source_file = b.path("src/adapters/module.zig"), .target = target, .optimize = optimize });
    adapter_test_module.addImport("foundation", modules.get("foundation").?);
    adapter_test_module.addImport("ports", modules.get("ports").?);
    adapter_test_module.addImport("extension_framing", extension_sdk.module("framing"));
    if (target.result.os.tag == .macos) {
        adapter_test_module.linkFramework("CoreServices", .{});
        adapter_test_module.linkFramework("CoreFoundation", .{});
    }
    adapter_test_module.addOptions("task_test_options", task_options);
    const adapter_tests = b.addTest(.{ .root_module = adapter_test_module });
    const run_adapter_tests = b.addRunArtifact(adapter_tests);

    const text_tests = b.addTest(.{ .root_module = modules.get("text").? });
    const run_text_tests = b.addRunArtifact(text_tests);

    const equivalence_module = b.createModule(.{ .root_source_file = b.path("tests/text_equivalence.zig"), .target = target, .optimize = optimize });
    equivalence_module.addImport("text", modules.get("text").?);
    const equivalence_tests = b.addTest(.{ .root_module = equivalence_module });
    const run_equivalence = b.addRunArtifact(equivalence_tests);
    const text_test_step = b.step("text-test", "Run text correctness, seeded differential tests and fuzz corpus replay");
    text_test_step.dependOn(&run_text_tests.step);
    text_test_step.dependOn(&run_equivalence.step);

    const history_module = b.createModule(.{ .root_source_file = b.path("tests/edit_history.zig"), .target = target, .optimize = optimize });
    history_module.addImport("text", modules.get("text").?);
    const history_tests = b.addTest(.{ .root_module = history_module });
    const history_test_step = b.step("history-test", "Run selection, transaction, undo/redo and seeded history tests");
    history_test_step.dependOn(&run_text_tests.step);
    history_test_step.dependOn(&b.addRunArtifact(history_tests).step);
    text_test_step.dependOn(history_test_step);

    const production_module = b.createModule(.{ .root_source_file = b.path("tests/production_text.zig"), .target = target, .optimize = optimize });
    production_module.addImport("text", modules.get("text").?);
    const production_tests = b.addTest(.{ .root_module = production_module });
    const run_production_tests = b.addRunArtifact(production_tests);
    const production_step = b.step("production-text-test", "Run production batch, snapshot, metadata and seeded oracle tests");
    production_step.dependOn(&run_text_tests.step);
    production_step.dependOn(&run_production_tests.step);
    text_test_step.dependOn(production_step);

    const workspace_tests = b.addTest(.{ .root_module = modules.get("workspace").? });
    const run_workspace_tests = b.addRunArtifact(workspace_tests);
    const workspace_test_step = b.step("workspace-test", "Run resource, document and workspace lifecycle tests");
    workspace_test_step.dependOn(&run_workspace_tests.step);
    workspace_test_step.dependOn(&run_adapter_tests.step);

    const command_tests = b.addTest(.{ .root_module = modules.get("commands").? });
    const run_command_tests = b.addRunArtifact(command_tests);

    const application_tests = b.addTest(.{ .root_module = modules.get("application").? });
    const run_application_tests = b.addRunArtifact(application_tests);
    const configuration_module = b.createModule(.{ .root_source_file = b.path("tests/configuration.zig"), .target = target, .optimize = optimize });
    for ([_][]const u8{ "application", "adapters", "commands", "foundation" }) |name| configuration_module.addImport(name, modules.get(name).?);
    const configuration_tests = b.addTest(.{ .root_module = configuration_module });
    const run_configuration_tests = b.addRunArtifact(configuration_tests);
    const configuration_step = b.step("configuration-test", "Run settings, keybindings, commands and safe persistence tests");
    configuration_step.dependOn(&run_application_tests.step);
    configuration_step.dependOn(&run_configuration_tests.step);

    const recovery_child_module = b.createModule(.{ .root_source_file = b.path("tests/fixtures/recovery_child.zig"), .target = target, .optimize = optimize });
    for ([_][]const u8{ "application", "adapters" }) |name| recovery_child_module.addImport(name, modules.get(name).?);
    const recovery_child = b.addExecutable(.{ .name = "recovery-child", .root_module = recovery_child_module });
    const recovery_options = b.addOptions();
    recovery_options.addOptionPath("recovery_child", recovery_child.getEmittedBin());
    const recovery_module = b.createModule(.{ .root_source_file = b.path("tests/recovery.zig"), .target = target, .optimize = optimize });
    for ([_][]const u8{ "application", "adapters", "foundation", "ports", "workspace" }) |name| recovery_module.addImport(name, modules.get(name).?);
    recovery_module.addOptions("build_options", recovery_options);
    const recovery_tests = b.addTest(.{ .root_module = recovery_module });
    const run_recovery_tests = b.addRunArtifact(recovery_tests);
    const recovery_step = b.step("recovery-test", "Run recovery format, cadence, divergence and process-crash fixtures");
    recovery_step.dependOn(&run_application_tests.step);
    recovery_step.dependOn(&run_recovery_tests.step);

    const protocol_child_module = b.createModule(.{ .root_source_file = b.path("tests/fixtures/protocol_child.zig"), .target = target, .optimize = optimize });
    protocol_child_module.addImport("adapters", modules.get("adapters").?);
    const protocol_child = b.addExecutable(.{ .name = "protocol-child", .root_module = protocol_child_module });
    const extension_probe = b.addExecutable(.{
        .name = "extension-discovery-probe",
        .root_module = b.createModule(.{ .root_source_file = b.path("tests/fixtures/extension_probe.zig"), .target = target, .optimize = optimize }),
    });
    const extension_worker_module = b.createModule(.{ .root_source_file = b.path("tests/fixtures/extension_worker.zig"), .target = target, .optimize = optimize });
    extension_worker_module.addImport("adapters", modules.get("adapters").?);
    extension_worker_module.addAnonymousImport("arabic_sample", .{ .root_source_file = b.path("tests/fixtures/zig-work-loop/src/نص.zig") });
    const extension_worker = b.addExecutable(.{ .name = "extension-worker", .root_module = extension_worker_module });
    const integration_options = b.addOptions();
    integration_options.addOptionPath("protocol_child", protocol_child.getEmittedBin());
    integration_options.addOptionPath("zigide_executable", zigide.getEmittedBin());
    integration_options.addOptionPath("extension_probe", extension_probe.getEmittedBin());
    integration_options.addOptionPath("extension_worker", extension_worker.getEmittedBin());
    integration_options.addOptionPath("extension_example_command", example_command.getEmittedBin());
    integration_options.addOptionPath("extension_example_arabic", example_arabic.getEmittedBin());
    const integration_module = b.createModule(.{
        .root_source_file = b.path("tests/integration.zig"),
        .target = target,
        .optimize = optimize,
    });
    integration_module.addImport("adapters", modules.get("adapters").?);
    integration_module.addOptions("build_options", integration_options);
    integration_module.addImport("application", modules.get("application").?);
    integration_module.addImport("foundation", modules.get("foundation").?);
    integration_module.addImport("commands", modules.get("commands").?);
    integration_module.addImport("ports", modules.get("ports").?);
    integration_module.addImport("workspace", modules.get("workspace").?);
    integration_module.addAnonymousImport("arabic_sample", .{ .root_source_file = b.path("tests/fixtures/zig-work-loop/src/نص.zig") });
    const integration_tests = b.addTest(.{ .root_module = integration_module });
    const run_integration_tests = b.addRunArtifact(integration_tests);
    run_integration_tests.setCwd(b.path("."));
    run_integration_tests.step.dependOn(&zigide.step);

    const extension_compatibility = b.createModule(.{
        .root_source_file = b.path("tests/extension_compatibility.zig"),
        .target = target,
        .optimize = optimize,
    });
    for ([_][]const u8{ "adapters", "application", "commands", "foundation", "ports" }) |name| {
        extension_compatibility.addImport(name, modules.get(name).?);
    }
    extension_compatibility.addOptions("build_options", integration_options);
    extension_compatibility.addAnonymousImport("arabic_sample", .{ .root_source_file = b.path("tests/fixtures/zig-work-loop/src/نص.zig") });
    extension_compatibility.addAnonymousImport("extension_fixtures", .{ .root_source_file = b.path("extensions/v1/fixtures.json") });
    extension_compatibility.addAnonymousImport("example_command_manifest", .{ .root_source_file = b.path("extensions/examples/command/zigide-extension.json") });
    extension_compatibility.addAnonymousImport("example_arabic_manifest", .{ .root_source_file = b.path("extensions/examples/arabic-diagnostics/zigide-extension.json") });
    const run_extension_live = b.addRunArtifact(b.addTest(.{ .name = "extension-v1.0-compatibility", .root_module = extension_compatibility }));
    run_extension_live.setCwd(b.path("."));
    const extension_compatibility_step = b.step("extension-compatibility-test", "Run v1.0 manifest, worker, resource-limit and cleanup fixtures");
    extension_compatibility_step.dependOn(&run_extension_live.step);

    const file_io_module = b.createModule(.{ .root_source_file = b.path("tests/safe_file_io.zig"), .target = target, .optimize = optimize });
    for ([_][]const u8{ "application", "adapters", "ports", "workspace" }) |name| file_io_module.addImport(name, modules.get(name).?);
    const file_io_tests = b.addTest(.{ .root_module = file_io_module });
    const run_file_io_tests = b.addRunArtifact(file_io_tests);
    run_file_io_tests.setCwd(b.path("."));
    b.step("safe-file-io-test", "Run bounded local file, conflict, atomic-save and fault-recovery fixtures").dependOn(&run_file_io_tests.step);

    const foundation_spec = for (product_modules) |spec| {
        if (std.mem.eql(u8, spec.name, "foundation")) break spec;
    } else unreachable;
    const forbidden_import_root = b.createModule(.{
        .root_source_file = b.path("tests/fixtures/forbidden_domain_ui_import.zig"),
        .target = target,
        .optimize = optimize,
    });
    for (foundation_spec.imports) |import_name| {
        forbidden_import_root.addImport(import_name, modules.get(import_name).?);
    }
    const forbidden_import = b.addTest(.{
        .name = "forbidden-import-fixture",
        .root_module = forbidden_import_root,
    });
    forbidden_import.expect_errors = .{ .contains = "error: no module named 'ui' available within module 'root'" };

    const mixed_ids_root = b.createModule(.{
        .root_source_file = b.path("tests/fixtures/mixed_foundation_ids.zig"),
        .target = target,
        .optimize = optimize,
    });
    mixed_ids_root.addImport("foundation", modules.get("foundation").?);
    const mixed_ids = b.addTest(.{
        .name = "mixed-foundation-ids-fixture",
        .root_module = mixed_ids_root,
    });
    mixed_ids.expect_errors = .{ .contains = "expected type 'ids.CorrelationId', found 'ids.OperationId'" };

    const unit_test_step = b.step("unit-test", "Run product unit tests");
    unit_test_step.dependOn(&run_unit_tests.step);
    unit_test_step.dependOn(&run_shell_tests.step);
    unit_test_step.dependOn(&mixed_ids.step);
    unit_test_step.dependOn(&run_foundation_tests.step);
    unit_test_step.dependOn(&run_adapter_tests.step);
    unit_test_step.dependOn(&run_command_tests.step);
    unit_test_step.dependOn(&run_application_tests.step);
    unit_test_step.dependOn(workspace_test_step);
    unit_test_step.dependOn(text_test_step);

    const integration_test_step = b.step("integration-test", "Run product integration tests");
    integration_test_step.dependOn(&run_integration_tests.step);
    integration_test_step.dependOn(&run_extension_live.step);
    integration_test_step.dependOn(&run_file_io_tests.step);
    integration_test_step.dependOn(&run_configuration_tests.step);
    integration_test_step.dependOn(&run_recovery_tests.step);

    const test_step = b.step("test", "Run repository, unit, integration, and module-boundary tests");
    const user_data_tests = b.addTest(.{
        .root_module = b.createModule(.{ .root_source_file = b.path("src/composition/user_data.zig"), .target = target, .optimize = optimize }),
    });
    test_step.dependOn(&b.addRunArtifact(user_data_tests).step);
    const toolchain = b.createModule(.{ .root_source_file = b.path("src/composition/toolchain.zig"), .target = target, .optimize = optimize });
    for ([_][]const u8{ "application", "adapters" }) |name| toolchain.addImport(name, modules.get(name).?);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = toolchain })).step);

    test_step.dependOn(&run_tests.step);
    test_step.dependOn(&run_file_io_tests.step);
    test_step.dependOn(&run_unit_tests.step);
    test_step.dependOn(&run_shell_tests.step);
    test_step.dependOn(&run_integration_tests.step);
    test_step.dependOn(&run_extension_live.step);
    test_step.dependOn(&forbidden_import.step);
    test_step.dependOn(&mixed_ids.step);
    test_step.dependOn(&run_foundation_tests.step);
    test_step.dependOn(&run_adapter_tests.step);
    test_step.dependOn(&run_command_tests.step);
    test_step.dependOn(configuration_step);
    test_step.dependOn(recovery_step);
    test_step.dependOn(workspace_test_step);
    test_step.dependOn(text_test_step);

    const check_step = b.step("check", "Run repository checks: unit tests, hygiene, Markdown links, trace ledger, zig fmt");
    check_step.dependOn(test_step);
    check_step.dependOn(&fmt_check.step);
    check_step.dependOn(&run_check.step);

    const editor_suite = b.createModule(.{ .root_source_file = b.path("tests/dependable_editor/suite.zig"), .target = target, .optimize = optimize });
    const editor_contract_tests = b.addTest(.{ .root_module = editor_suite });
    const editor_preflight_module = b.createModule(.{ .root_source_file = b.path("tools/dependable_editor.zig"), .target = target, .optimize = optimize });
    editor_preflight_module.addImport("editor_suite", editor_suite);
    editor_preflight_module.addAnonymousImport("journey_main", .{ .root_source_file = b.path("tests/dependable_editor/fixtures/main.zig") });
    editor_preflight_module.addAnonymousImport("journey_message", .{ .root_source_file = b.path("tests/dependable_editor/fixtures/message.zig") });
    const editor_preflight_tests = b.addTest(.{ .root_module = editor_preflight_module });
    const run_editor_preflight_tests = b.addRunArtifact(editor_preflight_tests);
    run_editor_preflight_tests.setCwd(b.path("."));
    const journey_fixture = b.addExecutable(.{ .name = "editing-journey-fixture", .root_module = b.createModule(.{ .root_source_file = b.path("tests/dependable_editor/fixtures/main.zig"), .target = target, .optimize = optimize }) });
    const editor_test_step = b.step("dependable-editor-test", "Validate exit contract, prerequisite parsing and maintained Zig project fixture (does not qualify the journey)");
    editor_test_step.dependOn(&b.addRunArtifact(editor_contract_tests).step);
    editor_test_step.dependOn(&run_editor_preflight_tests.step);
    editor_test_step.dependOn(&journey_fixture.step);
    test_step.dependOn(editor_test_step);
    const editor_preflight = b.addExecutable(.{ .name = "dependable-editor-preflight", .root_module = editor_preflight_module });
    const run_editor_preflight = b.addRunArtifact(editor_preflight);
    run_editor_preflight.setCwd(b.path("."));
    b.step("dependable-editor-preflight", "Report journey blockers to ignored JSON; exits 2 for blocked/unrun acceptance").dependOn(&run_editor_preflight.step);

    const spike_options = b.addOptions();
    spike_options.addOption([]const u8, "zls", b.option([]const u8, "zls", "Absolute path to ZLS 0.16.0 for the opt-in live fixture") orelse "zls");
    spike_options.addOption([]const u8, "zig", b.graph.zig_exe);
    spike_options.addOption(bool, "preview_timings", preview_service_timings);
    const spike_module = b.createModule(.{ .root_source_file = b.path("tools/zls_spike.zig"), .target = target, .optimize = optimize });
    spike_module.addImport("adapters", modules.get("adapters").?);
    spike_module.addImport("foundation", modules.get("foundation").?);
    spike_module.addOptions("spike_options", spike_options);
    const spike = b.addExecutable(.{ .name = "zls-spike", .root_module = spike_module });
    const run_spike = b.addRunArtifact(spike);
    run_spike.setCwd(b.path("."));
    b.step("zls-spike", "Validate initialize/shutdown against real ZLS 0.16.0 (requires -Dzls=/absolute/path)").dependOn(&run_spike.step);

    const arabic_options = b.addOptions();
    arabic_options.addOption(bool, "fail_build", false);
    const arabic_sample = b.createModule(.{
        .root_source_file = b.path("tests/fixtures/zig-work-loop/src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    arabic_sample.addOptions("fixture_options", arabic_options);
    const run_arabic = b.addRunArtifact(b.addExecutable(.{ .name = "extension-preflight-arabic", .root_module = arabic_sample }));
    run_arabic.expectStdOutEqual("أهلًا من Zig ١٢٣\n");
    const sdk_tests = b.step("extension-sdk-test", "Test the standalone Zig SDK and its framed transport");
    sdk_tests.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = extension_sdk.module("zigide_extension_sdk") })).step);
    sdk_tests.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = extension_sdk.module("framing") })).step);
    test_step.dependOn(sdk_tests);
    const extension_preflight = b.step("extension-preflight", "Check the extension SDK, live examples, and the Arabic Zig/ZLS regression baseline");
    extension_preflight.dependOn(extension_compatibility_step);
    extension_preflight.dependOn(&run_integration_tests.step);
    extension_preflight.dependOn(&run_spike.step);
    extension_preflight.dependOn(&run_arabic.step);

    const extension_spec = b.createModule(.{
        .root_source_file = b.path("tests/extension_minimum/protocol_spec.zig"),
        .target = target,
        .optimize = optimize,
    });
    extension_spec.addImport("adapters", modules.get("adapters").?);
    extension_spec.addImport("extension_sdk", extension_sdk.module("zigide_extension_sdk"));
    extension_spec.addAnonymousImport("extension_fixtures", .{ .root_source_file = b.path("extensions/v1/fixtures.json") });
    extension_spec.addAnonymousImport("extension_compatibility", .{ .root_source_file = b.path("extensions/v1/compatibility.json") });
    extension_spec.addAnonymousImport("extension_manifest_schema", .{ .root_source_file = b.path("extensions/v1/manifest.schema.json") });
    extension_spec.addAnonymousImport("extension_arabic_source", .{ .root_source_file = b.path("tests/fixtures/zig-work-loop/src/نص.zig") });
    const run_extension_spec = b.addRunArtifact(b.addTest(.{ .root_module = extension_spec }));
    b.step("extension-spec-test", "Check the published RPC, negotiation and Arabic protocol fixtures").dependOn(&run_extension_spec.step);
    extension_compatibility_step.dependOn(sdk_tests);
    extension_compatibility_step.dependOn(&run_extension_spec.step);
    test_step.dependOn(&run_extension_spec.step);

    const run_extension_fuzz = b.addRunArtifact(b.addTest(.{
        .name = "extension-v1.0-fuzz",
        .root_module = modules.get("application").?,
        .filters = &.{"ZIT-187"},
    }));
    const run_framing_fuzz = b.addRunArtifact(b.addTest(.{
        .name = "extension-shared-framing-fuzz",
        .root_module = integration_module,
        .filters = &.{ "coverage-guided framing and dispatch fuzz entry", "retained framing regressions under every chunk size" },
    }));
    const extension_fuzz_step = b.step("extension-fuzz-test", "Replay and fuzz the extension manifest, shared framing, and supervisor dispatch corpora");
    extension_fuzz_step.dependOn(&run_extension_fuzz.step);
    extension_fuzz_step.dependOn(&run_framing_fuzz.step);
    extension_compatibility_step.dependOn(extension_fuzz_step);

    const benchmark_module = b.createModule(.{ .root_source_file = b.path("tools/text_benchmark.zig"), .target = target, .optimize = optimize });
    benchmark_module.addImport("text", modules.get("text").?);
    const benchmark_tests = b.addTest(.{ .root_module = benchmark_module });
    const run_benchmark_tests = b.addRunArtifact(benchmark_tests);
    test_step.dependOn(&run_benchmark_tests.step);
    const text_benchmark = b.addExecutable(.{ .name = "text-benchmark", .root_module = benchmark_module });
    const run_benchmark = b.addRunArtifact(text_benchmark);
    run_benchmark.setCwd(b.path("."));
    if (b.args) |args| run_benchmark.addArgs(args);
    b.step("text-benchmark", "Measure storage candidates and retain raw CSV (use -Doptimize=ReleaseFast)").dependOn(&run_benchmark.step);
    const summary_module = b.createModule(.{ .root_source_file = b.path("tools/production_text_summary.zig"), .target = target, .optimize = optimize });
    const summary_tests = b.addTest(.{ .root_module = summary_module });
    test_step.dependOn(&b.addRunArtifact(summary_tests).step);
    const summary_exe = b.addExecutable(.{ .name = "production-text-summary", .root_module = summary_module });
    const run_summary = b.addRunArtifact(summary_exe);
    run_summary.setCwd(b.path("."));
    if (b.args) |args| run_summary.addArgs(args);
    b.step("production-text-summary", "Summarize raw text CSV using nearest-rank median and p95").dependOn(&run_summary.step);
    const run_production_benchmark = b.addRunArtifact(text_benchmark);
    run_production_benchmark.setCwd(b.path("."));
    run_production_benchmark.addArg("production");
    if (b.args) |args| run_production_benchmark.addArgs(args);
    b.step("production-text-benchmark", "Measure production text using approved spike workloads (use ReleaseFast)").dependOn(&run_production_benchmark.step);

    const ui_scenario = b.createModule(.{ .root_source_file = b.path("src/ui/spike/scenario.zig"), .target = target, .optimize = optimize });
    const ui_tests = b.addTest(.{ .root_module = ui_scenario });
    const run_ui_tests = b.addRunArtifact(ui_tests);
    test_step.dependOn(&run_ui_tests.step);
    b.step("ui-test", "Run toolkit-independent shared scenario and scoring tests").dependOn(&run_ui_tests.step);

    if (target.result.os.tag == .macos) {
        // The platform bridge is a separate opt-in spike, never a domain import.
        const bridge = b.addSystemCommand(&.{ "xcrun", "clang", "-fobjc-arc", "-O2", "-Wall", "-Wextra", "-Werror", "-c" });
        bridge.addFileArg(b.path("src/ui/spike/macos.m"));
        bridge.addArg("-o");
        const object = bridge.addOutputFileArg("ui-spike.o");
        const ui_module = b.createModule(.{ .root_source_file = b.path("tools/ui_spike.zig"), .target = target, .optimize = optimize, .link_libc = true });
        ui_module.addImport("ui_scenario", ui_scenario);
        ui_module.addObjectFile(object);
        ui_module.linkFramework("AppKit", .{});
        ui_module.linkFramework("WebKit", .{});
        const ui_spike = b.addExecutable(.{ .name = "ui-spike", .root_module = ui_module });
        const install_ui = b.addInstallArtifact(ui_spike, .{});
        b.step("ui-spike", "Build the AppKit/WKWebView spike executable (bundle with tools/ui_spike.py)").dependOn(&install_ui.step);
    }

    const hooks_cmd = b.addSystemCommand(&.{ "git", "config", "core.hooksPath", ".githooks" });
    const hooks_step = b.step("hooks", "Point git at .githooks so pre-commit runs the repository checks");
    hooks_step.dependOn(&hooks_cmd.step);
}
