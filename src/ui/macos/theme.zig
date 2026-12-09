//! Workbench palettes from the Zigide design prototype.
const std = @import("std");
const dvui = @import("dvui");
fn rgb(value: u24) dvui.Color {
    return .{ .r = @truncate(value >> 16), .g = @truncate(value >> 8), .b = @truncate(value), .a = 255 };
}

pub const ConsoleColors = struct {
    background: dvui.Color,
    text: dvui.Color,
    muted: dvui.Color,
    err: dvui.Color,
    link: dvui.Color,
};

pub const task_console: std.EnumArray(Palette, ConsoleColors) = .init(.{
    .daylight = .{ .background = rgb(0xf5f6f8), .text = rgb(0x1e2430), .muted = rgb(0x6b7383), .err = rgb(0xc4312c), .link = rgb(0x275cad) },
    .paper = .{ .background = rgb(0x221f1b), .text = rgb(0xece4d8), .muted = rgb(0xa39a8c), .err = rgb(0xff9a8b), .link = rgb(0xf3b081) },
    .ember = .{ .background = rgb(0x12100e), .text = rgb(0xe6ddd0), .muted = rgb(0x8f8679), .err = rgb(0xff9a8b), .link = rgb(0xf3b081) },
    .midnight = .{ .background = rgb(0x0f1217), .text = rgb(0xcfd6e1), .muted = rgb(0x7f899a), .err = rgb(0xff8a8a), .link = rgb(0x9dbcff) },
});

pub const Palette = enum {
    daylight,
    paper,
    ember,
    midnight,

    pub fn name(self: Palette) []const u8 {
        return switch (self) {
            .daylight => "Daylight",
            .paper => "Paper",
            .ember => "Ember",
            .midnight => "Midnight",
        };
    }

    pub fn dark(self: Palette) bool {
        return self == .ember or self == .midnight;
    }
};

pub const Choice = enum {
    system,
    daylight,
    paper,
    ember,
    midnight,

    pub fn palette(self: Choice, system_dark: bool) Palette {
        return switch (self) {
            .system => if (system_dark) .ember else .daylight,
            .daylight => .daylight,
            .paper => .paper,
            .ember => .ember,
            .midnight => .midnight,
        };
    }

    pub fn name(self: Choice) []const u8 {
        return if (self == .system) "Match System" else self.palette(false).name();
    }
};

const Colors = struct {
    chrome: dvui.Color,
    sidebar: dvui.Color,
    editor: dvui.Color,
    panel: dvui.Color,
    sunken: dvui.Color,
    raised: dvui.Color,
    border: dvui.Color,
    border_strong: dvui.Color,
    text: dvui.Color,
    muted: dvui.Color,
    faint: dvui.Color,
    hover: dvui.Color,
    current_line: dvui.Color,
    accent: dvui.Color,
    accent_hover: dvui.Color,
    on_accent: dvui.Color,
    accent_soft: dvui.Color,
    accent_text: dvui.Color,
    selection: dvui.Color,
    error_text: dvui.Color,
    error_fill: dvui.Color,
    warning: dvui.Color,
    info: dvui.Color,
    success: dvui.Color,
    code_keyword: dvui.Color,
    code_string: dvui.Color,
    code_number: dvui.Color,
    code_builtin: dvui.Color,
    code_function: dvui.Color,
    code_type: dvui.Color,
    code_parameter: dvui.Color,
    code_member: dvui.Color,
    code_comment: dvui.Color,
};

