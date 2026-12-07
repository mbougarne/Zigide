# Crash recovery

Zigide keeps recovery snapshots in a private `Recovery` directory under
`~/Library/Application Support/Zigide`. The local adapter opens that directory
without following a symlink and requires owner-only access. It resolves
snapshot operations relative to the opened directory. Workspace file contents
remain at their original locations.

## Snapshot format

Each published record contains a versioned JSON manifest on the first line and
the exact UTF-8 document bytes after the line break. The
[version 1 fixture](../src/application/recovery/v1.snapshot) includes both CRLF
and LF in the payload. The manifest records these fields.

| Field | Meaning |
| --- | --- |
| `version` | Recovery format version, currently 1 |
| `session`, `document` | A randomly allocated 128-bit session identity in lowercase hex and a session-local document ID |
| `workspace`, `resource` | Canonical absolute workspace root and resource path |
| `document_version` | Version of the immutable editor snapshot |
| `base` | Original file stamp or null if no baseline was available |
| `encoding`, `endings` | UTF-8 and the observed line-ending form |
| `bytes`, `sha256` | Exact payload length and SHA-256 hash in lowercase hex |

The manifest is limited to 64 KiB and the document body to 16 MiB. Published
filenames include the session and document ID, and discovery verifies that
those values also occur inside the record. Unsupported formats, corrupted
records, and unpublished staging files are reported independently. Startup
discovery reads the recovery store without opening workspace documents. The
headless executable exposes discovery through `zig build run -- zigide.recovery.list`.

## Cadence and interruption

An application host calls the service with monotonic time as it runs. A dirty
document becomes eligible two seconds after the service first observes it.
Further edits coalesce into the next snapshot. Focus loss makes dirty
documents immediately eligible. One worker stages a snapshot at a time and
eligible documents take turns. The delay from eligibility to publication
also includes time waiting for that worker, the host's next tick, and disk
latency. The application thread copies the bounded immutable snapshot and
the worker handles encoding, hashing, writing, and file sync.

The worker uses an exclusive 0600 staging file in the recovery directory.
The application thread checks the document, workspace generation, and save
baseline again before the final same-directory rename. Closing, saving, or
changing the baseline invalidates pending work. When a document remains
dirty, a captured version may publish while newer edits are waiting for
their own snapshot. An interrupted write before rename leaves the previous
published record intact. A crash after rename leaves the new complete record.
The process-crash fixture uses SIGKILL. These checks cover process interruption
and do not establish directory-entry durability after power loss.

## Restore and cleanup

Inspection opens the current workspace file only after a candidate is
selected and checks the snapshot identity and the base file stamp. It can
report unchanged, diverged, missing, unreadable, unverified, or already
saved. A divergent or unverified result requires explicit restore consent.
The restore decision rechecks the observed revision before opening an edited
buffer. The file's prior baseline remains the save precondition, so an
ordinary save cannot overwrite the divergent revision. Save As and the
existing explicit conflict-resolution workflow remain available.

A verified save or explicit discard removes only the matching recovery
record and revision. Cleanup failure remains visible to the service and its
structured logger while a successful document save stays acknowledged.
Old unpublished staging files can be pruned after one day. Pruning is limited
to generated regular staging files and leaves published records alone.

The native shell drives the scheduler, focus-loss hook, and restore prompt.
Use [the preview walkthrough](user-guide.md#recover-edits-and-change-settings)
to find and review snapshots. The application and store run headlessly through
`zig build recovery-test`, which covers actual temporary directories,
version validation, stale jobs, restore divergence, cleanup, and process
termination during writes and publication.
