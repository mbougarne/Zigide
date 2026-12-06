# Extension Discovery and Validation

- **Type:** Feature
- **Milestone:** 3 - Extension Minimum
- **Goal:** Discover and index local packages without executing code, while isolating invalid packages.
- **Architecture:** [Package](../docs/architecture/03-extension-model.md#package), [Security boundaries](../docs/architecture/04-data-safety-and-operations.md#security-boundaries)

## ZIT-155: Define Extension Discovery Directories

- **Status:** Done
- **Priority:** P1
- **Estimate:** 1-2 days
- **Dependencies:** ZIT-149
- **Description:** Define user and development extension directories and their deterministic precedence on macOS.
- **Acceptance criteria:**
  - [x] Directories remain outside the application bundle and workspace by default.
  - [x] Missing/unreadable directories do not prevent startup.

## ZIT-156: Parse Manifests Under Explicit Limits

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-148, ZIT-155
- **Description:** Read and validate manifests with bounded file size, JSON depth, strings, arrays, and diagnostics.
- **Acceptance criteria:**
  - [x] Invalid JSON/schema packages fail independently.
  - [x] Parsing performs no executable launch or dynamic library load.

## ZIT-157: Validate Extension Package Paths

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-149, ZIT-156
- **Description:** Normalize package and entrypoint paths and enforce root/symlink/executable policy.
- **Acceptance criteria:**
  - [x] Traversal, absolute, symlink-escape, missing, and wrong-type fixtures fail.
  - [x] Failures identify the package without exposing unrelated paths.

## ZIT-158: Resolve Duplicate and Unsupported Packages

- **Status:** Done
- **Priority:** P1
- **Estimate:** 1-2 days
- **Dependencies:** ZIT-147, ZIT-156
- **Description:** Detect duplicate IDs and unsupported versions using deterministic selection or rejection rules.
- **Acceptance criteria:**
  - [x] Discovery order cannot silently choose a different duplicate.
  - [x] Unsupported packages remain inspectable but inactive.

## ZIT-159: Index Declarative Contributions and Activation Events

- **Status:** Done
- **Priority:** P1
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-151, ZIT-156, ZIT-158
- **Description:** Build an immutable discovery index for approved contributions and activation events without starting processes.
- **Acceptance criteria:**
  - [x] Commands and metadata are discoverable while the package remains inactive.
  - [x] Index ownership and invalidation are deterministic.

## ZIT-160: Adversarially Test Extension Discovery

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-156, ZIT-157, ZIT-158, ZIT-159
- **Description:** Test deep/oversized JSON, path attacks, symlink races where practical, duplicates, mixed validity, and directory changes.
- **Acceptance criteria:**
  - [x] Invalid packages cannot block valid siblings or cause unbounded allocation.
  - [x] Discovery produces deterministic diagnostics and no process execution.

## Verification

- [Local discovery](../extensions/v1/README.md#local-discovery-on-macos) documents
  the CLI, package roots, precedence, and bounds.
- [Filesystem fixtures](../tests/extension_discovery.zig) cover Arabic package
  and contribution labels, arm64 Mach-O entrypoints, invalid manifests,
  incompatible packages, symlinks, duplicate IDs, and replacement detection.
  The native probe leaves a file if launched. Discovery fixtures check that
  the file is absent after scanning.
- `zig build extension-preflight -Dzls=/absolute/path/to/zls` runs the
  discovery fixtures and the Arabic Zig and ZLS work loop.
