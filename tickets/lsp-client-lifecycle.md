# LSP Client Lifecycle

- **Type:** Feature
- **Milestone:** 2 - Zig Work Loop
- **Goal:** Supervise ZLS initialization, document sync, requests, cancellation, shutdown, and bounded restart.
- **Architecture:** [External protocols](../docs/architecture/02-system-architecture.md#external-protocols), [ADR-0003](../docs/architecture/decisions/0003-open-versioned-protocols.md)

## ZIT-123: Configure and Identify the ZLS Executable

- **Status:** Done
- **Priority:** P0
- **Estimate:** 1-2 days
- **Dependencies:** ZIT-073, ZIT-117
- **Description:** Resolve a configured or discoverable ZLS executable and capture its version without running workspace code.
- **Acceptance criteria:**
  - [x] Missing, invalid, unsupported, and executable failures produce actionable status.
  - [x] Exact ZLS identity is available to logs and diagnostics safely.

The first slice provides `zigide zigide.zls.inspect [absolute-zls-path]`.
Without an explicit path it looks in absolute PATH entries. The command
rejects executables resolved inside the invoking workspace. It reports
the canonical binary and checks `--version` outside the workspace, with
an empty environment and a three-second deadline. In the native Language
Server panel, choose the executable or use PATH discovery and Start ZLS.
The panel displays its resolved path and verified version. Starting is
explicit because ZLS can run the workspace's Zig build configuration.

## ZIT-124: Implement the LSP Client State Machine

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-022, ZIT-123
- **Description:** Model stopped, starting, initializing, ready, stopping, failed, and restart-wait states explicitly.
- **Acceptance criteria:**
  - [x] Illegal transitions fail without corrupting client state.
  - [x] Lifecycle state changes are observable and disposable.

One application-thread client owns the active workspace connection.
Startup, initialization, readiness, shutdown, failure, and a pending
restart have distinct states. Invalid repeated starts preserve the
connection and workspace switches initiate shutdown of the old client.

## ZIT-125: Implement Initialization and Capability Negotiation

- **Status:** Done
- **Priority:** P0
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-053, ZIT-124
- **Description:** Initialize one local workspace and retain only validated server capabilities.
- **Acceptance criteria:**
  - [x] Unsupported capabilities disable dependent behavior.
  - [x] Initialization messages obey framing and payload limits.

The client validates capabilities, accepts UTF-8 and UTF-16 positions,
and gates document sync and symbol requests on the server response. It uses
bounded Content-Length framing. The native and headless tests negotiate
with the pinned ZLS 0.16.0.

## ZIT-126: Implement Pending Request Correlation

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-022, ZIT-124
- **Description:** Track request IDs, expected response types, deadlines, and completion ownership.
- **Acceptance criteria:**
  - [x] Unknown, duplicate, late, and wrong-shape responses cannot corrupt pending state.
  - [x] Pending resources are released after every terminal result.

The bounded correlator gives each request a distinct numeric ID and owns
its deadline. Lifecycle and document-symbol responses have independent
shape checks. Closed, cancelled, expired, and unknown requests cannot
publish a result. Shutdown and disconnect release all pending state.

## ZIT-127: Synchronize Document Open, Change, Save, and Close

- **Status:** Done
- **Priority:** P0
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-046, ZIT-054, ZIT-057, ZIT-125
- **Description:** Translate document lifecycle and validated incremental edits into LSP notifications with monotonic versions.
- **Acceptance criteria:**
  - [x] LSP position/version conversions remain inside the adapter.
  - [x] Closed or stale document changes are never sent as current state.

The adapter synchronizes eligible Zig and ZON documents under the open
workspace, with monotonic protocol versions. Incremental mode sends a
replacement range over the previous snapshot in the negotiated encoding.
Sync is limited to 32 open documents and 128 KiB per document. The
Arabic sample's unsaved edit changed its symbol count from one to two in
ZLS. Saving and closing sent their corresponding notifications.

## ZIT-128: Implement LSP Cancellation and Deadlines

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-009, ZIT-126
- **Description:** Cancel pending requests when explicitly requested, superseded, timed out, or invalidated by document closure.
- **Acceptance criteria:**
  - [x] Late responses after cancellation are ignored safely.
  - [x] Cancellation and timeout remain distinguishable to callers.

Explicit cancellation, a newer symbol check, document changes or closure,
and request deadlines retire pending requests and send
`$/cancelRequest`. The Mac app cancelled a pending request and then
received the correct result for a fresh request. A separate real-server
test held the server past the request deadline and observed a timeout.

## ZIT-129: Validate Incoming LSP Messages

- **Status:** Done
- **Priority:** P0
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-021, ZIT-126
- **Description:** Bound and validate message shape, IDs, methods, paths, ranges, and payload sizes before dispatch.
- **Acceptance criteria:**
  - [x] Malformed, oversized, unknown, and out-of-order messages do not crash Zigide.
  - [x] Invalid paths/ranges cannot mutate document or workspace state.

The transport bounds message size and JSON depth, and checks envelope,
request identity, and negotiated result shape. Unsupported server requests
receive an error. The symbol check admits a count only after validating
the response's URI and ranges. No server message writes to the workspace.

## ZIT-130: Implement Graceful Shutdown and Bounded Restart

- **Status:** Done
- **Priority:** P0
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-124, ZIT-126, ZIT-128, ZIT-129
- **Description:** Request protocol shutdown, enforce a process deadline, surface crashes, and restart only within a visible bounded policy.
- **Acceptance criteria:**
  - [x] Repeated deterministic startup failures do not restart indefinitely.
  - [x] Shutdown and crash tests leave no child or pending-request leak.

A stop cancels pending work, closes synchronized documents, and sends
`shutdown` followed by `exit`. The adapter waits for and reaps the
child, with a deadline for fallback termination. An unexpected exit
after readiness receives one restart attempt. The real fixture verifies
clean shutdown, one restart, and a terminal state after a second crash.
The signed Mac app returned to ZLS stopped and its exact child PID was gone.
