//! User-interface adapter: views, input mapping, layout, rendering, and accessibility.

comptime {
    _ = @import("application");
    _ = @import("ports");
}

pub const shell = @import("shell.zig");
pub const editor = @import("application").editor;
pub const viewport = @import("application").viewport;
pub const keybindings = @import("application").configuration.keybindings;
pub const Clipboard = @import("ports").Clipboard;

test {
    _ = shell;
}
