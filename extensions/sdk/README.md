# Zigide Extension SDK 0.1

This standalone Zig 0.16 package implements the
[public Zigide v1 protocol](../v1/README.md). A macOS arm64 extension uses
`serve` to handle initialization, commands, tasks, cancellation, and shutdown
over standard I/O. Link libc for the macOS standard-I/O driver. The core
`Session` accepts an explicit byte transport for testing or alternate hosts.

Add a path dependency on this directory in your extension's
`build.zig.zon`. Import its `zigide_extension_sdk` module in your build.
The [command example](../examples/command/build.zig) and
[Arabic diagnostics example](../examples/arabic-diagnostics/build.zig)
show the complete build setup.

## Ownership and cancellation

`serve` uses the allocator and I/O runtime from `std.process.Init`.
`Session.init` borrows the options, callback data, and transport for one
session. Call `deinit` after `run` on success or failure. The session owns
decoded messages, queued requests, and copied workspace root descriptors.
Handlers run serially. Handler arguments, context, and scratch allocations
are borrowed through serialization of that handler's response.

`readDocument` returns UTF-8 bytes owned by the allocator you pass.
Pass the handler's scratch allocator to release the copy with the response.
A task provider can allocate its returned slice and labels from the same
scratch allocator. Copy any values you need to retain into your own state.

Call `context.checkCancelled()` periodically during CPU work. Typed calls to
the host also check cancellation while waiting for their replies. A command
that performs a side effect should check before committing it. An empty
diagnostics slice clears the extension's diagnostics for that revision.

Treat stdout as the protocol channel and send user-facing output through
the granted `output` helper. The host owns policy for workspace scope,
document revisions, diagnostic byte boundaries, and task execution approval.

## Tests

Run `zig build test` in this directory. The deterministic memory transport
can split frames, deliver scripted messages after a selected write, advance
a deadline, or simulate a closed stream.
