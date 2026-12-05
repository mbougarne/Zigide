# Workspace Search and File Watching

- **Type:** Feature
- **Milestone:** 2 - Zig Work Loop
- **Goal:** Search the workspace on background workers and reconcile external file-tree changes safely.
- **Architecture:** [State and concurrency](../docs/architecture/02-system-architecture.md#state-and-concurrency), [Security boundaries](../docs/architecture/04-data-safety-and-operations.md#security-boundaries)

## ZIT-109: Implement Bounded Workspace Traversal

- **Status:** Done
- **Priority:** P1
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-052, ZIT-100, ZIT-101
- **Description:** Traverse workspace files with path normalization, symlink policy, size limits, and configurable exclusions.
- **Acceptance criteria:**
  - [x] Traversal avoids loops, paths outside policy, and unbounded directory accumulation.
  - [x] Default exclusions and user exclusions are deterministic and tested.

The work-loop traversal uses no-follow workspace handles, skips hidden
entries and `zig-out`, and limits depth to 24 and entries to 4,096 per
search. An optional `.zigide-search-ignore` at the workspace root accepts
up to 64 case-sensitive workspace-relative paths within 8 KiB. A directory
rule also excludes its descendants. Blank lines and lines starting with
`#` are ignored. Invalid rules produce a search error.

## ZIT-110: Implement Filename Search

- **Status:** Done
- **Priority:** P1
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-109
- **Description:** Match filenames and relative paths with bounded, cancellable result collection.
- **Acceptance criteria:**
  - [x] Results are stable, ranked by documented simple rules, and open the correct resource.
  - [x] Empty, cancelled, inaccessible, and result-limit states are distinguishable.

The **Names** search mode matches filenames and relative paths using the
existing bounded background traversal. Exact basename matches rank first,
followed by basename prefixes, basename substrings and relative path
matches. Within each group results sort by path. ASCII case is ignored and
non-ASCII characters such as Arabic match by their UTF-8 bytes. Unit tests
cover Arabic names and paths, cancellation, blocked links, and ranking at
the 100-result limit. The signed macOS app opened an Arabic-named file
from Names results. A workspace root that cannot be read reports an error.
Skipped subtrees and exhausted limits report a partial search.

## ZIT-111: Implement Literal Workspace Text Search

- **Status:** Done
- **Priority:** P1
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-064, ZIT-109
- **Description:** Search bounded text files for literal UTF-8 queries without requiring an index or regex engine.
- **Acceptance criteria:**
  - [x] Binary, unreadable, invalid-UTF-8, oversized, and long-line files follow documented behavior.
  - [x] Result ranges validate against the searched snapshot content.

Text search reads saved UTF-8 files with up to 256 KiB per file and a
32 MiB total read budget. It skips files with invalid UTF-8 or NUL bytes.
Unreadable and oversized files mark the result partial. Long lines are
searched within the file budget, and previews end at a UTF-8 boundary.
Navigation checks the saved stamp and the matched bytes before selecting.

## ZIT-112: Stream and Cancel Search Results

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-009, ZIT-057, ZIT-110, ZIT-111
- **Description:** Deliver bounded search batches with operation IDs and stop superseded or cancelled searches.
- **Acceptance criteria:**
  - [x] Cancelled searches stop producing applicable results.
  - [x] Search work and result delivery do not mutate workspace state from worker threads.

The background worker publishes bounded snapshots. The application thread
admits them only for the current workspace and search operation. A new
search supersedes the previous one, and Cancel Search discards its batches.

## ZIT-113: Implement Search Result Navigation

- **Status:** In Progress
- **Priority:** P1
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-092, ZIT-110, ZIT-111, ZIT-112
- **Description:** Present filename/text results and navigate to validated resources and ranges.
- **Acceptance criteria:**
  - [x] Deleted, changed, or invalid result locations fail safely when invoked.
  - [ ] Keyboard and accessibility labels identify file, line, and match context.

Native result controls expose the full path and, for text hits, the line,
byte column, and preview. The signed app exposed and opened the Arabic
filename result. End-to-end keyboard and spoken VoiceOver verification remain open.

## ZIT-114: Implement the macOS File-Watch Adapter

- **Status:** Done
- **Priority:** P1
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-052, ZIT-086
- **Description:** Observe workspace create, modify, rename, and delete activity through the selected macOS API.
- **Acceptance criteria:**
  - [x] Adapter callbacks are marshalled to the application thread.
  - [x] Watch setup, overflow, root removal, and shutdown behavior are observable.

FSEvents callbacks coalesce flags for the application thread. Setup failure
or root movement surfaces a message. Overflow requests reconciliation.
Shutdown stops and invalidates the stream, then drains its queue before
freeing callback state. The native adapter test verifies real create,
rename, and delete events and checks that a stopped stream has no pending events.

## ZIT-115: Reconcile Watch Events and Rescans

- **Status:** Done
- **Priority:** P0
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-068, ZIT-100, ZIT-114
- **Description:** Coalesce duplicate/burst events, update explorer state, and trigger bounded rescans when event fidelity is lost.
- **Acceptance criteria:**
  - [x] Final explorer and open-document external state matches disk after tested changes.
  - [x] Overflow and rename ambiguity use a documented rescan strategy.

Coalesced events refresh the expanded Explorer tree through its existing
bounded scan and invalidate stale search results. A rename is treated as
a change to the directory listing. Open paths are checked in batches and
retain their buffers when the disk version changes or disappears. The signed
macOS app verified Arabic filename creation, rename, deletion, and an external
edit with both Cancel and Reload. The expanded `src` folder stayed open.
