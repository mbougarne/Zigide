# Extension Minimum

- **Type:** Epic
- **Milestone:** 3 - Extension Minimum
- **Goal:** Deliver a versioned out-of-process extension path that cannot crash or indefinitely block the editor.
- **Architecture:** [Extension model](../docs/architecture/03-extension-model.md), [ADR-0002](../docs/architecture/decisions/0002-out-of-process-extensions.md)

## ZIT-145: Define the Extension-Minimum Exit Suite

- **Status:** Done
- **Priority:** P0
- **Estimate:** 1-2 days
- **Dependencies:** ZIT-108
- **Description:** Map every Milestone 3 outcome to protocol, lifecycle, contribution, SDK, crash, timeout, and compatibility evidence.
- **Acceptance criteria:**
  - [x] The suite distinguishes public compatibility promises from implementation details.
  - [x] Crash isolation, deadline, and cleanup failures block milestone exit.

The [exit matrix](../tests/extension_minimum/README.md#release-gates) maps
the milestone to required evidence and owning tickets. `zig build extension-preflight`
runs the private transport and process checks and the Arabic Zig and ZLS
regression checks on macOS. The production extension gates require the later
manifest, supervisor, contribution, SDK, and compatibility phases.

## ZIT-146: Document the Version 1 Extension Threat Boundary

- **Status:** Done
- **Priority:** P0
- **Estimate:** 1-2 days
- **Dependencies:** ZIT-145
- **Description:** State what process isolation, environment restriction, permission declarations, and trusted local installation do and do not enforce.
- **Acceptance criteria:**
  - [x] Documentation does not describe the extension process as a hostile-code sandbox.
  - [x] The boundary informs protocol, UI wording, tests, and public security documentation.

The [version 1 trust boundary](../docs/architecture/03-extension-model.md#version-1-trust-boundary)
specifies local approval, process isolation, explicit environments, and the
scope of IDE grants. It links the implementing permission and launch work,
the exit gates, and the future public security policy.
