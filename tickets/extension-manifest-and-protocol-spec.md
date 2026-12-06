# Extension Manifest and Protocol Specification

- **Type:** Feature
- **Milestone:** 3 - Extension Minimum
- **Goal:** Freeze the smallest public manifest and JSON-RPC protocol before extension code is accepted.
- **Architecture:** [Extension package](../docs/architecture/03-extension-model.md#package), [Extension protocol](../docs/architecture/03-extension-model.md#protocol), [ADR-0003](../docs/architecture/decisions/0003-open-versioned-protocols.md)

## ZIT-147: Resolve Protocol Version Representation in an ADR

- **Status:** Done
- **Priority:** P0
- **Estimate:** 1-2 days
- **Dependencies:** ZIT-026, ZIT-146
- **Description:** Choose one manifest/handshake representation for protocol major and minor versions and record compatibility rules and rejected alternatives.
- **Acceptance criteria:**
  - [x] An accepted ADR resolves the current string-versus-fields ambiguity.
  - [x] Major incompatibility and minor optional-capability behavior are explicit.

## ZIT-148: Define the Extension Manifest Schema

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-147
- **Description:** Specify identity, package version, display metadata, protocol version, entrypoint, activation events, contributions, and permissions in JSON Schema.
- **Acceptance criteria:**
  - [x] Minimum, complete, invalid, and forward-compatible fixtures validate as documented.
  - [x] IDs, versions, arrays, fields, and sizes have explicit constraints.

## ZIT-149: Specify Package Paths and Platform Executables

- **Status:** Done
- **Priority:** P0
- **Estimate:** 1-2 days
- **Dependencies:** ZIT-148
- **Description:** Define package-root containment, normalization, symlink behavior, executable selection, and macOS arm64 entrypoint rules.
- **Acceptance criteria:**
  - [x] Absolute, traversal, missing, non-executable, and escaping paths are rejected.
  - [x] Other platforms can be added later without changing version 1 semantics silently.

## ZIT-150: Specify Initialization and Capability Negotiation

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-147, ZIT-148
- **Description:** Define initialize/initialized payloads, IDE/extension identity, declared/granted capabilities, workspace roots, and limits.
- **Acceptance criteria:**
  - [x] Unsupported required capabilities fail initialization clearly.
  - [x] Unknown optional fields follow the ADR compatibility policy.

## ZIT-151: Specify Version 1 RPC Methods and Errors

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-150
- **Description:** Define command, task, document, diagnostic, notification, output, cancellation, shutdown, and error message contracts.
- **Acceptance criteria:**
  - [x] Each request has result, error, cancellation, deadline, and invalid-parameter behavior.
  - [x] Method schemas expose no private Zigide types.

## ZIT-152: Specify Permissions and Grants

- **Status:** Done
- **Priority:** P0
- **Estimate:** 1-2 days
- **Dependencies:** ZIT-146, ZIT-150, ZIT-151
- **Description:** Define declared permissions, runtime grants, user-visible wording, and the limits of enforcement.
- **Acceptance criteria:**
  - [x] Read-only document and workspace-root grants are explicit.
  - [x] Permission text separates declaration from operating-system enforcement.

## ZIT-153: Specify Protocol Resource Limits and Deadlines

- **Status:** Done
- **Priority:** P0
- **Estimate:** 1-2 days
- **Dependencies:** ZIT-150, ZIT-151
- **Description:** Set message, log, startup, request, cancellation, and shutdown limits with standard error behavior.
- **Acceptance criteria:**
  - [x] Limits are part of initialization or fixed versioned defaults.
  - [x] Exceeding a limit has deterministic failure and cleanup semantics.

## ZIT-154: Publish Protocol Fixtures and Compatibility Matrix

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-148, ZIT-149, ZIT-150, ZIT-151, ZIT-152, ZIT-153
- **Description:** Publish valid/invalid manifests, handshakes, method payloads, errors, and version combinations as reviewed public fixtures.
- **Acceptance criteria:**
  - [x] Every public schema has positive and negative fixtures.
  - [x] The matrix states exactly which version combinations are supported.

## Published contract

- [ADR-0005](../docs/architecture/decisions/0005-extension-protocol-version.md)
  selects structured protocol versions and defines fallback and incompatibility.
- The [v1 contract](../extensions/v1/README.md) specifies executable package
  paths, lifecycle, grants, all request and notification shapes, limits,
  deadlines, and cleanup. On-disk package admission and launch are
  exercised by the subsequent discovery and supervisor tickets.
- The [manifest schema](../extensions/v1/manifest.schema.json),
  [RPC schema](../extensions/v1/rpc.schema.json),
  [positive and negative fixtures](../extensions/v1/fixtures.json), and
  [compatibility cases](../extensions/v1/compatibility.json) are public.
  CI validates the JSON schemas. The Zig preflight checks the version and
  grant cases, framed messages, and the Arabic document and diagnostic range.
