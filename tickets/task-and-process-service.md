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

- **Status:** Planned
- **Priority:** P0
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-024, ZIT-116
- **Description:** Spawn executable argument arrays without implicit shell interpolation and capture process identity.
- **Acceptance criteria:**
  - [ ] Workspace-controlled arguments never pass through a shell string.
  - [ ] Missing executable, invalid directory, and permission failures are distinct.

## ZIT-118: Stream Standard Output and Error

- **Status:** In Progress
- **Priority:** P0
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-117, ZIT-141
- **Description:** Drain both streams concurrently into bounded output channels while retaining ordering metadata.
- **Acceptance criteria:**
  - [ ] Large simultaneous streams do not deadlock or grow memory without bound.
  - [ ] Invalid bytes and oversized lines follow documented display behavior.

Starting a build opens the Build Output tab. It displays the current task
status and readable, separately labeled stdout and stderr as they arrive.
Stress coverage and ordering metadata remain open.

## ZIT-119: Cancel Task Process Trees

- **Status:** Planned
- **Priority:** P0
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-009, ZIT-117
- **Description:** Cancel the child and its relevant process tree using a documented graceful-then-force deadline.
- **Acceptance criteria:**
  - [ ] Cancellation completion reports whether graceful or forced termination occurred.
  - [ ] Tested descendants do not remain running after the deadline.

## ZIT-120: Implement Task Timeouts and Reaping

- **Status:** Planned
- **Priority:** P0
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-117, ZIT-119
- **Description:** Enforce optional deadlines, reap every child, and classify exit code, signal, timeout, cancellation, and spawn failure.
- **Acceptance criteria:**
  - [ ] Every terminal path releases pipes, pending work, and process handles.
  - [ ] Timeout remains distinguishable from user cancellation.

## ZIT-121: Add the Zig Build Task and Diagnostic Parsing

- **Status:** In Progress
- **Priority:** P0
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-116, ZIT-118, ZIT-120, ZIT-139
- **Description:** Provide `zig build` as the first task and parse stable file/range diagnostics while retaining raw output.
- **Acceptance criteria:**
  - [ ] Successful and failing builds report exact completion state.
  - [ ] Parsed paths and ranges are validated before diagnostic navigation.

Build Output and Problems share the same task status and Cancel Build action.
Problems shows the number of parsed diagnostics in the tab and opens a
validated location from the real compiler output. The task completion and
ordering work in the preceding tickets still needs qualification.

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

- **Status:** Planned
- **Priority:** P0
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-118, ZIT-119, ZIT-120, ZIT-121
- **Description:** Test missing programs, failures, large output, hangs, cancellation, timeouts, descendants, and repeated runs.
- **Acceptance criteria:**
  - [ ] Stress cases do not freeze editing, leak children, or exceed output limits.
  - [ ] Real sample-project builds pass on the target Mac.
