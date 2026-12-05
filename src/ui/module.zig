//! User-interface adapter: views, input mapping, layout, rendering, and accessibility.

comptime {
    _ = @import("application");
    _ = @import("ports");
}

pub const shell = @import("shell.zig");

test {
    _ = shell;
}
