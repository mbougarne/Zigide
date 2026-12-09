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
pub const DocumentId = @import("workspace").DocumentId;
pub const Edit = @import("workspace").Edit;
pub const Snapshot = @import("workspace").Snapshot;
pub const FileStamp = @import("workspace").FileStamp;
pub const CommandArguments = @import("commands").Arguments;

pub const viewport = @import("viewport.zig");

test {
    _ = viewport;
}

pub const editor = @import("editor.zig");
pub const explorer = @import("explorer.zig");
pub const palette = @import("palette.zig");
pub const status = @import("status.zig");
pub const work_loop = @import("work_loop.zig");
pub const zig_highlight = @import("zig_highlight.zig");
pub const c_highlight = @import("c_highlight.zig");
pub const rust_highlight = @import("rust_highlight.zig");
pub const go_highlight = @import("go_highlight.zig");
pub const document_outline = @import("document_outline.zig");
pub const language_edits = @import("language_edits.zig");
pub const diagnostics = @import("diagnostics.zig");
pub const extension_discovery = @import("extension_discovery.zig");
pub const output = @import("output.zig");
test {
    _ = editor;
    _ = explorer;
    _ = palette;
    _ = status;
    _ = work_loop;
    _ = document_outline;
    _ = zig_highlight;
    _ = c_highlight;
    _ = rust_highlight;
    _ = go_highlight;
    _ = language_edits;
    _ = diagnostics;
    _ = output;
}

pub const extension_supervisor = @import("extension_supervisor.zig");
test {
    _ = extension_supervisor;
}

pub const extension_contributions = @import("extension_contributions.zig");
