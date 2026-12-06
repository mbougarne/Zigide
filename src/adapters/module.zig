//! Platform and protocol implementations of the application ports.

comptime {
    _ = @import("foundation");
    _ = @import("ports");
}

pub const DiscardLog = @import("discard_log.zig").DiscardLog;

pub const SystemClock = @import("clock.zig").SystemClock;

pub const framing = @import("protocol/framing.zig");
pub const transport = @import("protocol/transport.zig");
pub const rpc = @import("protocol/rpc.zig");

test {
    _ = framing;
    _ = rpc;
    _ = transport;
    _ = @import("clock.zig");
}

pub const LocalResources = @import("local_resources.zig").LocalResources;
pub const LocalTree = @import("local_tree.zig").LocalTree;
pub const LocalExtensionPackages = @import("extension_packages.zig").LocalExtensionPackages;
pub const LocalBuild = @import("local_build.zig");
pub const ZlsExecutable = @import("zls_executable.zig");
pub const LspClient = @import("lsp_client.zig").Client;
pub const macos_watch = if (@import("builtin").os.tag == .macos) @import("macos_watch.zig") else void;
test {
    _ = @import("local_resources.zig");
    _ = @import("local_tree.zig");
    _ = LocalBuild;
    _ = ZlsExecutable;
    _ = @import("lsp_client.zig");
    _ = macos_watch;
}

pub const LocalFiles = @import("safe_files.zig").LocalFiles;
pub const FileStage = @import("safe_files.zig").Stage;

pub const LocalRecovery = @import("local_recovery.zig").LocalRecovery;
pub const RecoveryCheckpoint = @import("local_recovery.zig").Checkpoint;
test {
    _ = @import("local_recovery.zig");
}

pub const LocalExtensionProcess = @import("extension_process.zig").LocalExtensionProcess;
