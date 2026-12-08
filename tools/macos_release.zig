const std = @import("std");
const options = @import("release_options");
const Io = std.Io;
const cwd = Io.Dir.cwd();
const allocPrint = std.fmt.allocPrint;
const join = std.fs.path.join;
const eql = std.mem.eql;

const app = "Zigide.app";
const contents = app ++ "/Contents/";
const exe = contents ++ "MacOS/zigide-native";
const sdl = contents ++ "Frameworks/libSDL3.0.dylib";
const plist = contents ++ "Info.plist";
const resources = contents ++ "Resources/";
const archive_name = "Zigide-" ++ options.version ++ "-macos-arm64.zip";
const bundle_sums = "BUNDLE-SHA256SUMS";
const archive_sums = "SHA256SUMS";
const build_info = "BUILD-INFO.txt";
const staple = contents ++ "CodeResources";
const developer_id_requirement = "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists";

const Signing = enum {
    ad_hoc,
    developer_id,
    notarized,

    fn metadata(self: Signing) []const u8 {
        return switch (self) {
            .ad_hoc => "signing=ad-hoc\nnotarization=unverified\n",
            .developer_id => "signing=developer-id\nnotarization=unverified\n",
            .notarized => "signing=developer-id\nnotarization=stapled\n",
        };
    }

    fn fromInfo(info: []const u8) !Signing {
        inline for (std.enums.values(Signing)) |state|
            if (std.mem.endsWith(u8, info, comptime "\n" ++ state.metadata())) return state;
        return error.InvalidSigningMetadata;
    }
};
const minimum_macos = "14.0";
const default_output = "zig-out/macos-release";
const max_release_file = 64 * 1024 * 1024;

const sdl_name = "SDL3-3.4.14.tar.gz";
const sdl_url = "https://github.com/libsdl-org/SDL/releases/download/release-3.4.14/" ++ sdl_name;
const sdl_sha = "30d4aa2b3037718142b32dffd4e72f917ebb6cc5227150e7bb9c45efb2153aeb";
const accesskit_url = "https://github.com/AccessKit/accesskit-c/releases/download/0.23.0/accesskit-c-0.23.0.zip";
const accesskit_hash = "N-V-__8AAEFGZhErLHq9UH3Pw21WPLBLfjYaqLIboPjbQHTB";
const dvui_notices = [_][]const u8{
    "LICENSE",
    "src/fonts/Aleo/OFL.txt",
    "src/fonts/OpenDyslexic/OFL.txt",
    "src/fonts/OpenDyslexic/OFL-FAQ.txt",
    "src/fonts/PS_Interceptor/OFL.txt",
    "src/fonts/Pixelify_Sans/OFL.txt",
    "src/fonts/bitstream-vera/COPYRIGHT.TXT",
    "src/fonts/hack/LICENSE",
};
const accesskit_notices = [_][]const u8{ "LICENSE-APACHE", "LICENSE-MIT", "LICENSE.chromium" };
const icon_sizes = [_]u16{ 16, 32, 128, 256, 512 };
extern "c" fn renamex_np(old: [*:0]const u8, new: [*:0]const u8, flags: c_uint) c_int;

const Context = struct {
    io: Io,
    a: std.mem.Allocator,
    zig: []const u8,
    env: std.process.Environ.Map,

    fn run(ctx: Context, args: []const []const u8, directory: std.process.Child.Cwd) ![]const u8 {
        const result = try std.process.run(ctx.a, ctx.io, .{
            .argv = args,
            .cwd = directory,
            .environ_map = &ctx.env,
            .stdout_limit = .limited(2 * 1024 * 1024),
            .stderr_limit = .limited(2 * 1024 * 1024),
        });
        if (result.term != .exited or result.term.exited != 0) {
            std.log.err("{s} failed ({any})\n{s}{s}", .{ args[0], result.term, result.stdout, result.stderr });
            return error.ReleaseCommandFailed;
        }
        return std.mem.trim(u8, result.stdout, " \r\n\t");
    }

    fn command(ctx: Context, args: []const []const u8) !void {
        _ = try ctx.run(args, .inherit);
    }

    fn copy(ctx: Context, from: []const u8, to: []const u8, mode: std.posix.mode_t) !void {
        try cwd.copyFile(from, cwd, to, ctx.io, .{ .permissions = .fromMode(mode), .make_path = true, .replace = false });
    }
};

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    var ctx: Context = .{ .a = a, .io = init.io, .zig = args[1], .env = try init.environ_map.clone(a) };
    try ctx.env.put("TZ", "UTC");
    try ctx.env.put("LC_ALL", "C");
    const root = try std.process.currentPathAlloc(init.io, a);
    if (args.len >= 3 and eql(u8, args[2], "verify")) {
        if (args.len != 4) return error.ExpectedReleaseDirectory;
        _ = try verify(ctx, try std.fs.path.resolve(a, &.{ root, args[3] }));
    } else if (args.len == 5 and eql(u8, args[2], "sign")) {
        try signRelease(ctx, try std.fs.path.resolve(a, &.{ root, args[3] }), try std.fs.path.resolve(a, &.{ root, args[4] }));
    } else if (args.len == 2 or args.len == 3) {
        const out = try std.fs.path.resolve(a, &.{ root, if (args.len == 3) args[2] else default_output });
        try buildRelease(ctx, root, out);
    } else {
        std.log.err("usage: zig build macos-release -- [output-directory | verify output-directory | sign input-directory output-directory]", .{});
        return error.InvalidReleaseArguments;
    }
}

