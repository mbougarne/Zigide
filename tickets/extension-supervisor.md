# Extension Supervisor

- **Type:** Feature
- **Milestone:** 3 - Extension Minimum
- **Goal:** Launch, initialize, communicate with, stop, isolate, and boundedly restart extension processes.
- **Architecture:** [Runtime boundary](../docs/architecture/03-extension-model.md#runtime-boundary), [Activation and lifecycle](../docs/architecture/03-extension-model.md#activation-and-lifecycle)

## ZIT-161: Implement the Extension Lifecycle State Machine

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-124, ZIT-159
- **Description:** Implement discovered, validated, inactive, starting, active, stopping, stopped, and failed states.
- **Acceptance criteria:**
  - [x] Illegal transitions fail without corrupting supervisor state.
  - [x] State changes are observable and release owned resources.

## ZIT-162: Launch Extension Processes with a Restricted Environment

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-117, ZIT-152, ZIT-157, ZIT-161
- **Description:** Launch one process per active extension with argument arrays, documented environment exposure, framed stdout/stdin, and stderr logs.
- **Acceptance criteria:**
  - [x] Launch uses the validated entrypoint and working directory.
  - [x] Environment restriction is documented without claiming sandbox enforcement.

## ZIT-163: Implement Extension Initialization Handshake

- **Status:** Done
- **Priority:** P0
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-150, ZIT-153, ZIT-162
- **Description:** Negotiate version, identity, capabilities, grants, roots, and limits before activation completes.
- **Acceptance criteria:**
  - [x] Incompatible or invalid peers fail before contribution calls are dispatched.
  - [x] Granted state matches the validated manifest and user-visible permissions.

## ZIT-164: Dispatch Extension Requests and Notifications

- **Status:** Done
- **Priority:** P0
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-151, ZIT-163
- **Description:** Correlate, validate, and dispatch approved protocol methods between the application and extension.
- **Acceptance criteria:**
  - [x] Unknown, duplicate, late, and wrong-shape messages fail safely.
  - [x] Dispatch never occurs on the mutable-state owner from an I/O callback directly.

## ZIT-165: Enforce Extension Deadlines and Cancellation

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-009, ZIT-153, ZIT-164
- **Description:** Enforce startup, request, cancellation, and shutdown deadlines and clear pending ownership.
- **Acceptance criteria:**
  - [x] A non-responsive extension cannot indefinitely block a command or editor input.
  - [x] Late results after cancellation are ignored and resources released.

## ZIT-166: Capture Bounded Extension Logs

- **Status:** Done
- **Priority:** P1
- **Estimate:** 1-2 days
- **Dependencies:** ZIT-141, ZIT-153, ZIT-162
- **Description:** Route extension stderr into an owned output channel with redaction and retention limits.
- **Acceptance criteria:**
  - [x] Log floods are truncated visibly and cannot block process I/O.
  - [x] Sensitive environment values are not copied into logs automatically.

## ZIT-167: Isolate Crashes and Apply Bounded Restart

- **Status:** Done
- **Priority:** P0
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-161, ZIT-164, ZIT-165
- **Description:** Convert unexpected exit and broken transport into extension-owned failure and apply a visible bounded restart policy.
- **Acceptance criteria:**
  - [x] Extension crash cannot terminate the IDE or another extension.
  - [x] Deterministic startup failures do not restart indefinitely.

## ZIT-168: Implement Extension Shutdown and Reaping

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-165, ZIT-167
- **Description:** Request graceful shutdown, enforce deadline, force termination if required, reap the child, and release pending calls.
- **Acceptance criteria:**
  - [x] IDE shutdown leaves no extension child processes or pending-request leaks.
  - [x] Shutdown refusal is visible and does not stall application exit indefinitely.

## Verification

- [Supervised execution](../extensions/v1/README.md#supervised-execution-on-macos)
  documents explicit approval, the launch environment, shutdown, and restart.
- The [Mac integration suite](../tests/extension_supervisor.zig) runs a real
  Zig worker for negotiation, RPC and deadlines, crash isolation, reaping,
  and approval revalidation. It includes a worker that refuses shutdown
  while its descendant is alive.
- The worker reads the Arabic Zig sample and publishes a diagnostic over
  its exact UTF-8 byte range. The pinned ZLS work loop still runs with
  `zig build extension-preflight -Dzls=/absolute/path/to/zls`.
