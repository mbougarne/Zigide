# User, Extension, Security, and Contribution Documentation

- **Type:** Feature
- **Milestone:** 4 - Public Preview
- **Goal:** Publish verified instructions for users, extension authors, security reporters, and contributors.
- **Architecture:** [Extension model](../docs/architecture/03-extension-model.md), [Public development trace](../docs/architecture/04-data-safety-and-operations.md#public-development-trace)

## ZIT-197: Write the User Guide

- **Status:** Done
- **Priority:** P1
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-108, ZIT-196
- **Description:** Document install, open/edit/save/recover, search, build, ZLS, settings, keybindings, logs, extensions, and removal.
- **Acceptance criteria:**
  - [x] Every documented workflow is executed against the release candidate.
  - [x] Recovery and durability claims match tested guarantees exactly.

## ZIT-198: Write the Extension Author Guide

- **Status:** Done
- **Priority:** P1
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-182, ZIT-188
- **Description:** Document manifest, protocol, SDK, capabilities, permissions, examples, compatibility, limits, testing, and debugging.
- **Acceptance criteria:**
  - [x] Examples validate against final schemas and supported fixtures.
  - [x] The guide distinguishes protocol authority from SDK convenience.

## ZIT-199: Publish the Security Policy

- **Status:** Done
- **Priority:** P0
- **Estimate:** 1-2 days
- **Dependencies:** ZIT-146, ZIT-196
- **Description:** Document supported versions, private reporting, task trust, extension trust, data locations, logs, and non-sandboxed behavior.
- **Acceptance criteria:**
  - [x] A real monitored private reporting path exists before publication.
  - [x] Security wording distinguishes declaration, isolation, and enforced restriction.

## ZIT-200: Write the Contribution Guide

- **Status:** Done
- **Priority:** P1
- **Estimate:** 1-2 days
- **Dependencies:** ZIT-007, ZIT-189
- **Description:** Document setup, pinned toolchain, architecture/ADR rules, ticket workflow, tests, trace records, review, and licensing.
- **Acceptance criteria:**
  - [x] A clean-clone walkthrough completes with only documented prerequisites.
  - [x] The guide links the flat backlog and grouped work-package convention.

## ZIT-201: Write Troubleshooting and Data-Location Guides

- **Status:** Done
- **Priority:** P1
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-130, ZIT-144, ZIT-168, ZIT-196
- **Description:** Document ZLS, tasks, recovery, extensions, diagnostics, logs, configuration reset, and all local data locations.
- **Acceptance criteria:**
  - [x] Troubleshooting steps avoid destructive data removal by default.
  - [x] Log-sharing guidance explains redaction and sensitive data risks.

## ZIT-202: Validate Documentation End to End

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-197, ZIT-198, ZIT-199, ZIT-200, ZIT-201
- **Description:** Run user, extension-author, security-reporting, and contributor walkthroughs and validate links, commands, schemas, screenshots, and claims.
- **Acceptance criteria:**
  - [x] All local links and commands pass against the candidate.
  - [x] Screenshots and records expose no personal or confidential data.

## Verification

- **User guide.** Built and verified the 0.1.0 preview from clean source
  `532d520` on macOS 27.0.1 arm64. In the packaged app, opened the
  disposable workspace, found `نص.zig` by name and searched for saved Arabic
  text. Saved an intentional build error, navigated from Problems, repaired
  it, and saw the successful rebuild clear the problem. Chose ZLS 0.16.0 in
  the picker and followed **Go to Definition** into the Arabic source.
  After a controlled process interruption, **Restore to Editor** left the
  file bytes unchanged until **Command-S**. Removing the test bundle kept
  the profile and source files. [User guide](../docs/user-guide.md)
- **Extension guide.** Built and installed both standalone SDK examples into
  a disposable development root. Both manifests and the public protocol
  fixtures passed JSON Schema validation. In the app, the Hello example
  announced its owner, and the Arabic example added a warning. Activating
  the warning selected four UTF-8 bytes in `نص.zig`. Stopping the
  extension cleared the warning and its Output. [Extension author guide](../docs/extension-author-guide.md)
- **Security reporting.** Enabled repository private reporting, verified the
  public **Report a vulnerability** link, and confirmed that the maintainer
  could open and agreed to monitor Security Advisories. Walked the route
  without sending a test report. [Security policy](../SECURITY.md)
- **Contributor and troubleshooting guides.** Built the headless tool and
  ran the repository checks and pinned Arabic preflight on the Mac. All
  255 tests passed. Tested the Task and Extensions output controls,
  workspace setting reset, and a reversible settings-file reset in the
  disposable profile. Verified user keybinding inspection, ZLS version
  inspection, and extension catalog inspection. [Contribution guide](../CONTRIBUTING.md) · [Troubleshooting](../docs/troubleshooting.md)
