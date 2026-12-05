//! UI-independent typed command dispatch and registration ownership.
pub const Registry = @import("registry.zig").Registry;
pub const Listed = @import("registry.zig").Listed;
pub const Handler = @import("registry.zig").Handler;
pub const Registration = @import("registry.zig").Registration;
pub const Arguments = @import("registry.zig").Arguments;
pub const DispatchError = @import("registry.zig").DispatchError;
pub const validId = @import("registry.zig").validId;

test {
    _ = @import("registry.zig");
    _ = @import("dispatch_tests.zig");
}
