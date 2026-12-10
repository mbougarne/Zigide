const std = @import("std");
const dvui = @import("dvui");
const theme = @import("theme.zig");
const CFamily = @import("ui").c_highlight.Dialect;
const isRustSource = @import("ui").rust_highlight.isSource;
const isGoSource = @import("ui").go_highlight.isSource;

pub const Icon = enum {
    explorer,
    search,
    extensions,
    book,
    plus,
    collapse,
    refresh,
    trash,
    problems,
    error_circle,
    info,
    output,
    close,
    document,
    plain_text,
    c_source,
    cpp_source,
    rust_source,
    go_source,
    package_manifest,
    dependency_lock,
    yaml,
    sql,
    folder,
    folder_open,
    zig,
    json,
    markdown,
    down,
    right,
    sidebar,
    panel,
    play,
    stop,
    inspector,
    function,
    shield,
    appearance,
    check,
    settings,
    hammer,
    maximize,
    restore,
    command,
    keyboard,
    shift,
    enter,
    format,
    save,
    filter,
    previous,
    next,
};

// Use the prototype's 24-unit artboard and 1.6-unit stroke at every size.
pub fn draw(rect: dvui.RectScale, icon: Icon, color: dvui.ColorOrGradient) void {
    const glyph = Glyph.init(rect, color) orelse return;
    switch (icon) {
        .explorer, .document, .plain_text => {
            glyph.fileOutline();
            if (icon != .document) {
                glyph.line(&.{ .{ 9, 13 }, .{ 15, 13 } });
                glyph.line(&.{ .{ 9, 17 }, .{ 13, 17 } });
            }
        },
        .c_source, .cpp_source => {
            const x: f32 = if (icon == .c_source) 0 else -3;
            glyph.line(&.{ .{ 16 + x, 7 }, .{ 13 + x, 5.5 }, .{ 9 + x, 5.5 }, .{ 6.5 + x, 8.5 }, .{ 6.5 + x, 15.5 }, .{ 9 + x, 18.5 }, .{ 13 + x, 18.5 }, .{ 16 + x, 17 } });
            if (icon == .cpp_source) for ([_]f32{ 15, 20.5 }) |center| {
                glyph.line(&.{ .{ center - 2, 12 }, .{ center + 2, 12 } });
                glyph.line(&.{ .{ center, 10 }, .{ center, 14 } });
            };
        },
        .rust_source => {
            glyph.line(&.{ .{ 7, 19 }, .{ 7, 5 }, .{ 14, 5 }, .{ 17, 7 }, .{ 17, 10 }, .{ 14, 12 }, .{ 7, 12 } });
            glyph.line(&.{ .{ 12, 12 }, .{ 18, 19 } });
        },
        .go_source => {
            glyph.line(&.{ .{ 11, 7 }, .{ 8, 5.5 }, .{ 5.5, 5.5 }, .{ 3, 8.5 }, .{ 3, 15.5 }, .{ 5.5, 18.5 }, .{ 8.5, 18.5 }, .{ 11, 16 }, .{ 11, 12 }, .{ 7, 12 } });
            glyph.roundedRect(14, 10, 7, 8.5, 2.5);
        },
        .package_manifest => {
            glyph.polygon(&.{ .{ 4, 7.5 }, .{ 12, 3.5 }, .{ 20, 7.5 }, .{ 20, 16.5 }, .{ 12, 20.5 }, .{ 4, 16.5 } }, false);
            glyph.line(&.{ .{ 4, 7.5 }, .{ 12, 11.5 }, .{ 20, 7.5 } });
            glyph.line(&.{ .{ 12, 11.5 }, .{ 12, 20.5 } });
        },
        .dependency_lock => {
            glyph.roundedRect(5, 10, 14, 10, 2);
            glyph.line(&.{ .{ 8, 10 }, .{ 8, 7 }, .{ 10, 4.5 }, .{ 14, 4.5 }, .{ 16, 7 }, .{ 16, 10 } });
            glyph.line(&.{ .{ 12, 13.5 }, .{ 12, 16.5 } });
        },
        .yaml => {
            glyph.line(&.{ .{ 5, 5 }, .{ 12, 12 }, .{ 19, 5 } });
            glyph.line(&.{ .{ 12, 12 }, .{ 12, 19 } });
        },
        .sql => {
            glyph.roundedRect(5, 4, 14, 16, 2);
            glyph.line(&.{ .{ 5, 8 }, .{ 9, 10 }, .{ 15, 10 }, .{ 19, 8 } });
            glyph.line(&.{ .{ 5, 13 }, .{ 9, 15 }, .{ 15, 15 }, .{ 19, 13 } });
        },
        .shift => glyph.line(&.{ .{ 3, 12 }, .{ 12, 3 }, .{ 21, 12 }, .{ 17, 12 }, .{ 17, 20 }, .{ 7, 20 }, .{ 7, 12 }, .{ 3, 12 } }),
        .enter => {
            glyph.line(&.{ .{ 19, 5 }, .{ 19, 15 }, .{ 5, 15 } });
            glyph.line(&.{ .{ 9, 11 }, .{ 5, 15 }, .{ 9, 19 } });
        },
        .keyboard => {
            glyph.roundedRect(3, 6, 18, 12, 2);
            for ([_]f32{ 7, 11, 15, 18 }) |x| glyph.line(&.{ .{ x, 10 }, .{ x + 1, 10 } });
            glyph.line(&.{ .{ 8, 14 }, .{ 16, 14 } });
        },
        .trash => {
            glyph.line(&.{ .{ 4, 6 }, .{ 20, 6 } });
            glyph.line(&.{ .{ 9, 6 }, .{ 9, 3 }, .{ 15, 3 }, .{ 15, 6 } });
            glyph.line(&.{ .{ 6, 6 }, .{ 7, 21 }, .{ 17, 21 }, .{ 18, 6 } });
            glyph.line(&.{ .{ 10, 10 }, .{ 10, 17 } });
            glyph.line(&.{ .{ 14, 10 }, .{ 14, 17 } });
        },
        .search => {
            glyph.circle(11, 11, 6.5);
            glyph.line(&.{ .{ 16, 16 }, .{ 20.5, 20.5 } });
        },
        .extensions => {
            glyph.roundedRect(3.5, 3.5, 7, 7, 1.5);
            glyph.roundedRect(13.5, 13.5, 7, 7, 1.5);
            glyph.roundedRect(3.5, 13.5, 7, 7, 1.5);
            glyph.line(&.{ .{ 17, 3.5 }, .{ 17, 10.5 } });
            glyph.line(&.{ .{ 13.5, 7 }, .{ 20.5, 7 } });
        },
        .book => {
            var path: dvui.Path.Builder = .init(dvui.currentWindow().lifo());
            defer path.deinit();
            path.addQuadBezier(glyph.at(.{ 4.5, 5.5 }), glyph.at(.{ 4.5, 3.5 }), glyph.at(.{ 6.5, 3.5 }));
            path.addPoint(glyph.at(.{ 19.5, 3.5 }));
            path.addPoint(glyph.at(.{ 19.5, 17.5 }));
            path.addQuadBezier(glyph.at(.{ 6.5, 17.5 }), glyph.at(.{ 4.5, 17.5 }), glyph.at(.{ 4.5, 19.5 }));
            glyph.stroke(path.build(), true);
            path.deinit();
            path = .init(dvui.currentWindow().lifo());
            path.addQuadBezier(glyph.at(.{ 4.5, 19.5 }), glyph.at(.{ 4.5, 21.5 }), glyph.at(.{ 6.5, 21.5 }));
            path.addPoint(glyph.at(.{ 19.5, 21.5 }));
            path.addPoint(glyph.at(.{ 19.5, 17.5 }));
            glyph.stroke(path.build(), false);
        },
        .plus => {
            glyph.line(&.{ .{ 12, 5 }, .{ 12, 19 } });
            glyph.line(&.{ .{ 5, 12 }, .{ 19, 12 } });
        },
        .collapse => {
            glyph.line(&.{ .{ 7, 9 }, .{ 12, 5 }, .{ 17, 9 } });
            glyph.line(&.{ .{ 7, 15 }, .{ 12, 19 }, .{ 17, 15 } });
        },
        .refresh => {
            var path: dvui.Path.Builder = .init(dvui.currentWindow().lifo());
            defer path.deinit();
            path.addArc(glyph.at(.{ 12, 12 }), 7.5 * glyph.scale, 5.5, 0, false);
            glyph.stroke(path.build(), false);
            glyph.line(&.{ .{ 19.5, 4.5 }, .{ 19.5, 8.5 }, .{ 15.5, 8.5 } });
        },
        .problems => {
            glyph.polygon(&.{ .{ 12, 3.5 }, .{ 21, 19.5 }, .{ 3, 19.5 } }, false);
            glyph.line(&.{ .{ 12, 9 }, .{ 12, 13 } });
            glyph.line(&.{ .{ 12, 16 }, .{ 12, 16.3 } });
        },
        .error_circle, .info => {
            glyph.circle(12, 12, 8.5);
            if (icon == .error_circle) {
                glyph.line(&.{ .{ 9, 9 }, .{ 15, 15 } });
                glyph.line(&.{ .{ 9, 15 }, .{ 15, 9 } });
            } else {
                glyph.line(&.{ .{ 12, 11 }, .{ 12, 16.5 } });
                glyph.line(&.{ .{ 12, 8 }, .{ 12, 8.3 } });
            }
        },
        .output => {
            glyph.line(&.{ .{ 5, 6.5 }, .{ 19, 6.5 } });
            glyph.line(&.{ .{ 5, 10.5 }, .{ 15, 10.5 } });
            glyph.line(&.{ .{ 5, 14.5 }, .{ 19, 14.5 } });
            glyph.line(&.{ .{ 5, 18.5 }, .{ 13, 18.5 } });
        },
        .close => {
            glyph.line(&.{ .{ 6.5, 6.5 }, .{ 17.5, 17.5 } });
            glyph.line(&.{ .{ 6.5, 17.5 }, .{ 17.5, 6.5 } });
        },
        .folder, .folder_open => glyph.folderOutline(icon == .folder_open),
        .zig => glyph.zigMark(),
        .json => {
            glyph.line(&.{ .{ 9, 4.5 }, .{ 6.5, 5.5 }, .{ 6.5, 9.5 }, .{ 4.5, 12 }, .{ 6.5, 14.5 }, .{ 6.5, 18.5 }, .{ 9, 19.5 } });
            glyph.line(&.{ .{ 15, 4.5 }, .{ 17.5, 5.5 }, .{ 17.5, 9.5 }, .{ 19.5, 12 }, .{ 17.5, 14.5 }, .{ 17.5, 18.5 }, .{ 15, 19.5 } });
        },
        .markdown => {
            glyph.roundedRect(2.5, 5.5, 19, 13, 2);
            glyph.line(&.{ .{ 6, 15 }, .{ 6, 9 }, .{ 8.5, 12 }, .{ 11, 9 }, .{ 11, 15 } });
            glyph.line(&.{ .{ 16, 9 }, .{ 16, 15 } });
            glyph.line(&.{ .{ 14, 13 }, .{ 16, 15 }, .{ 18, 13 } });
        },
        .down => glyph.line(&.{ .{ 6, 9.5 }, .{ 12, 15.5 }, .{ 18, 9.5 } }),
        .right => glyph.line(&.{ .{ 9.5, 6 }, .{ 15.5, 12 }, .{ 9.5, 18 } }),
        .sidebar, .panel, .inspector => {
            glyph.roundedRect(3, 4.5, 18, 15, 2);
            switch (icon) {
                .sidebar => glyph.line(&.{ .{ 9, 4.5 }, .{ 9, 19.5 } }),
                .panel => glyph.line(&.{ .{ 3, 14.5 }, .{ 21, 14.5 } }),
                .inspector => glyph.line(&.{ .{ 15, 4.5 }, .{ 15, 19.5 } }),
                else => unreachable,
            }
        },
        .play => glyph.polygon(&.{ .{ 8, 5.5 }, .{ 18, 12 }, .{ 8, 18.5 } }, true),
        .stop => glyph.roundedRect(6.5, 6.5, 11, 11, 1.5),
        .function => {
            glyph.line(&.{ .{ 19.5, 4.5 }, .{ 13.5, 4.5 }, .{ 9, 19.5 }, .{ 4.5, 19.5 } });
            glyph.line(&.{ .{ 7.5, 10.5 }, .{ 16.5, 10.5 } });
        },
        .shield => {
            glyph.polygon(&.{ .{ 12, 3.5 }, .{ 19, 6.5 }, .{ 19, 11.5 }, .{ 17, 17 }, .{ 12, 20.5 }, .{ 7, 17 }, .{ 5, 11.5 }, .{ 5, 6.5 } }, false);
            glyph.line(&.{ .{ 9, 12 }, .{ 11, 14 }, .{ 15, 10 } });
        },
        .appearance => {
            glyph.circle(12, 12, 4);
            for (0..8) |i| {
                const angle = @as(f32, @floatFromInt(i)) * 0.78539816;
                const x = @cos(angle);
                const y = @sin(angle);
                glyph.line(&.{ .{ 12 + 7.5 * x, 12 + 7.5 * y }, .{ 12 + 9.5 * x, 12 + 9.5 * y } });
            }
        },
        .check => glyph.line(&.{ .{ 5, 12.5 }, .{ 9.5, 17 }, .{ 19, 7.5 } }),
        .settings => {
            glyph.circle(12, 12, 3);
            glyph.circle(12, 12, 7);
            for (0..6) |i| {
                const angle = @as(f32, @floatFromInt(i)) * 1.04719755;
                const x = @sin(angle);
                const y = @cos(angle);
                glyph.line(&.{ .{ 12 + 7 * x, 12 + 7 * y }, .{ 12 + 9.2 * x, 12 + 9.2 * y } });
            }
        },
        .hammer => {
            glyph.line(&.{ .{ 13.5, 7.5 }, .{ 4.5, 16.5 }, .{ 4.5, 18.5 }, .{ 6.5, 20 }, .{ 16.5, 10.5 } });
            glyph.polygon(&.{ .{ 12, 6 }, .{ 15, 3 }, .{ 21, 9 }, .{ 18, 12 } }, false);
        },
        .maximize => {
            glyph.line(&.{ .{ 14, 4.5 }, .{ 19.5, 4.5 }, .{ 19.5, 10 } });
            glyph.line(&.{ .{ 10, 19.5 }, .{ 4.5, 19.5 }, .{ 4.5, 14 } });
            glyph.line(&.{ .{ 4.5, 19.5 }, .{ 10.5, 13.5 } });
            glyph.line(&.{ .{ 19.5, 4.5 }, .{ 13.5, 10.5 } });
        },
        .restore => {
            glyph.line(&.{ .{ 19.5, 4.5 }, .{ 13.5, 10.5 }, .{ 13.5, 5.5 } });
            glyph.line(&.{ .{ 13.5, 10.5 }, .{ 18.5, 10.5 } });
            glyph.line(&.{ .{ 4.5, 19.5 }, .{ 10.5, 13.5 }, .{ 10.5, 18.5 } });
            glyph.line(&.{ .{ 10.5, 13.5 }, .{ 5.5, 13.5 } });
        },
        .command => {
            glyph.circle(6.5, 6.5, 2.5);
            glyph.circle(17.5, 6.5, 2.5);
            glyph.circle(17.5, 17.5, 2.5);
            glyph.circle(6.5, 17.5, 2.5);
            glyph.roundedRect(9, 9, 6, 6, 0);
        },
        .format => {
            glyph.line(&.{ .{ 4, 6 }, .{ 20, 6 } });
            glyph.line(&.{ .{ 4, 10 }, .{ 14, 10 } });
            glyph.line(&.{ .{ 4, 14 }, .{ 20, 14 } });
            glyph.line(&.{ .{ 4, 18 }, .{ 14, 18 } });
        },
        .save => {
            glyph.polygon(&.{ .{ 4, 3.5 }, .{ 16.5, 3.5 }, .{ 20, 7 }, .{ 20, 20.5 }, .{ 4, 20.5 } }, false);
            glyph.line(&.{ .{ 8, 3.5 }, .{ 8, 8.5 }, .{ 15.5, 8.5 }, .{ 15.5, 3.5 } });
            glyph.line(&.{ .{ 7.5, 20.5 }, .{ 7.5, 14.5 }, .{ 16.5, 14.5 }, .{ 16.5, 20.5 } });
        },
        .filter => glyph.polygon(&.{ .{ 4, 5.5 }, .{ 20, 5.5 }, .{ 14, 13 }, .{ 14, 18 }, .{ 10, 19.5 }, .{ 10, 13 } }, false),
        .previous => {
            glyph.line(&.{ .{ 12, 19 }, .{ 12, 5 } });
            glyph.line(&.{ .{ 6, 11 }, .{ 12, 5 }, .{ 18, 11 } });
        },
        .next => {
            glyph.line(&.{ .{ 12, 5 }, .{ 12, 19 } });
            glyph.line(&.{ .{ 6, 13 }, .{ 12, 19 }, .{ 18, 13 } });
        },
    }
}