fn buildRelease(ctx: Context, root: []const u8, output: []const u8) !void {
    if (!eql(u8, try ctx.run(&.{ ctx.zig, "version" }, .inherit), options.zig_version)) return error.UnpinnedZigVersion;
    try requireNewOutput(ctx, output);
    const output_parent = std.fs.path.dirname(output) orelse return error.InvalidOutputDirectory;
    const work_parent = try join(ctx.a, &.{ root, ".zig-cache" });
    const work = try createTemporary(ctx, work_parent);
    defer cwd.deleteTree(ctx.io, work) catch {};
    const staging = try createTemporary(ctx, output_parent);
    defer cwd.deleteTree(ctx.io, staging) catch {};
    const downloads = try join(ctx.a, &.{ work, "downloads" });
    const packages = try join(ctx.a, &.{ work, "packages" });
    try cwd.createDirPath(ctx.io, downloads);
    try cwd.createDirPath(ctx.io, packages);

    std.debug.print("Preparing pinned DVUI, AccessKit and SDL3 inputs\n", .{});
    try fetchPackage(ctx, packages, try join(ctx.a, &.{ downloads, "dvui.tar.gz" }), options.dvui_url, options.dvui_hash);
    try fetchPackage(ctx, packages, try join(ctx.a, &.{ downloads, "accesskit.zip" }), accesskit_url, accesskit_hash);
    try fetchPackage(ctx, packages, try join(ctx.a, &.{ downloads, "libvterm.tar.gz" }), options.vterm_url, options.vterm_hash);
    const sdk = try ctx.run(&.{ "/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-path" }, .inherit);
    const sdl_source = try prepareSdl(ctx, work, downloads, sdk);
    const prefix = try join(ctx.a, &.{ work, "zig-prefix" });
    var build_ctx = ctx;
    build_ctx.env = try ctx.env.clone(ctx.a);
    try build_ctx.env.put("PKG_CONFIG_LIBDIR", try join(ctx.a, &.{ work, "sdl-install/lib/pkgconfig" }));
    _ = build_ctx.env.swapRemove("PKG_CONFIG_PATH");
    _ = build_ctx.env.swapRemove("PKG_CONFIG_SYSROOT_DIR");
    const zig_cache = try join(ctx.a, &.{ work, "zig-cache" });
    std.debug.print("Building the macOS arm64 native application\n", .{});
    try build_ctx.command(&.{
        ctx.zig,                                    "build",                                           "native-shell",
        "-Dnative-shell",                           "-Drelease-native",                                "-Doptimize=ReleaseSafe",
        "-Dtarget=aarch64-macos." ++ minimum_macos, try allocPrint(ctx.a, "-Dnative-sdk={s}", .{sdk}), "--system",
        packages,                                   "-fsys=sdl3",                                      "-fno-sys=accesskit",
        "--prefix",                                 prefix,                                            "--global-cache-dir",
        zig_cache,                                  "-j2",                                             "--summary",
        "all",
    });

    std.debug.print("Assembling, auditing and sealing the preview bundle\n", .{});
    try assemble(ctx, staging, work, packages, prefix, sdl_source);
    try buildInfo(ctx, staging);
    try packageRelease(ctx, staging, .ad_hoc);
    _ = try verify(ctx, staging);
    try publishDirectory(ctx.a, staging, output);
    std.debug.print("Release output: {s}\n", .{output});
}

fn requireNewOutput(ctx: Context, output: []const u8) !void {
    if (cwd.access(ctx.io, output, .{})) |_| {
        return error.OutputAlreadyExists;
    } else |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    }
}

