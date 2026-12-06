# Diagnostics, Problems, and Output

- **Type:** Feature
- **Milestone:** 2 - Zig Work Loop
- **Goal:** Store versioned diagnostics and bounded output, then expose safe Problems and Output views.
- **Architecture:** [Observability](../docs/architecture/04-data-safety-and-operations.md#observability), [Security boundaries](../docs/architecture/04-data-safety-and-operations.md#security-boundaries)

## ZIT-139: Implement the Versioned Diagnostic Model

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-045, ZIT-052, ZIT-057
- **Description:** Store owner, resource, version, severity, code, source, message, and validated range in UI-independent diagnostic sets.
- **Acceptance criteria:**
  - [x] Older-version sets cannot replace newer diagnostics for an open document.
  - [x] Invalid locations remain inspectable messages but cannot navigate unsafely.

## ZIT-140: Implement Diagnostic Owner Lifecycle

- **Status:** Done
- **Priority:** P0
- **Estimate:** 1-2 days
- **Dependencies:** ZIT-139
- **Description:** Atomically replace, clear, and dispose diagnostics by owner/resource.
- **Acceptance criteria:**
  - [x] Removing an owner clears only its diagnostics and owned resources.
  - [x] Workspace close releases all workspace diagnostic state.

## ZIT-141: Implement Bounded Output Channels

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-012, ZIT-085
- **Description:** Provide named task, ZLS, extension, and application channels with entry, line, total-size, and retention limits.
- **Acceptance criteria:**
  - [x] Truncation or dropped data is visible rather than silent.
  - [x] Output cannot resize storage without documented bounds.

## ZIT-142: Implement the Problems View

- **Status:** Done
- **Priority:** P1
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-085, ZIT-139, ZIT-140
- **Description:** Present problems grouped or filtered by severity, owner, and workspace with stable keyboard navigation.
- **Acceptance criteria:**
  - [x] Updates preserve coherent focus and selection where possible.
  - [x] Empty, loading, stale, and error states are explicit and accessible.

## ZIT-143: Validate Problem Navigation

- **Status:** Done
- **Priority:** P0
- **Estimate:** 1-2 days
- **Dependencies:** ZIT-092, ZIT-101, ZIT-139, ZIT-142
- **Description:** Revalidate resource and range against current workspace/document state when a problem is invoked.
- **Acceptance criteria:**
  - [x] Changed, deleted, external, and malformed locations fail safely.
  - [x] Valid problems open the correct resource and selection.

## ZIT-144: Verify Diagnostic Ordering, Output Limits, and Redaction

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-140, ZIT-141, ZIT-142, ZIT-143
- **Description:** Stress stale diagnostic ordering, owner cleanup, output floods, invalid bytes, limits, and sensitive-field redaction.
- **Acceptance criteria:**
  - [x] Stress cases remain responsive and within memory limits.
  - [x] Logs/output exclude document content and configured sensitive fields by default.

## Verification and limits

- Diagnostics replace one owner and resource at a time. Empty versioned
  reports retain their ordering watermark. Closing a document, stopping ZLS,
  or leaving the workspace releases the corresponding entries.
- Build locations refer to saved regular files and carry a file stamp.
  Versioned language-server locations refer to a synchronized buffer.
  Activation checks the current file or buffer and a valid UTF-8 byte boundary.
  ZLS 0.16.0 sends versionless diagnostics. Its messages remain visible with
  an unverified location.
- The store admits up to 40 sets, 100 diagnostics per build, and 32 per ZLS
  report. Problems shows up to 100 filtered rows with a visible limit state.
- Each named Output channel retains up to 40 structured lines of 240 bytes.
  The local task process separately bounds raw output to 64 KiB per stream and
  160 displayed lines. Raw Task Output is opt-in per workspace session. The
  default channels retain status metadata and omit tool payloads and source
  excerpts. The Extensions channel is available for the extension-host phase.
- On macOS, the signed app opened the Arabic compiler error in `src/نص.zig`
  at line 2, byte 21 with Space. It rejected the result after a temporary
  rename. An unsaved syntax error arrived from ZLS, then cleared after the
  correction. Saving and rebuilding cleared the build result.
- The pinned server check and deterministic cases cover old revisions,
  invalid ranges, owner cleanup, blank replacement, diagnostic bounds,
  invalid output bytes, retention, and dropped entries.
