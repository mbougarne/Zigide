//! Ember workbench colors from the design prototype.
const dvui = @import("dvui");
const hex = dvui.Color.fromHex;

pub const chrome = hex("1c1916");
pub const sidebar = hex("201d19");
pub const editor = hex("171513");
pub const panel = hex("1a1815");
pub const sunken = hex("12100e");
pub const border = hex("312c26");
pub const text = hex("ede5d9");
pub const muted = hex("aa9f90");
pub const accent = hex("ee8a4f");
pub const on_accent = hex("26150b");
pub const accent_soft = hex("3c281b");
pub const accent_text = hex("f4a674");
pub const selection = hex("67402b");

pub const ember: dvui.Theme = blk: {
    var theme = dvui.Theme.builtin.adwaita_dark;
    theme.name = "Ember";
    theme.focus = accent;
    theme.text_select = accent;
    theme.text = text;
    theme.fill = sunken;
    theme.border = border;
    theme.control = .{ .fill = hex("2a2622"), .border = hex("4a433a") };
    theme.window = .{ .fill = hex("2a2622"), .border = hex("4a433a") };
    theme.highlight = .{ .fill = accent_soft, .text = accent_text, .border = accent };
    theme.err = .{ .fill = hex("3b221e"), .text = hex("ff8e80") };
    theme.font_body = theme.font_body.withSize(13);
    theme.font_heading = theme.font_heading.withSize(13);
    break :blk theme;
};