pub const palettes: std.EnumArray(Palette, Colors) = .init(.{
    .daylight = .{
        .chrome = rgb(0xf5f6f8),
        .sidebar = rgb(0xf7f8fa),
        .editor = rgb(0xffffff),
        .panel = rgb(0xfbfbfc),
        .sunken = rgb(0xeceef2),
        .raised = rgb(0xffffff),
        .border = rgb(0xe4e7ec),
        .border_strong = rgb(0xcbd0d8),
        .text = rgb(0x1e2430),
        .muted = rgb(0x5b6474),
        .faint = rgb(0x8b93a2),
        .hover = rgb(0xeef0f5),
        .current_line = .{ .r = 20, .g = 40, .b = 80, .a = 9 },
        .accent = rgb(0x2f6bd8),
        .accent_hover = rgb(0x2459bd),
        .on_accent = rgb(0xffffff),
        .accent_soft = rgb(0xe7eefb),
        .accent_text = rgb(0x2159c0),
        .selection = .{ .r = 47, .g = 107, .b = 216, .a = 43 },
        .error_text = rgb(0xc4312c),
        .error_fill = rgb(0xfcebea),
        .warning = rgb(0x946300),
        .info = rgb(0x2f6bd8),
        .success = rgb(0x1e7a3f),
        .code_keyword = rgb(0xc0306f),
        .code_string = rgb(0x23783a),
        .code_number = rgb(0xa95400),
        .code_builtin = rgb(0x0e7686),
        .code_function = rgb(0x7136a0),
        .code_type = rgb(0x205580),
        .code_parameter = rgb(0x8a3b64),
        .code_member = rgb(0x296834),
        .code_comment = rgb(0x7b8494),
    },
    .paper = .{
        .chrome = rgb(0xf3efe7),
        .sidebar = rgb(0xefe9df),
        .editor = rgb(0xfcfbf7),
        .panel = rgb(0xf8f5ef),
        .sunken = rgb(0xe8e1d5),
        .raised = rgb(0xffffff),
        .border = rgb(0xe2dacc),
        .border_strong = rgb(0xcbbfab),
        .text = rgb(0x27221c),
        .muted = rgb(0x6c6458),
        .faint = rgb(0x978d7e),
        .hover = rgb(0xe5dfd4),
        .current_line = .{ .r = 70, .g = 50, .b = 30, .a = 11 },
        .accent = rgb(0xc4561f),
        .accent_hover = rgb(0xad4917),
        .on_accent = rgb(0xfffaf5),
        .accent_soft = rgb(0xf7e3d4),
        .accent_text = rgb(0xa4430f),
        .selection = .{ .r = 196, .g = 86, .b = 31, .a = 51 },
        .error_text = rgb(0xc0392b),
        .error_fill = rgb(0xfbe6e2),
        .warning = rgb(0xa86400),
        .info = rgb(0x2c6aa0),
        .success = rgb(0x2d7a4b),
        .code_keyword = rgb(0xa8360e),
        .code_string = rgb(0x3b7631),
        .code_number = rgb(0xa95a00),
        .code_builtin = rgb(0x2a5ca6),
        .code_function = rgb(0x7f377d),
        .code_type = rgb(0x15645f),
        .code_parameter = rgb(0x8c426c),
        .code_member = rgb(0x476820),
        .code_comment = rgb(0x8c8274),
    },
    .ember = .{
        .chrome = rgb(0x1c1916),
        .sidebar = rgb(0x201d19),
        .editor = rgb(0x171513),
        .panel = rgb(0x1a1815),
        .sunken = rgb(0x12100e),
        .raised = rgb(0x2a2622),
        .border = rgb(0x312c26),
        .border_strong = rgb(0x4a433a),
        .text = rgb(0xede5d9),
        .muted = rgb(0xaa9f90),
        .faint = rgb(0x7b7266),
        .hover = rgb(0x2d2924),
        .current_line = .{ .r = 255, .g = 240, .b = 220, .a = 10 },
        .accent = rgb(0xee8a4f),
        .accent_hover = rgb(0xf6a06b),
        .on_accent = rgb(0x26150b),
        .accent_soft = rgb(0x3c281b),
        .accent_text = rgb(0xf4a674),
        .selection = rgb(0x67402b),
        .error_text = rgb(0xff8e80),
        .error_fill = rgb(0x3b221e),
        .warning = rgb(0xe8b259),
        .info = rgb(0x82b6e8),
        .success = rgb(0x8bcb9f),
        .code_keyword = rgb(0xff9f7c),
        .code_string = rgb(0xa8d398),
        .code_number = rgb(0xf0bd7c),
        .code_builtin = rgb(0x9dbdf6),
        .code_function = rgb(0xe7c2fe),
        .code_type = rgb(0x74d8bc),
        .code_parameter = rgb(0xf2abc3),
        .code_member = rgb(0x9ccd90),
        .code_comment = rgb(0x9a9185),
    },
    .midnight = .{
        .chrome = rgb(0x181b22),
        .sidebar = rgb(0x1b1f27),
        .editor = rgb(0x14171d),
        .panel = rgb(0x171a21),
        .sunken = rgb(0x101318),
        .raised = rgb(0x232833),
        .border = rgb(0x272c36),
        .border_strong = rgb(0x3b4251),
        .text = rgb(0xd6dce6),
        .muted = rgb(0x99a3b4),
        .faint = rgb(0x6c7587),
        .hover = rgb(0x262b34),
        .current_line = .{ .r = 200, .g = 215, .b = 255, .a = 9 },
        .accent = rgb(0x7ba6ff),
        .accent_hover = rgb(0x97b9ff),
        .on_accent = rgb(0x0d1424),
        .accent_soft = rgb(0x1e2a44),
        .accent_text = rgb(0x9dbcff),
        .selection = .{ .r = 123, .g = 166, .b = 255, .a = 66 },
        .error_text = rgb(0xff8a8a),
        .error_fill = rgb(0x3a1f25),
        .warning = rgb(0xe6c069),
        .info = rgb(0x7ba6ff),
        .success = rgb(0x7fd19b),
        .code_keyword = rgb(0xc79cf3),
        .code_string = rgb(0xa0d49b),
        .code_number = rgb(0xf0b27b),
        .code_builtin = rgb(0x74c4dd),
        .code_function = rgb(0xe7a7cf),
        .code_type = rgb(0x80dcc0),
        .code_parameter = rgb(0xd8b8ff),
        .code_member = rgb(0xa7dfa6),
        .code_comment = rgb(0x6c7587),
    },
});
pub var colors: Colors = palettes.get(.ember);

