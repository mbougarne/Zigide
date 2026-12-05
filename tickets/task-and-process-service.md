# Task and Process Service

- **Type:** Feature
- **Milestone:** 2 - Zig Work Loop
- **Goal:** Run `zig build` safely with streamed output, cancellation, deadlines, and exact completion status.
- **Architecture:** [Security boundaries](../docs/architecture/04-data-safety-and-operations.md#security-boundaries), [Failure model](../docs/architecture/02-system-architecture.md#failure-model)

## ZIT-116: Define Task Definitions and First-Run Trust

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-016, ZIT-052
- **Description:** Define executable, arguments, working directory, environment allowlist, and a first-run confirmation showing what will execute.
- **Acceptance criteria:**
  - [x] Opening a workspace never auto-runs a task.
  - [x] Trust decisions identify the exact executable and working directory.

The built-in task uses the resolved Zig executable and a fixed argument
list and environment allowlist. The first-run prompt displays the
executable, arguments, and workspace root. Trust lasts until the workspace
changes or closes. The native device check confirmed that opening a
workspace or canceling first-run confirmation starts no task.

## ZIT-117: Implement Safe Child-Process Spawn

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-024, ZIT-116
- **Description:** Spawn executable argument arrays without implicit shell interpolation and capture process identity.
- **Acceptance criteria:**
  - [x] Workspace-controlled arguments never pass through a shell string.
  - [x] Missing executable, invalid directory, and permission failures are distinct.

The adapter launches an absolute executable with an argument array and a
verified directory handle. The process group tracks the task's lifetime.
The Mac suite covers missing executable, invalid working directory, and a
file that cannot be executed.

## ZIT-118: Stream Standard Output and Error

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-117, ZIT-141
- **Description:** Drain both streams concurrently into bounded output channels while retaining ordering metadata.
- **Acceptance criteria:**
  - [x] Large simultaneous streams do not deadlock or grow memory without bound.
  - [x] Invalid bytes and oversized lines follow documented display behavior.

The runner polls nonblocking pipes with a fixed budget per application
frame. It retains up to 64 KiB per stream and 160 line starts in observation
order. It continues draining after capture fills. Separate pipes can
become readable together, so this is the order Zigide observed. Display
replaces invalid UTF-8, removes control bytes except tabs, clips long lines
at a UTF-8 boundary, and signals omitted output. The generalized named
channels remain tracked under ZIT-141.

## ZIT-119: Cancel Task Process Trees

- **Status:** Done
- **Priority:** P0
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-009, ZIT-117
- **Description:** Cancel the child and its relevant process tree using a documented graceful-then-force deadline.
- **Acceptance criteria:**
  - [x] Cancellation completion reports whether graceful or forced termination occurred.
  - [x] Tested descendants do not remain running after the deadline.

Cancellation sends TERM to the process group and allows 300 ms before
escalating to KILL. The macOS adapter keeps the leader waitable until its
group has settled, including members that close both pipes. The group
covers Zig and descendants that stay in it. The native device check
observed both graceful and forced cancellation and verified the
TERM-resistant descendant's exit.

## ZIT-120: Implement Task Timeouts and Reaping

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-117, ZIT-119
- **Description:** Enforce optional deadlines, reap every child, and classify exit code, signal, timeout, cancellation, and spawn failure.
- **Acceptance criteria:**
  - [x] Every terminal path releases pipes, pending work, and process handles.
  - [x] Timeout remains distinguishable from user cancellation.

Tasks use a monotonic deadline of 120 seconds by default.
`tasks.buildTimeoutSeconds` allows a different deadline or disables it
at zero. A stop drains output during a bounded grace period and closes
remaining pipes after forced termination. A timed-out task has a distinct
terminal result. The native device check used a four-second deadline and
verified the descendant's exit after forced termination.

## ZIT-121: Add the Zig Build Task and Diagnostic Parsing

- **Status:** Done
- **Priority:** P0
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-116, ZIT-118, ZIT-120, ZIT-139
- **Description:** Provide `zig build` as the first task and parse stable file/range diagnostics while retaining raw output.
- **Acceptance criteria:**
  - [x] Successful and failing builds report exact completion state.
  - [x] Parsed paths and ranges are validated before diagnostic navigation.

Build Output and Problems share the same task status and Cancel Build action.
Problems shows the number of parsed diagnostics in the tab and opens a
validated location from the real compiler output. The generalized
diagnostic model for multiple owners remains tracked under ZIT-139.

The signed macOS app showed a deliberate compiler error in `src/نص.zig`
in Build Output, then opened the matching line and byte column from
Problems. Restoring the source and rebuilding showed success and cleared
the diagnostic count. Cancel Build stopped a separate long-running fixture.

Command-B offers **Save and Build** or **Build Saved Files** when workspace
files have unsaved edits. A save error stops the requested build. Command-Shift-M
opens Problems and focuses the first navigable result. The signed app passed
the Arabic edit, failed build, diagnostic navigation, in-editor repair, and
successful rebuild with the keyboard and with VoiceOver enabled. The VoiceOver
pass used its activation command for the build choice and diagnostic. The
spoken output was not independently captured.

## ZIT-122: Stress-Test Task Execution

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-118, ZIT-119, ZIT-120, ZIT-121
- **Description:** Test missing programs, failures, large output, hangs, cancellation, timeouts, descendants, and repeated runs.
- **Acceptance criteria:**
  - [x] Stress cases do not freeze editing, leak children, or exceed output limits.
  - [x] Real sample-project builds pass on the target Mac.

The [Zig fixtures](../tests/fixtures/task-process/README.md) exercise
simultaneous 256 KiB bursts per pipe, a hanging process, exit and signal
classification, and repeated graceful and forced termination. The signed
macOS app showed ordered output before completion, opened the editor while
the build ran, and marked omitted output during a flood. It also built
the Arabic sample, whose executable printed the expected UTF-8 greeting.