pub fn drawBrand(rect: dvui.RectScale, color: dvui.ColorOrGradient) void {
    var glyph = Glyph.init(rect, color) orelse return;
    glyph.stroke_width = 2.4;
    glyph.zigMark();
}

const FileKind = enum { zig, zon, c, cpp, rust, go, package_manifest, dependency_lock, json, markdown, yaml, sql, readme, test_file, build, settings, plain_text, text };

fn fileLanguage(path: []const u8) FileKind {
    const name = std.fs.path.basename(path);
    if (std.mem.eql(u8, name, "Cargo.toml") or std.mem.eql(u8, name, "go.mod") or std.mem.eql(u8, name, "go.work")) return .package_manifest;
    if (std.mem.eql(u8, name, "Cargo.lock") or std.mem.eql(u8, name, "go.sum") or std.mem.eql(u8, name, "go.work.sum")) return .dependency_lock;
    if (isRustSource(path)) return .rust;
    if (isGoSource(path)) return .go;
    if (CFamily.fromPath(path)) |dialect| return switch (dialect) {
        .c => .c,
        .cpp => .cpp,
    };
    const ext = std.fs.path.extension(path);
    if (std.ascii.eqlIgnoreCase(ext, ".zig")) return .zig;
    if (std.ascii.eqlIgnoreCase(ext, ".zon")) return .zon;
    if (std.ascii.eqlIgnoreCase(ext, ".json") or std.ascii.eqlIgnoreCase(ext, ".jsonc")) return .json;
    if (std.ascii.eqlIgnoreCase(ext, ".md") or std.ascii.eqlIgnoreCase(ext, ".markdown")) return .markdown;
    if (std.ascii.eqlIgnoreCase(ext, ".yaml") or std.ascii.eqlIgnoreCase(ext, ".yml")) return .yaml;
    if (std.ascii.eqlIgnoreCase(ext, ".sql")) return .sql;
    if (std.ascii.eqlIgnoreCase(ext, ".txt")) return .plain_text;
    return .text;
}