fn signRelease(ctx: Context, input: []const u8, output: []const u8) !void {
    const identity = ctx.env.get("ZIGIDE_DEVELOPER_ID_SHA1") orelse return error.DeveloperIdIdentityRequired;
    try requireDeveloperId(ctx, identity);
    try requireNewOutput(ctx, output);
    const source = try verify(ctx, input);
    if (source.signing != .ad_hoc) return error.ExpectedAdHocInput;
    const output_parent = std.fs.path.dirname(output) orelse return error.InvalidOutputDirectory;
    const parent = try cwd.realPathFileAlloc(ctx.io, output_parent, ctx.a);
    const source_root = try cwd.realPathFileAlloc(ctx.io, input, ctx.a);
    if (eql(u8, parent, source_root) or
        (std.mem.startsWith(u8, parent, source_root) and parent[source_root.len] == '/'))
        return error.OutputInsideInput;
    const staging = try createTemporary(ctx, parent);
    defer cwd.deleteTree(ctx.io, staging) catch {};

    const source_bundle = try join(ctx.a, &.{ input, app });
    const bundle = try join(ctx.a, &.{ staging, app });
    try ctx.command(&.{ "/usr/bin/ditto", source_bundle, bundle });
    const copied = try bundlePaths(ctx, staging, .ad_hoc);
    if (!eql(u8, source.files, try inventory(ctx, staging, copied))) return error.BundleChecksumMismatch;
    const library = try join(ctx.a, &.{ staging, sdl });
    for ([_][]const u8{ library, bundle }) |path| {
        try ctx.command(&.{ "/usr/bin/codesign", "--force", "--sign", identity, "--timestamp", "--options", "runtime", path });
    }

    const signing: Signing = if (ctx.env.get("ZIGIDE_NOTARY_PROFILE")) |profile| accepted: {
        if (profile.len == 0) return error.EmptyNotaryProfile;
        try notarize(ctx, staging, bundle, profile);
        break :accepted .notarized;
    } else .developer_id;
    const prefix = source.info[0 .. source.info.len - Signing.ad_hoc.metadata().len];
    try write(ctx, staging, build_info, try std.mem.concat(ctx.a, u8, &.{ prefix, signing.metadata() }));
    try packageRelease(ctx, staging, signing);
    _ = try verify(ctx, staging);
    try publishDirectory(ctx.a, staging, output);
    std.debug.print("Release output: {s} ({s})\n", .{ output, @tagName(signing) });
}

fn requireDeveloperId(ctx: Context, identity: []const u8) !void {
    if (identity.len != 40) return error.InvalidDeveloperIdFingerprint;
    for (identity) |byte| if (!std.ascii.isHex(byte)) return error.InvalidDeveloperIdFingerprint;
    const identities = try ctx.run(&.{ "/usr/bin/security", "find-identity", "-v", "-p", "codesigning" }, .inherit);
    if (!isDeveloperId(identities, identity)) return error.DeveloperIdIdentityUnavailable;
}

fn isDeveloperId(identities: []const u8, identity: []const u8) bool {
    var lines = std.mem.splitScalar(u8, identities, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line, " \t");
        _ = fields.next() orelse continue;
        const fingerprint = fields.next() orelse continue;
        const name = std.mem.trimStart(u8, fields.rest(), " \t");
        if (std.ascii.eqlIgnoreCase(fingerprint, identity) and std.mem.startsWith(u8, name, "\"Developer ID Application: ")) return true;
    }
    return false;
}

fn notarize(ctx: Context, stage: []const u8, bundle: []const u8, profile: []const u8) !void {
    const submission = "notary-submission.zip";
    try createArchive(ctx, stage, submission, try bundlePaths(ctx, stage, .developer_id));
    const archive = try join(ctx.a, &.{ stage, submission });
    defer cwd.deleteFile(ctx.io, archive) catch {};
    const result = try ctx.run(&.{ "/usr/bin/xcrun", "notarytool", "submit", archive, "--keychain-profile", profile, "--wait", "--timeout", "10m", "--output-format", "json" }, .inherit);
    const Submission = struct { id: []const u8, status: []const u8 };
    const report = try std.json.parseFromSlice(Submission, ctx.a, result, .{ .ignore_unknown_fields = true });
    defer report.deinit();
    if (!eql(u8, report.value.status, "Accepted")) {
        std.log.err("Apple notarization did not accept submission {s} ({s})", .{ report.value.id, report.value.status });
        return error.NotarizationNotAccepted;
    }
    try ctx.command(&.{ "/usr/bin/xcrun", "stapler", "staple", bundle });
}

fn packageRelease(ctx: Context, stage: []const u8, signing: Signing) !void {
    const paths = try bundlePaths(ctx, stage, signing);
    try normalizeArchiveFiles(ctx, stage, paths);
    try createArchive(ctx, stage, archive_name, paths);
    try write(ctx, stage, bundle_sums, try inventory(ctx, stage, paths));
    try write(ctx, stage, archive_sums, try checksumLine(ctx, stage, archive_name));
}

fn createArchive(ctx: Context, stage: []const u8, name: []const u8, paths: []const []const u8) !void {
    const zip_path = try join(ctx.a, &.{ stage, name });
    var zip_args: std.ArrayList([]const u8) = .empty;
    try zip_args.appendSlice(ctx.a, &.{ "/usr/bin/zip", "-q", "-X", zip_path });
    try zip_args.appendSlice(ctx.a, paths);
    _ = try ctx.run(zip_args.items, .{ .path = stage });
}

fn publishDirectory(allocator: std.mem.Allocator, staging: []const u8, output: []const u8) !void {
    // Zig's non-replacing rename falls back to hard links on macOS. Use the
    // native non-replacing directory rename to publish the verified output.
    const source = try allocator.dupeZ(u8, staging);
    const destination = try allocator.dupeZ(u8, output);
    const rename_excl = 0x00000004;
    switch (std.posix.errno(renamex_np(source, destination, rename_excl))) {
        .SUCCESS => {},
        .EXIST => return error.OutputAlreadyExists,
        else => |err| return std.posix.unexpectedErrno(err),
    }
}

