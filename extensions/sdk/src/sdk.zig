//! Standalone Zig SDK for the public Zigide extension protocol.
const std = @import("std");
const wire = @import("wire.zig");
const session = @import("session.zig");
const streams = @import("transport.zig");

pub const Protocol = wire.Version;
pub const Identity = wire.Identity;
pub const Root = wire.Root;
pub const Document = wire.Document;
pub const Severity = wire.Severity;
pub const NoticeSeverity = wire.NoticeSeverity;
pub const Diagnostic = wire.Diagnostic;
pub const Task = wire.Task;
pub const Capability = wire.Capability;
pub const Code = wire.Code;
pub const limits = wire.limits;
pub const Context = session.Context;
pub const Session = session.Session;
pub const Options = session.Options;
pub const Command = session.Command;
pub const TaskProvider = session.TaskProvider;
pub const Transport = streams.Transport;
pub const Wait = streams.Wait;
pub const framing = @import("framing");
pub const testing = @import("testing.zig");

/// Run one extension in a macOS process. Stdout carries protocol frames.
pub fn serve(init: std.process.Init, options: Options) !void {
    var stdio = try streams.Stdio.init(init.io);
    var worker = try Session.init(init.gpa, stdio.transport(), options);
    defer worker.deinit();
    try worker.run();
}

test {
    _ = framing;
    _ = testing;
    _ = @import("session_test.zig");
}
