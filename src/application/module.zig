//! Application use cases and orchestration across domain services and ports.
pub const Context = @import("context.zig").Context;
pub const ExternalPorts = @import("context.zig").ExternalPorts;
pub const Service = @import("context.zig").Service;
pub const Phase = @import("context.zig").Phase;
pub const State = @import("context.zig").State;

pub const Workspace = @import("workspace.zig").Workspace;

pub const configuration = @import("configuration.zig");
pub const configuration_commands = @import("config/commands.zig");

test {
    _ = configuration;
}

pub const recovery = @import("recovery.zig");
test {
    _ = recovery;
}

pub const WorkspacePrompt = @import("workspace").lifecycle.Prompt;
pub const WorkspaceDecision = @import("workspace").lifecycle.Decision;

pub const viewport = @import("viewport.zig");

test {
    _ = viewport;
}

pub const editor = @import("editor.zig");
test {
    _ = editor;
}