fn createTemporary(ctx: Context, parent: []const u8) ![]const u8 {
    try cwd.createDirPath(ctx.io, parent);
    var nonce: [12]u8 = undefined;
    ctx.io.random(&nonce);
    const name = try allocPrint(ctx.a, ".zigide-release-{s}", .{std.fmt.bytesToHex(nonce, .lower)});
    const path = try join(ctx.a, &.{ parent, name });
    try Io.Dir.createDirAbsolute(ctx.io, path, .fromMode(0o700));
    return path;
}

fn fetch(ctx: Context, url: []const u8, path: []const u8) !void {
    try ctx.command(&.{ "/usr/bin/curl", "--fail", "--silent", "--show-error", "--location", "--retry", "2", "--max-time", "120", "--output", path, url });
}

fn fetchPackage(ctx: Context, packages: []const u8, path: []const u8, url: []const u8, hash: []const u8) !void {
    try fetch(ctx, url, path);
    // Zig hashes the canonical file tree. The system package directory then
    // consumes the same canonical archive that Zig verified.
    const cache = try join(ctx.a, &.{ std.fs.path.dirname(path).?, "fetch-cache" });
    try cwd.createDirPath(ctx.io, try join(ctx.a, &.{ cache, "tmp" }));
    const actual = try ctx.run(&.{ ctx.zig, "fetch", "--global-cache-dir", cache, path }, .inherit);
    if (!eql(u8, actual, hash)) return error.NativePackageHashMismatch;
    const tar_name = try allocPrint(ctx.a, "{s}.tar.gz", .{hash});
    const tar = try join(ctx.a, &.{ cache, "p", tar_name });
    const dest = try join(ctx.a, &.{ packages, hash });
    try cwd.createDirPath(ctx.io, dest);
    try unpackTar(ctx, tar, dest);
}

fn unpackTar(ctx: Context, archive: []const u8, directory: []const u8) !void {
    // Only called on archives whose expected content hashes were verified.
    try ctx.command(&.{ "/usr/bin/tar", "-xf", archive, "--strip-components", "1", "-C", directory });
}

fn prepareSdl(ctx: Context, work: []const u8, downloads: []const u8, sdk: []const u8) ![]const u8 {
    const input = try join(ctx.a, &.{ downloads, sdl_name });
    try fetch(ctx, sdl_url, input);
    const digest = std.fmt.bytesToHex(try digestFile(ctx, input), .lower);
    if (!eql(u8, &digest, sdl_sha)) return error.SdlSourceHashMismatch;
    const source = try join(ctx.a, &.{ work, "sdl-source" });
    try cwd.createDirPath(ctx.io, source);
    try unpackTar(ctx, input, source);
    const build = try join(ctx.a, &.{ work, "sdl-build" });
    const install = try join(ctx.a, &.{ work, "sdl-install" });
    const clang = try ctx.run(&.{ "/usr/bin/xcrun", "--find", "clang" }, .inherit);
    try ctx.command(&.{
        "cmake",                                                   "-S",                                                            source,                                                   "-B",                                                                          build,
        try allocPrint(ctx.a, "-DCMAKE_C_COMPILER={s}", .{clang}), try allocPrint(ctx.a, "-DCMAKE_OBJC_COMPILER={s}", .{clang}),    try allocPrint(ctx.a, "-DCMAKE_OSX_SYSROOT={s}", .{sdk}), "-DCMAKE_BUILD_TYPE=Release",                                                  "-DCMAKE_OSX_ARCHITECTURES=arm64",
        "-DCMAKE_OSX_DEPLOYMENT_TARGET=" ++ minimum_macos,         try allocPrint(ctx.a, "-DCMAKE_INSTALL_PREFIX={s}", .{install}), "-DSDL_SHARED=ON",                                        "-DSDL_STATIC=OFF",                                                            "-DSDL_TESTS=OFF",
        "-DSDL_EXAMPLES=OFF",                                      "-DSDL_TEST_LIBRARY=OFF",                                        "-DSDL_RPATH=OFF",                                        try allocPrint(ctx.a, "-DCMAKE_C_FLAGS=-ffile-prefix-map={s}=SDL", .{source}), try allocPrint(ctx.a, "-DCMAKE_OBJC_FLAGS=-ffile-prefix-map={s}=SDL", .{source}),
    });
    try ctx.command(&.{ "cmake", "--build", build, "--parallel", "4" });
    try ctx.command(&.{ "cmake", "--install", build, "--prefix", install });
    return source;
}