pub const tree_row_height: f32 = 26;
pub const editor_gutter_width: f32 = 58;
/// Space between the line numbers and the code, as in the prototype's code lines.
pub const editor_code_padding: f32 = 14;
pub const palette_width: f32 = 640;
pub const palette_row_height: f32 = 32;

// The design uses em sizes in CSS pixels. DVUI sizes its fonts by cap height,
// so this is the active faces' cap height per em: Vera until SF loads.
pub var cap_height_fraction: f32 = 0.75;

const ui_family = "SF Pro";
const mono_family = "SF Mono";
// OS/2 sCapHeight 1443 over 2048 units per em, shared by both faces.
const sf_cap_height_fraction: f32 = 1443.0 / 2048.0;
var system_fonts = false;

/// Loads the design's SF Pro and SF Mono from the running Mac instead of
/// bundling them. If either is missing, the theme keeps DVUI's Vera faces.
pub fn loadSystemFonts(window: *dvui.Window, io: std.Io) !void {
    const faces = [_]struct { family: []const u8, path: []const u8 }{
        .{ .family = ui_family, .path = "/System/Library/Fonts/SFNS.ttf" },
        .{ .family = mono_family, .path = "/System/Library/Fonts/SFNSMono.ttf" },
    };
    for (faces) |face| {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, face.path, window.gpa, .limited(32 * 1024 * 1024));
        errdefer window.gpa.free(bytes);
        try window.addFont(face.family, bytes, window.gpa);
    }
    system_fonts = true;
    cap_height_fraction = sf_cap_height_fraction;
}

pub fn uiFont(face: dvui.Font.ThemeFontName, pixels: f32) dvui.Font {
    return dvui.Font.theme(face).withSize(pixels * cap_height_fraction);
}

/// A scroll area whose bars float over the content and appear only while the
/// pointer is over it, like macOS overlay scrollers.
pub fn overlayScroll(src: std.builtin.SourceLocation, init_opts: dvui.ScrollAreaWidget.InitOpts, opts: dvui.Options) *dvui.ScrollAreaWidget {
    var bars = init_opts;
    if (bars.vertical_bar == .auto) bars.vertical_bar = .auto_overlay;
    if (bars.horizontal_bar == .auto) bars.horizontal_bar = .auto_overlay;
    const area = dvui.scrollArea(src, bars, opts);
    if (!area.data().borderRectScale().r.contains(dvui.currentWindow().mouse_pt)) {
        area.vbar_grab = null;
        area.hbar_grab = null;
    }
    return area;
}

pub fn make(palette: Palette) dvui.Theme {
    const surface = palettes.get(palette);
    var result = if (palette.dark()) dvui.Theme.builtin.adwaita_dark else dvui.Theme.builtin.adwaita_light;
    result.name = palette.name();
    result.focus = surface.accent;
    result.text_select = surface.accent;
    result.text = surface.text;
    result.fill = surface.sunken;
    result.border = surface.border;
    result.control = .{ .fill = surface.raised, .border = surface.border_strong };
    result.window = .{ .fill = surface.raised, .border = surface.border_strong };
    result.highlight = .{ .fill = surface.accent_soft, .text = surface.accent_text, .border = surface.accent };
    result.err = .{ .fill = surface.error_fill, .text = surface.error_text };
    if (system_fonts) {
        // DVUI emboldens the variable font's regular instance for the heading weight.
        result.font_body = .find(.{ .family = ui_family });
        result.font_heading = .find(.{ .family = ui_family, .weight = .bold });
        result.font_title = .find(.{ .family = ui_family });
        result.font_mono = .find(.{ .family = mono_family });
    }
    result.font_body = result.font_body.withSize(13 * cap_height_fraction);
    result.font_heading = result.font_heading.withSize(13 * cap_height_fraction);
    return result;
}

pub fn apply(palette: Palette) void {
    colors = palettes.get(palette);
    dvui.themeSet(make(palette));
}
