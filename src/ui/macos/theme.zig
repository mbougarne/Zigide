//! Ember workbench colors from the design prototype.
const dvui = @import("dvui");
const hex = dvui.Color.fromHex;

pub const chrome = hex("1c1916");
pub const sidebar = hex("201d19");
pub const editor = hex("171513");
pub const panel = hex("1a1815");
pub const sunken = hex("12100e");
pub const raised = hex("2a2622");
pub const border = hex("312c26");
pub const text = hex("ede5d9");
pub const muted = hex("aa9f90");
pub const faint = hex("8a8175");
pub const hover = hex("2d2924");
pub const current_line = hex("201e1b");
pub const accent = hex("ee8a4f");
pub const on_accent = hex("26150b");
pub const accent_soft = hex("3c281b");
pub const accent_text = hex("f4a674");
pub const selection = hex("67402b");
pub const code_keyword = hex("ff9f7c");
pub const code_string = hex("a8d398");
pub const code_number = hex("f0bd7c");
pub const code_builtin = hex("9dbdf6");
pub const code_comment = hex("9a9185");

pub const tree_row_height: f32 = 26;
pub const editor_gutter_width: f32 = 58;
pub const palette_width: f32 = 640;
pub const palette_row_height: f32 = 32;

// The design uses em sizes in CSS pixels. DVUI sizes its fonts by cap height.
pub const cap_height_fraction: f32 = 0.75;

pub fn uiFont(face: dvui.Font.ThemeFontName, pixels: f32) dvui.Font {
    return dvui.Font.theme(face).withSize(pixels * cap_height_fraction);
}

pub const ember: dvui.Theme = blk: {
    var theme = dvui.Theme.builtin.adwaita_dark;
    theme.name = "Ember";
    theme.focus = accent;
    theme.text_select = accent;
    theme.text = text;
    theme.fill = sunken;
    theme.border = border;
    theme.control = .{ .fill = raised, .border = hex("4a433a") };
    theme.window = .{ .fill = raised, .border = hex("4a433a") };
    theme.highlight = .{ .fill = accent_soft, .text = accent_text, .border = accent };
    theme.err = .{ .fill = hex("3b221e"), .text = hex("ff8e80") };
    theme.font_body = theme.font_body.withSize(13 * cap_height_fraction);
    theme.font_heading = theme.font_heading.withSize(13 * cap_height_fraction);
    break :blk theme;
};