fn assemble(ctx: Context, stage: []const u8, work: []const u8, packages: []const u8, prefix: []const u8, sdl_source: []const u8) !void {
    const exe_path = try join(ctx.a, &.{ stage, exe });
    const sdl_path = try join(ctx.a, &.{ stage, sdl });
    const plist_path = try join(ctx.a, &.{ stage, plist });
    try ctx.copy(try join(ctx.a, &.{ prefix, "bin/zigide-native" }), exe_path, 0o755);
    try ctx.copy(try join(ctx.a, &.{ work, "sdl-install/lib/libSDL3.0.dylib" }), sdl_path, 0o755);
    try ctx.copy("src/ui/macos/Info.plist", plist_path, 0o644);
    try ctx.copy("LICENSE", try join(ctx.a, &.{ stage, resources ++ "LICENSE" }), 0o644);
    try ctx.command(&.{ "/usr/bin/plutil", "-replace", "CFBundleShortVersionString", "-string", options.version, plist_path });
    try ctx.command(&.{ "/usr/bin/plutil", "-insert", "CFBundleIconFile", "-string", "Zigide.icns", plist_path });
    try ctx.command(&.{ "/usr/bin/plutil", "-lint", plist_path });
    try createIcon(ctx, stage, work);
    try copyNotices(ctx, stage, try join(ctx.a, &.{ packages, options.dvui_hash }), "DVUI", &dvui_notices);
    try copyNotices(ctx, stage, try join(ctx.a, &.{ packages, accesskit_hash }), "AccessKit", &accesskit_notices);
    try copyNotices(ctx, stage, try join(ctx.a, &.{ packages, options.vterm_hash }), "libvterm", &.{"LICENSE"});
    try copyNotices(ctx, stage, sdl_source, "SDL3", &.{"LICENSE.txt"});
    try copyNotices(ctx, stage, try zigDistribution(ctx), "Zig", &.{"LICENSE"});
    try relocate(ctx, exe_path, sdl_path);
    try ctx.command(&.{ "/usr/bin/strip", "-S", "-x", sdl_path });
    try normalizeAccessKitLocations(ctx, exe_path);
    try ctx.command(&.{ "/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none", sdl_path });
    try ctx.command(&.{ "/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none", try join(ctx.a, &.{ stage, app }) });
}

fn createIcon(ctx: Context, stage: []const u8, work: []const u8) !void {
    const iconset = try join(ctx.a, &.{ work, "Zigide.iconset" });
    try cwd.createDirPath(ctx.io, iconset);
    for (icon_sizes) |size| {
        for ([_]u16{ 1, 2 }) |scale| {
            const pixels = try allocPrint(ctx.a, "{d}", .{size * scale});
            const name = try allocPrint(ctx.a, "icon_{d}x{d}{s}.png", .{ size, size, if (scale == 2) "@2x" else "" });
            try ctx.command(&.{ "rsvg-convert", "-w", pixels, "-h", pixels, "-o", try join(ctx.a, &.{ iconset, name }), "src/ui/macos/Zigide.svg" });
        }
    }
    try ctx.command(&.{ "/usr/bin/iconutil", "-c", "icns", iconset, "-o", try join(ctx.a, &.{ stage, resources ++ "Zigide.icns" }) });
}

fn copyNotices(ctx: Context, stage: []const u8, source: []const u8, name: []const u8, files: []const []const u8) !void {
    for (files) |file| {
        const dest = try join(ctx.a, &.{ stage, resources ++ "ThirdPartyNotices", name, file });
        try ctx.copy(try join(ctx.a, &.{ source, file }), dest, 0o644);
    }
}

fn zigDistribution(ctx: Context) ![]const u8 {
    const binary = try cwd.realPathFileAlloc(ctx.io, ctx.zig, ctx.a);
    const directory = std.fs.path.dirname(binary) orelse return error.MissingZigLicense;
    // Official archives put zig next to LICENSE. Homebrew installs zig in bin/.
    const parent = std.fs.path.dirname(directory) orelse directory;
    for ([_][]const u8{ directory, parent }) |candidate| {
        const path = try join(ctx.a, &.{ candidate, "LICENSE" });
        cwd.access(ctx.io, path, .{}) catch |err| {
            if (err == error.FileNotFound) continue;
            return err;
        };
        return candidate;
    }
    return error.MissingZigLicense;
}

fn relocate(ctx: Context, exe_path: []const u8, sdl_path: []const u8) !void {
    const dependencies = try ctx.run(&.{ "/usr/bin/otool", "-L", exe_path }, .inherit);
    var lines = std.mem.splitScalar(u8, dependencies, '\n');
    _ = lines.next();
    const original = while (lines.next()) |line| {
        const name = loadName(line);
        if (std.mem.endsWith(u8, name, "libSDL3.0.dylib")) break name;
    } else return error.SdlLinkMissing;
    try ctx.command(&.{ "/usr/bin/install_name_tool", "-change", original, "@executable_path/../Frameworks/libSDL3.0.dylib", exe_path });
    try ctx.command(&.{ "/usr/bin/install_name_tool", "-id", "@rpath/libSDL3.0.dylib", sdl_path });
    for ([_][]const u8{ exe_path, sdl_path }) |path| {
        const commands = try ctx.run(&.{ "/usr/bin/otool", "-l", path }, .inherit);
        var load_commands = std.mem.splitSequence(u8, commands, "cmd LC_RPATH\n");
        _ = load_commands.next();
        while (load_commands.next()) |command| {
            const begin = (std.mem.indexOf(u8, command, "path ") orelse return error.InvalidRpath) + 5;
            const end = std.mem.indexOfPos(u8, command, begin, " (offset ") orelse return error.InvalidRpath;
            try ctx.command(&.{ "/usr/bin/install_name_tool", "-delete_rpath", command[begin..end], path });
        }
    }
}

