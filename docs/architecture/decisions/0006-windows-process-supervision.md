# ADR-0006: Windows Process Supervision With Job Objects

* Status: Proposed
* Date: 2026-12-08
* Related: [ADR-0001](0001-zig-first-modular-architecture.md), [ADR-0002](0002-out-of-process-extensions.md), [Vision and scope](../01-vision-and-scope.md), [Delivery roadmap](../05-delivery-roadmap.md)

## Context

The task adapter (`src/adapters/local_build.zig`) and the LSP pipe
(`src/adapters/protocol/live_pipe.zig`) run `zig build`, tool version
probes, and ZLS. They rely on POSIX process groups, `SIGTERM` then
`SIGKILL`, `poll` or `O_NONBLOCK` pipes, and `waitpid`. None of these
exist on Windows, so the headless executable did not compile there.

Platform parity remains a non-goal for the first release. This record
covers only the adapter edge. The ports and the application core stay
OS-independent, as [ADR-0001](0001-zig-first-modular-architecture.md)
requires.

## Decision

On Windows the task adapter and the LSP pipe keep their APIs and
states and use these mechanisms:

* **Process tree.** The child is spawned suspended and assigned to a
  new Job Object with `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`. Then its
  thread resumes. Descendants inherit the job, so the job is the
  Windows equivalent of the POSIX process group.
* **Stop.** Windows has no graceful signal for a child without a
  console. Cancel, timeout, and kill call `TerminateJobObject` at once.
  A task stop is reported as `forced` only when job members outlive the
  grace period, which matches the POSIX meaning: escalation was needed.
* **Liveness.** `QueryInformationJobObject` reports active processes.
  This replaces the macOS process-group check, so an orphaned descendant
  that holds no pipes is still stopped. The LSP pipe reaps only after
  the job is empty.
* **Output.** On each tick, `PeekNamedPipe` reads the number of available
  bytes. The adapter reads at most that many, so a tick never blocks.
  A broken pipe means end of stream.
* **Input.** The parent's end of the child's stdin uses `PIPE_NOWAIT`.
  Writes return at once with the bytes that fit, like a POSIX
  non-blocking pipe.
* **Exit.** A zero-timeout wait plus `GetExitCodeProcess` reaps the
  child. Exit codes up to 255 report as `exited`. Larger codes are
  usually NTSTATUS values, such as `0xC000013A` for Ctrl+C, so tasks
  report them as `signal` with the raw code.
* **Environment.** Tasks get `SystemRoot`, `SystemDrive`, `TEMP`,
  `TMP`, `USERPROFILE`, `LOCALAPPDATA`, and `APPDATA` from the parent,
  plus `NO_COLOR=1` and `TERM=dumb`. `PATH` is limited to the Windows
  system directories. `PATH` lookup splits on `;` and looks for
  `zig.exe` and `zls.exe`.

The kernel32 functions that Zig 0.16 does not bind are declared in one
adapter file, `src/adapters/windows_process.zig`.

Safe local files are ported only where Windows keeps the same guarantees.
Reads open without following reparse points. New files are saved through
a temporary file and a rename. File stamps use Windows file attributes in
place of POSIX mode bits. Overwriting an existing file still returns
`MetadataCopyUnsupported`, as it does on Linux, until a decision covers
preserving ACLs and attributes.

## Consequences

* The headless executable, the task adapter, and the LSP pipe build and
  run on Windows.
* A cancelled Windows task gets no chance to clean up. Zig's build
  runner already tolerates being killed, so this is accepted for now.
* Extensions report `UnsupportedPlatform` on Windows. Package loading
  depends on descriptor-relative, no-follow opens, and executables are
  Mach-O only.
* Recovery reports no store on Windows. The profile location is
  macOS-specific, and the private-directory check relies on mode bits.
* The terminal and native shell adapters stay macOS-only. Extensions,
  recovery, file overwrites, and the profile location each need their
  own records before porting.
* Windows file times tick at about 15.6 ms. A same-size rewrite within one
  tick of the previous write can keep an identical file stamp, so the
  change goes unseen. The configuration test that rewrites a settings file
  immediately failed about once in ten Windows runs. Change detection needs
  a separate decision, such as a content hash, before Windows support.
* Two Zig 0.16 standard library defects are worked around:
  `Permissions.readOnly` does not compile on Windows, and a no-follow
  Windows open returns an asynchronous handle marked as blocking.

## Alternatives

* **`GenerateConsoleCtrlEvent` for a graceful stop.** It needs a shared
  console and a new process group, and it cannot reach a child that
  was started without a window.
* **Reader threads per pipe.** This would block threads and add
  synchronization to adapters that are polled from the application
  thread.
* **Overlapped I/O with completion events.** This takes more code for the
  same result as a non-blocking peek-then-read at current output rates.

## Validation

On Windows, the adapter unit tests cover output capture, cancel,
timeout, bounded floods, spawn failures, exit codes, and stopping an
orphaned descendant through the job. The configuration tests cover
reads and new-file saves through the safe file adapter. A one-off check
drove the LSP pipe against the protocol child fixture. It decoded 2,049
frames, drained 16 MiB of stderr, and reaped a clean exit. The
integration suite that holds the protocol tests does not build on
Windows yet, because it also builds the extension binaries.
