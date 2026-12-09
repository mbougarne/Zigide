//! User-interface adapter: views, input mapping, layout, rendering, and accessibility.

comptime {
    _ = @import("application");
    _ = @import("ports");
}

pub const shell = @import("shell.zig");
pub const editor = @import("application").editor;
pub const viewport = @import("application").viewport;
pub const explorer = @import("application").explorer;
pub const palette = @import("application").palette;
pub const status = @import("application").status;
pub const work_loop = @import("application").work_loop;
pub const InlayHint = @import("ports").InlayHint;
pub const zig_highlight = @import("application").zig_highlight;
pub const c_highlight = @import("application").c_highlight;
pub const rust_highlight = @import("application").rust_highlight;
pub const go_highlight = @import("application").go_highlight;
pub const document_outline = @import("application").document_outline;
pub const diagnostics = @import("application").diagnostics;
pub const extensions = @import("application").extension_contributions;
pub const output = @import("application").output;
pub const keybindings = @import("application").configuration.keybindings;
pub const settings = @import("application").configuration.settings;
pub const ConfigurationFile = @import("application").configuration.FileView;
pub const Clipboard = @import("ports").Clipboard;
pub const TaskOutput = @import("ports").TaskOutput;

test {
    _ = shell;
}