fn loadName(line: []const u8) []const u8 {
    const end = std.mem.indexOf(u8, line, " (compatibility version ") orelse line.len;
    return std.mem.trim(u8, line[0..end], " \t");
}

fn normalizeAccessKitLocations(ctx: Context, path: []const u8) !void {
    // This pinned static library retains Cargo source locations in Rust's
    // panic metadata. Keep the relative diagnostic location and its byte
    // length, then let codesign seal the resulting Mach-O.
    const from = "/Users/runner/";
    const to = "accesskit-src/";
    comptime std.debug.assert(from.len == to.len);
    const bytes = try cwd.readFileAlloc(ctx.io, path, ctx.a, .limited(64 * 1024 * 1024));
    var changed = false;
    for ([_][]const u8{ from ++ ".cargo/registry/src/", from ++ "work/accesskit-c/", from ++ "work/rust/" }) |prefix| {
        var offset: usize = 0;
        while (std.mem.indexOfPos(u8, bytes, offset, prefix)) |start| {
            @memcpy(bytes[start .. start + from.len], to);
            offset = start + prefix.len;
            changed = true;
        }
    }
    if (changed) try cwd.writeFile(ctx.io, .{ .sub_path = path, .data = bytes });
}

fn auditBinary(ctx: Context, path: []const u8) !void {
    if (!eql(u8, try ctx.run(&.{ "/usr/bin/lipo", "-archs", path }, .inherit), "arm64")) return error.WrongBinaryArchitecture;
    const commands = try ctx.run(&.{ "/usr/bin/otool", "-l", path }, .inherit);
    if (std.mem.indexOf(u8, commands, "LC_RPATH") != null or std.mem.indexOf(u8, commands, "__DWARF") != null) return error.UnexpectedMachOLoadCommand;
    const dependencies = try ctx.run(&.{ "/usr/bin/otool", "-L", path }, .inherit);
    var lines = std.mem.splitScalar(u8, dependencies, '\n');
    _ = lines.next();
    while (lines.next()) |line| {
        const name = loadName(line);
        if (eql(u8, name, "@executable_path/../Frameworks/libSDL3.0.dylib") or eql(u8, name, "@rpath/libSDL3.0.dylib")) continue;
        if (!std.mem.startsWith(u8, name, "/System/Library/") and !std.mem.startsWith(u8, name, "/usr/lib/")) {
            std.log.err("{s} references an unexpected library path", .{std.fs.path.basename(path)});
            return error.ExternalLibraryDependency;
        }
    }
}

fn auditPayload(ctx: Context, path: []const u8, checkout: []const u8) !void {
    const bytes = try cwd.readFileAlloc(ctx.io, path, ctx.a, .limited(max_release_file));
    defer ctx.a.free(bytes);
    for ([_][]const u8{
        "/Users/",      "/home/runner/",         "/Volumes/",          "/private/tmp/",       "/private/var/folders/",
        "/tmp/zigide-", "/opt/homebrew/Cellar/", "/opt/homebrew/opt/", "/Applications/Xcode",
    }) |prefix| {
        if (std.mem.indexOf(u8, bytes, prefix) != null) {
            std.log.err("{s} contains a local path with prefix {s}", .{ std.fs.path.basename(path), prefix });
            return error.PayloadContainsLocalPath;
        }
    }
    if (std.mem.indexOf(u8, bytes, checkout) != null) {
        std.log.err("{s} contains the checkout path", .{std.fs.path.basename(path)});
        return error.PayloadContainsLocalPath;
    }
    inline for ([_][]const u8{ "-----BEGIN ", "-----BEGIN RSA ", "-----BEGIN OPENSSH ", "-----BEGIN EC ", "-----BEGIN ENCRYPTED ", "-----BEGIN DSA " }) |prefix| {
        if (std.mem.indexOf(u8, bytes, prefix ++ "PRIVATE KEY-----") != null) {
            std.log.err("{s} contains a private-key envelope", .{std.fs.path.basename(path)});
            return error.PayloadContainsPrivateKey;
        }
    }
}

