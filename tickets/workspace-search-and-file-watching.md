# Workspace Search and File Watching

- **Type:** Feature
- **Milestone:** 2 - Zig Work Loop
- **Goal:** Search the workspace on background workers and reconcile external file-tree changes safely.
- **Architecture:** [State and concurrency](../docs/architecture/02-system-architecture.md#state-and-concurrency), [Security boundaries](../docs/architecture/04-data-safety-and-operations.md#security-boundaries)

## ZIT-109: Implement Bounded Workspace Traversal

- **Status:** In Progress
- **Priority:** P1
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-052, ZIT-100, ZIT-101
- **Description:** Traverse workspace files with path normalization, symlink policy, size limits, and configurable exclusions.
- **Acceptance criteria:**
  - [ ] Traversal avoids loops, paths outside policy, and unbounded directory accumulation.
  - [ ] Default exclusions and user exclusions are deterministic and tested.

The work-loop traversal uses no-follow workspace handles, skips hidden
entries and `zig-out`, and limits depth, entries and content reads.
Configurable project exclusions remain open.

## ZIT-110: Implement Filename Search

- **Status:** In Progress
- **Priority:** P1
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-109
- **Description:** Match filenames and relative paths with bounded, cancellable result collection.
- **Acceptance criteria:**
  - [ ] Results are stable, ranked by documented simple rules, and open the correct resource.
  - [ ] Empty, cancelled, inaccessible, and result-limit states are distinguishable.

The **Names** search mode matches filenames and relative paths using the
existing bounded background traversal. Exact basename matches rank first,
followed by basename prefixes, basename substrings and relative path
matches. Within each group results sort by path. ASCII case is ignored and
non-ASCII characters such as Arabic match by their UTF-8 bytes. Unit tests
cover Arabic names and paths, cancellation, blocked links, and ranking at
the result limit. Native keyboard and accessibility checks remain open.

## ZIT-111: Implement Literal Workspace Text Search

- **Status:** Planned
- **Priority:** P1
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-064, ZIT-109
- **Description:** Search bounded text files for literal UTF-8 queries without requiring an index or regex engine.
- **Acceptance criteria:**
  - [ ] Binary, unreadable, invalid-UTF-8, oversized, and long-line files follow documented behavior.
  - [ ] Result ranges validate against the searched snapshot content.

## ZIT-112: Stream and Cancel Search Results

- **Status:** Planned
- **Priority:** P0
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-009, ZIT-057, ZIT-110, ZIT-111
- **Description:** Deliver bounded search batches with operation IDs and stop superseded or cancelled searches.
- **Acceptance criteria:**
  - [ ] Cancelled searches stop producing applicable results.
  - [ ] Search work and result delivery do not mutate workspace state from worker threads.

## ZIT-113: Implement Search Result Navigation

- **Status:** Planned
- **Priority:** P1
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-092, ZIT-110, ZIT-111, ZIT-112
- **Description:** Present filename/text results and navigate to validated resources and ranges.
- **Acceptance criteria:**
  - [ ] Deleted, changed, or invalid result locations fail safely when invoked.
  - [ ] Keyboard and accessibility labels identify file, line, and match context.

## ZIT-114: Implement the macOS File-Watch Adapter

- **Status:** Planned
- **Priority:** P1
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-052, ZIT-086
- **Description:** Observe workspace create, modify, rename, and delete activity through the selected macOS API.
- **Acceptance criteria:**
  - [ ] Adapter callbacks are marshalled to the application thread.
  - [ ] Watch setup, overflow, root removal, and shutdown failures are observable.

## ZIT-115: Reconcile Watch Events and Rescans

- **Status:** Planned
- **Priority:** P0
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-068, ZIT-100, ZIT-114
- **Description:** Coalesce duplicate/burst events, update explorer state, and trigger bounded rescans when event fidelity is lost.
- **Acceptance criteria:**
  - [ ] Final explorer and open-document external state matches disk after tested bursts.
  - [ ] Overflow and rename ambiguity use a documented rescan strategy.