fn fileKind(path: []const u8) FileKind {
    const name = std.fs.path.basename(path);
    if (std.ascii.eqlIgnoreCase(name, "build.zig")) return .build;
    if (std.ascii.eqlIgnoreCase(name, ".zigide-settings.json")) return .settings;
    if (std.ascii.eqlIgnoreCase(std.mem.sliceTo(name, '.'), "README")) return .readme;
    const language = fileLanguage(path);
    if (language == .zig) {
        if (name.len >= 9) {
            const suffix = name[name.len - 9 ..];
            if (std.ascii.eqlIgnoreCase(suffix, "_test.zig") or std.ascii.eqlIgnoreCase(suffix, ".test.zig")) return .test_file;
        }
        var folders = std.mem.tokenizeScalar(u8, std.fs.path.dirname(path) orelse "", '/');
        while (folders.next()) |folder| {
            if (std.ascii.eqlIgnoreCase(folder, "test") or std.ascii.eqlIgnoreCase(folder, "tests")) return .test_file;
        }
    }
    return language;
}

fn badgeColor(light: u24, dark: u24, is_dark: bool) dvui.Color {
    const color = if (is_dark) dark else light;
    return .{ .r = @truncate(color >> 16), .g = @truncate(color >> 8), .b = @truncate(color), .a = 255 };
}