fn bundlePaths(ctx: Context, root: []const u8, signing: Signing) ![][]const u8 {
    const dir = try cwd.openDir(ctx.io, root, .{});
    defer dir.close(ctx.io);
    var bundle = try dir.openDir(ctx.io, app, .{ .iterate = true, .follow_symlinks = false });
    defer bundle.close(ctx.io);
    var walk = try bundle.walk(ctx.a);
    defer walk.deinit();
    var paths: std.ArrayList([]const u8) = .empty;
    while (try walk.next(ctx.io)) |item| {
        if (item.kind == .directory) continue;
        if (item.kind != .file) return error.UnexpectedBundleEntry;
        try paths.append(ctx.a, try join(ctx.a, &.{ app, item.path }));
    }
    var expected: std.ArrayList([]const u8) = .empty;
    try expected.appendSlice(ctx.a, &.{ exe, sdl, plist, resources ++ "LICENSE", resources ++ "Zigide.icns", contents ++ "_CodeSignature/CodeResources" });
    if (signing == .notarized) try expected.append(ctx.a, staple);
    for ([_][]const u8{ "DVUI", "AccessKit", "libvterm", "SDL3", "Zig" }, [_][]const []const u8{ &dvui_notices, &accesskit_notices, &.{"LICENSE"}, &.{"LICENSE.txt"}, &.{"LICENSE"} }) |name, files| {
        for (files) |file| try expected.append(ctx.a, try join(ctx.a, &.{ resources ++ "ThirdPartyNotices", name, file }));
    }
    std.mem.sort([]const u8, paths.items, {}, lessThan);
    std.mem.sort([]const u8, expected.items, {}, lessThan);
    if (paths.items.len != expected.items.len) return error.UnexpectedBundleInventory;
    for (paths.items, expected.items) |actual, wanted| if (!eql(u8, actual, wanted)) return error.UnexpectedBundleInventory;
    return paths.items;
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn normalizeArchiveFiles(ctx: Context, stage: []const u8, paths: []const []const u8) !void {
    const epoch = Io.Timestamp.fromNanoseconds(946684800 * std.time.ns_per_s);
    for (paths) |path| {
        const file = try cwd.openFile(ctx.io, try join(ctx.a, &.{ stage, path }), .{});
        defer file.close(ctx.io);
        const mode: std.posix.mode_t = if (eql(u8, path, exe) or eql(u8, path, sdl)) 0o755 else 0o644;
        try file.setPermissions(ctx.io, .fromMode(mode));
        try file.setTimestamps(ctx.io, .{ .modify_timestamp = .{ .new = epoch } });
    }
}

fn digestFile(ctx: Context, path: []const u8) ![32]u8 {
    const file = try cwd.openFile(ctx.io, path, .{});
    defer file.close(ctx.io);
    var read_buffer: [4096]u8 = undefined;
    var digest_buffer: [16384]u8 = undefined;
    var reader = file.reader(ctx.io, &read_buffer);
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    while (true) {
        const n = try reader.interface.readSliceShort(&digest_buffer);
        hash.update(digest_buffer[0..n]);
        if (n < digest_buffer.len) return hash.finalResult();
    }
}

fn checksumLine(ctx: Context, root: []const u8, path: []const u8) ![]const u8 {
    const hex = std.fmt.bytesToHex(try digestFile(ctx, try join(ctx.a, &.{ root, path })), .lower);
    return allocPrint(ctx.a, "{s}  {s}\n", .{ hex, path });
}

fn inventory(ctx: Context, root: []const u8, paths: []const []const u8) ![]const u8 {
    var result: std.ArrayList(u8) = .empty;
    for (paths) |path| try result.appendSlice(ctx.a, try checksumLine(ctx, root, path));
    return result.items;
}

fn write(ctx: Context, root: []const u8, path: []const u8, bytes: []const u8) !void {
    try cwd.writeFile(ctx.io, .{ .sub_path = try join(ctx.a, &.{ root, path }), .data = bytes });
}

fn readBuildInfo(ctx: Context, root: []const u8) ![]const u8 {
    return cwd.readFileAlloc(ctx.io, try join(ctx.a, &.{ root, build_info }), ctx.a, .limited(4096));
}

const VerifiedRelease = struct { signing: Signing, info: []const u8, files: []const u8 };

fn verify(ctx: Context, root: []const u8) !VerifiedRelease {
    const expected_zip = try cwd.readFileAlloc(ctx.io, try join(ctx.a, &.{ root, archive_sums }), ctx.a, .limited(4096));
    if (!eql(u8, expected_zip, try checksumLine(ctx, root, archive_name))) return error.ArchiveChecksumMismatch;
    const bundle = try join(ctx.a, &.{ root, app });
    const checkout = try std.process.currentPathAlloc(ctx.io, ctx.a);
    try auditPayload(ctx, try join(ctx.a, &.{ root, build_info }), checkout);
    const build_metadata = try readBuildInfo(ctx, root);
    const signing = try Signing.fromInfo(build_metadata);
    const paths = try bundlePaths(ctx, root, signing);
    const expected_files = try cwd.readFileAlloc(ctx.io, try join(ctx.a, &.{ root, bundle_sums }), ctx.a, .limited(32768));
    if (!eql(u8, expected_files, try inventory(ctx, root, paths))) return error.BundleChecksumMismatch;
    const info = try join(ctx.a, &.{ root, plist });
    for ([_][]const u8{ "CFBundleIdentifier", "CFBundleExecutable", "CFBundleShortVersionString", "CFBundleDisplayName", "CFBundleIconFile", "LSMinimumSystemVersion" }, [_][]const u8{ "org.zigide.editor", "zigide-native", options.version, "Zigide", "Zigide.icns", minimum_macos }) |key, value| {
        if (!eql(u8, try ctx.run(&.{ "/usr/bin/plutil", "-extract", key, "raw", info }, .inherit), value)) return error.BundleMetadataMismatch;
    }
    for (paths) |path| try auditPayload(ctx, try join(ctx.a, &.{ root, path }), checkout);
    for ([_][]const u8{ bundle_sums, archive_sums }) |path| {
        try auditPayload(ctx, try join(ctx.a, &.{ root, path }), checkout);
    }
    try auditBinary(ctx, try join(ctx.a, &.{ root, exe }));
    try auditBinary(ctx, try join(ctx.a, &.{ root, sdl }));
    try verifyArchiveContents(ctx, root, checkout, paths);
    try ctx.command(&.{ "/usr/bin/unzip", "-tq", try join(ctx.a, &.{ root, archive_name }) });
    try ctx.command(&.{ "/usr/bin/codesign", "--verify", "--deep", "--strict", bundle });
    if (signing != .ad_hoc) {
        const library = try join(ctx.a, &.{ root, sdl });
        for ([_][]const u8{ library, bundle }) |path| {
            try ctx.command(&.{ "/usr/bin/codesign", "--verify", "--strict", "-R=" ++ developer_id_requirement, path });
        }
    }
    if (signing == .notarized) try ctx.command(&.{ "/usr/bin/xcrun", "stapler", "validate", bundle });
    std.debug.print("Verified preview archive contents, bundle inventory, local-data checks and {s} seal\n", .{@tagName(signing)});
    return .{ .signing = signing, .info = build_metadata, .files = expected_files };
}

fn verifyArchiveContents(ctx: Context, root: []const u8, checkout: []const u8, paths: []const []const u8) !void {
    const archive = try cwd.openFile(ctx.io, try join(ctx.a, &.{ root, archive_name }), .{});
    defer archive.close(ctx.io);
    var read_buffer: [8192]u8 = undefined;
    var reader = archive.reader(ctx.io, &read_buffer);
    var entries = try std.zip.Iterator.init(&reader);
    const check_root = try createTemporary(ctx, try join(ctx.a, &.{ checkout, ".zig-cache" }));
    defer cwd.deleteTree(ctx.io, check_root) catch {};
    var extracted = try cwd.openDir(ctx.io, check_root, .{});
    defer extracted.close(ctx.io);

    var filename: [std.fs.max_path_bytes]u8 = undefined;
    for (paths) |path| {
        const entry = try entries.next() orelse return error.ArchiveInventoryMismatch;
        if (entry.filename_len != path.len) return error.ArchiveInventoryMismatch;
        try reader.seekTo(entry.header_zip_offset);
        const header = try reader.interface.takeStruct(std.zip.CentralDirectoryFileHeader, .little);
        const mode = header.external_file_attributes >> 16;
        const expected_mode: u32 = if (eql(u8, path, exe) or eql(u8, path, sdl)) 0o100755 else 0o100644;
        if (header.version_made_by >> 8 != 3 or mode != expected_mode or header.flags.encrypted)
            return error.UnexpectedArchiveFileTypeOrMode;
        try reader.interface.readSliceAll(filename[0..path.len]);
        if (!eql(u8, filename[0..path.len], path)) return error.ArchiveInventoryMismatch;

        const installed_path = try join(ctx.a, &.{ root, path });
        const installed = try cwd.openFile(ctx.io, installed_path, .{});
        defer installed.close(ctx.io);
        const expected_size = (try installed.stat(ctx.io)).size;
        if (entry.uncompressed_size != expected_size or expected_size > max_release_file)
            return error.ArchiveMemberContentMismatch;
        try entry.extract(&reader, .{}, &filename, extracted);
        const extracted_path = try join(ctx.a, &.{ check_root, path });
        if (!eql(u8, &(try digestFile(ctx, installed_path)), &(try digestFile(ctx, extracted_path))))
            return error.ArchiveMemberContentMismatch;
    }
    if (try entries.next() != null) return error.ArchiveInventoryMismatch;
}

fn buildInfo(ctx: Context, stage: []const u8) !void {
    const revision = try ctx.run(&.{ "/usr/bin/git", "rev-parse", "HEAD" }, .inherit);
    const status = try ctx.run(&.{ "/usr/bin/git", "status", "--porcelain" }, .inherit);
    const os = try ctx.run(&.{ "/usr/bin/sw_vers", "-buildVersion" }, .inherit);
    const sdk = try ctx.run(&.{ "/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-version" }, .inherit);
    const xcode = try ctx.run(&.{ "/usr/bin/xcodebuild", "-version" }, .inherit);
    const cmake = try ctx.run(&.{ "cmake", "--version" }, .inherit);
    const renderer = try ctx.run(&.{ "rsvg-convert", "--version" }, .inherit);
    try write(ctx, stage, build_info, try allocPrint(
        ctx.a,
        "version={s}\nsource={s}\ncheckout={s}\ntarget=arm64-macos-{s}\nmacos_build={s}\nsdk={s}\nzig={s}\n{s}\n{s}\n{s}\nsdl3_source_sha256={s}\ndvui={s}\naccesskit={s}\n" ++ Signing.ad_hoc.metadata(),
        .{ options.version, revision, if (status.len == 0) "clean" else "modified", minimum_macos, os, sdk, options.zig_version, xcode, cmake[0 .. std.mem.indexOfScalar(u8, cmake, '\n') orelse cmake.len], renderer, sdl_sha, options.dvui_hash, accesskit_hash },
    ));
}
