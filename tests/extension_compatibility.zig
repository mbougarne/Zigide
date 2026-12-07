//! Native package, supervisor and contribution fixtures for the v1 host.
test {
    _ = @import("extension_discovery.zig");
    _ = @import("extension_supervisor.zig");
    _ = @import("extension_contributions.zig");
}