pub fn drawFile(rect: dvui.RectScale, path: []const u8, colorful: bool, dark: bool) void {
    const language = fileLanguage(path);
    const extra_icon: ?Icon = switch (language) {
        .c => .c_source,
        .cpp => .cpp_source,
        .rust => .rust_source,
        .go => .go_source,
        .package_manifest => .package_manifest,
        .dependency_lock => .dependency_lock,
        .plain_text => .plain_text,
        .yaml => .yaml,
        .sql => .sql,
        else => null,
    };
    if (extra_icon) |icon| {
        const color = if (colorful) switch (icon) {
            .c_source => badgeColor(0x326ca5, 0x7db3ee, dark),
            .cpp_source => badgeColor(0x7452ab, 0xb89ae9, dark),
            .rust_source => badgeColor(0xa34623, 0xfa9b73, dark),
            .go_source => badgeColor(0x237b97, 0x6ccbea, dark),
            .package_manifest => badgeColor(0x97601f, 0xe9b277, dark),
            .dependency_lock => badgeColor(0x696073, 0xb5a1c1, dark),
            .yaml => badgeColor(0x9e425e, 0xe78ca6, dark),
            .sql => badgeColor(0x26796e, 0x73c9b8, dark),
            else => theme.colors.muted,
        } else theme.colors.muted;
        return draw(rect, icon, .{ .color = color });
    }
    if (!colorful) {
        const icon: Icon = switch (language) {
            .zig, .zon => .zig,
            .json => .json,
            .markdown => .markdown,
            else => .document,
        };
        const color = switch (icon) {
            .zig => theme.colors.accent,
            .json => theme.colors.warning,
            .markdown => theme.colors.info,
            else => theme.colors.muted,
        };
        return draw(rect, icon, .{ .color = color });
    }

    const kind = fileKind(path);
    const color = switch (kind) {
        .zig => badgeColor(0xe08a12, 0xf5a937, dark),
        .zon => badgeColor(0xb7700b, 0xd9973a, dark),
        .json => badgeColor(0xb8900a, 0xe3c254, dark),
        .markdown, .readme => badgeColor(0x3b76d6, 0x78a8f0, dark),
        .test_file => badgeColor(0x23884a, 0x73c98f, dark),
        .build => badgeColor(0xd3591f, 0xf08a5a, dark),
        .settings => badgeColor(0x6b7484, 0xa3acbb, dark),
        .text => badgeColor(0x8a93a2, 0x8a93a2, dark),
        .c, .cpp, .rust, .go, .package_manifest, .dependency_lock, .yaml, .sql, .plain_text => unreachable,
    };
    var glyph = Glyph.init(rect, .{ .color = color }) orelse return;
    glyph.filledRect(3, 3, 18, 18, 4.5);
    glyph.color = .{ .color = badgeColor(0xffffff, 0x15181d, dark) };
    glyph.stroke_width = 2.2;
    switch (kind) {
        .zig => glyph.line(&.{ .{ 8, 8.5 }, .{ 16, 8.5 }, .{ 8, 15.5 }, .{ 16, 15.5 } }),
        .zon => glyph.polygon(&.{ .{ 8, 10.2 }, .{ 12, 8 }, .{ 16, 10.2 }, .{ 16, 14.3 }, .{ 12, 16.5 }, .{ 8, 14.3 } }, false),
        .json => {
            glyph.stroke_width = 1.8;
            for ([_]f32{ -1, 1 }) |side| {
                glyph.line(&.{
                    .{ 12 + side * 2, 7.8 },  .{ 12 + side * 3.8, 8.7 },  .{ 12 + side * 3.8, 10.6 },
                    .{ 12 + side * 5.1, 12 }, .{ 12 + side * 3.8, 13.4 }, .{ 12 + side * 3.8, 15.3 },
                    .{ 12 + side * 2, 16.2 },
                });
            }
        },
        .markdown => {
            glyph.stroke_width = 1.8;
            glyph.line(&.{ .{ 6.8, 15.5 }, .{ 6.8, 8.5 }, .{ 9.4, 11.7 }, .{ 12, 8.5 }, .{ 12, 15.5 } });
            glyph.line(&.{ .{ 16.2, 8.5 }, .{ 16.2, 15.5 } });
            glyph.line(&.{ .{ 14.1, 13.4 }, .{ 16.2, 15.5 }, .{ 18.3, 13.4 } });
        },
        .readme => {
            glyph.line(&.{ .{ 12, 11 }, .{ 12, 16.2 } });
            glyph.filledRect(10.9, 6.9, 2.2, 2.2, 1.1);
        },
        .test_file => glyph.line(&.{ .{ 7.8, 12.4 }, .{ 10.6, 15.2 }, .{ 16.2, 9.2 } }),
        .build => glyph.polygon(&.{ .{ 10, 7.8 }, .{ 16.6, 12 }, .{ 10, 16.2 } }, true),
        .settings => {
            glyph.stroke_width = 1.8;
            glyph.line(&.{ .{ 7.5, 9.5 }, .{ 16.5, 9.5 } });
            glyph.line(&.{ .{ 7.5, 14.5 }, .{ 16.5, 14.5 } });
            glyph.filledRect(8.2, 7.5, 4, 4, 2);
            glyph.filledRect(11.8, 12.5, 4, 4, 2);
        },
        .text => {
            glyph.line(&.{ .{ 8, 9.5 }, .{ 16, 9.5 } });
            glyph.line(&.{ .{ 8, 14.5 }, .{ 13, 14.5 } });
        },
        .c, .cpp, .rust, .go, .package_manifest, .dependency_lock, .yaml, .sql, .plain_text => unreachable,
    }
}

fn folderColor(name: []const u8, dark: bool) dvui.Color {
    for ([_][]const u8{ "src", "source", "lib" }) |source| {
        if (std.ascii.eqlIgnoreCase(name, source)) return badgeColor(0x4a82e0, 0x6f9cf0, dark);
    }
    for ([_][]const u8{ "test", "tests" }) |test_dir| {
        if (std.ascii.eqlIgnoreCase(name, test_dir)) return badgeColor(0x2f9a58, 0x67bf86, dark);
    }
    for ([_][]const u8{ "doc", "docs", "examples" }) |documentation| {
        if (std.ascii.eqlIgnoreCase(name, documentation)) return badgeColor(0x9d631d, 0xe1ac67, dark);
    }
    for ([_][]const u8{ "i18n", "l10n", "locale", "locales" }) |locale| {
        if (std.ascii.eqlIgnoreCase(name, locale)) return badgeColor(0x8a5cd6, 0xb392ee, dark);
    }
    return badgeColor(0x8f99a8, 0x8f99a8, dark);
}

pub fn drawFolder(rect: dvui.RectScale, name: []const u8, expanded: bool, colorful: bool, dark: bool) void {
    if (!colorful) return draw(rect, if (expanded) .folder_open else .folder, .{ .color = theme.colors.muted });
    const color = folderColor(name, dark);
    var back = color;
    if (expanded) back.a = 140;
    var glyph = Glyph.init(rect, .{ .color = back }) orelse return;
    if (!expanded) glyph.filledRect(2.5, 7, 19, 12.5, 2);
    glyph.polygon(&.{ .{ 2.5, 10.5 }, .{ 2.5, 7 }, .{ 3, 5.5 }, .{ 4.5, 5 }, .{ 8.8, 5 }, .{ 14.3, 10.5 } }, true);
    glyph.polygon(&.{ .{ 10.8, 7 }, .{ 19.5, 7 }, .{ 21, 7.5 }, .{ 21.5, 9 }, .{ 21.5, 10.5 }, .{ 14.3, 10.5 } }, true);
    if (expanded) {
        glyph.color = .{ .color = color };
        glyph.polygon(&.{ .{ 4.4, 10.5 }, .{ 21.8, 10.5 }, .{ 19.9, 18.1 }, .{ 18, 19.5 }, .{ 4.5, 19.5 }, .{ 2.5, 17.5 }, .{ 2.5, 12.9 } }, true);
    }
}

const Glyph = struct {
    origin: dvui.Point.Physical,
    scale: f32,
    color: dvui.ColorOrGradient,
    stroke_width: f32 = 1.6,

    fn init(rect: dvui.RectScale, color: dvui.ColorOrGradient) ?Glyph {
        const side = @min(rect.r.w, rect.r.h);
        if (side <= 0) return null;
        return .{
            .origin = .{ .x = rect.r.x + (rect.r.w - side) / 2, .y = rect.r.y + (rect.r.h - side) / 2 },
            .scale = side / 24,
            .color = color,
        };
    }

    fn filledRect(self: Glyph, x: f32, y: f32, w: f32, h: f32, radius: f32) void {
        const top = self.at(.{ x, y });
        dvui.Rect.Physical.fill(.{ .x = top.x, .y = top.y, .w = w * self.scale, .h = h * self.scale }, .round(radius * self.scale), .{ .color = self.color });
    }

    fn at(self: Glyph, p: [2]f32) dvui.Point.Physical {
        return .{ .x = self.origin.x + p[0] * self.scale, .y = self.origin.y + p[1] * self.scale };
    }

    fn stroke(self: Glyph, path: dvui.Path, closed: bool) void {
        path.stroke(.{ .color = self.color, .thickness = self.stroke_width * self.scale, .closed = closed, .fade = @min(1, self.scale) });
    }

    fn line(self: Glyph, points: []const [2]f32) void {
        var path: dvui.Path.Builder = .init(dvui.currentWindow().lifo());
        defer path.deinit();
        for (points) |point| path.addPoint(self.at(point));
        self.stroke(path.build(), false);
    }

    fn polygon(self: Glyph, points: []const [2]f32, solid: bool) void {
        var path: dvui.Path.Builder = .init(dvui.currentWindow().lifo());
        defer path.deinit();
        for (points) |point| path.addPoint(self.at(point));
        if (solid) path.build().fillConvex(.{ .color = self.color }) else self.stroke(path.build(), true);
    }

    fn circle(self: Glyph, x: f32, y: f32, radius: f32) void {
        var path: dvui.Path.Builder = .init(dvui.currentWindow().lifo());
        defer path.deinit();
        path.addArc(self.at(.{ x, y }), radius * self.scale, 6.2831853, 0, true);
        self.stroke(path.build(), true);
    }

    fn roundedRect(self: Glyph, x: f32, y: f32, w: f32, h: f32, radius: f32) void {
        const top = self.at(.{ x, y });
        var path: dvui.Path.Builder = .init(dvui.currentWindow().lifo());
        defer path.deinit();
        path.addRect(.{ .x = top.x, .y = top.y, .w = w * self.scale, .h = h * self.scale }, .round(radius * self.scale));
        self.stroke(path.build(), true);
    }

    fn zigMark(self: Glyph) void {
        self.line(&.{ .{ 6, 6.5 }, .{ 18, 6.5 }, .{ 6, 17.5 }, .{ 18, 17.5 } });
        self.line(&.{ .{ 3.5, 9.5 }, .{ 6, 6.5 } });
        self.line(&.{ .{ 18, 17.5 }, .{ 20.5, 14.5 } });
    }

    fn fileOutline(self: Glyph) void {
        var path: dvui.Path.Builder = .init(dvui.currentWindow().lifo());
        defer path.deinit();
        path.addQuadBezier(self.at(.{ 7, 3 }), self.at(.{ 5, 3 }), self.at(.{ 5, 5 }));
        path.addQuadBezier(self.at(.{ 5, 19 }), self.at(.{ 5, 21 }), self.at(.{ 7, 21 }));
        path.addQuadBezier(self.at(.{ 17, 21 }), self.at(.{ 19, 21 }), self.at(.{ 19, 19 }));
        path.addPoint(self.at(.{ 19, 8 }));
        path.addPoint(self.at(.{ 14, 3 }));
        self.stroke(path.build(), true);
        self.line(&.{ .{ 14, 3 }, .{ 14, 8 }, .{ 19, 8 } });
    }

    fn folderOutline(self: Glyph, open: bool) void {
        var path: dvui.Path.Builder = .init(dvui.currentWindow().lifo());
        defer path.deinit();
        path.addQuadBezier(self.at(.{ 3.5, 7.5 }), self.at(.{ 3.5, 5.5 }), self.at(.{ 5.5, 5.5 }));
        path.addPoint(self.at(.{ 9.2, 5.5 }));
        path.addPoint(self.at(.{ 11.2, 7.5 }));
        if (open) {
            path.addQuadBezier(self.at(.{ 17.5, 7.5 }), self.at(.{ 19.5, 7.5 }), self.at(.{ 19.5, 9.5 }));
            self.stroke(path.build(), false);
            self.polygon(&.{ .{ 3.5, 17.5 }, .{ 6, 11.5 }, .{ 21, 11.5 }, .{ 18, 19.5 }, .{ 5.5, 19.5 }, .{ 3.5, 17.5 }, .{ 3.5, 7.5 } }, false);
        } else {
            path.addQuadBezier(self.at(.{ 18.5, 7.5 }), self.at(.{ 20.5, 7.5 }), self.at(.{ 20.5, 9.5 }));
            path.addQuadBezier(self.at(.{ 20.5, 17.5 }), self.at(.{ 20.5, 19.5 }), self.at(.{ 18.5, 19.5 }));
            path.addQuadBezier(self.at(.{ 5.5, 19.5 }), self.at(.{ 3.5, 19.5 }), self.at(.{ 3.5, 17.5 }));
            self.stroke(path.build(), true);
        }
    }
};
