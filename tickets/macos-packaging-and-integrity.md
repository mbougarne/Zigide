# macOS Packaging and Integrity

- **Type:** Feature
- **Milestone:** 4 - Public Preview
- **Goal:** Produce a reproducible macOS arm64 application bundle and distributable artifact with verifiable integrity.
- **Architecture:** [Milestone 4](../docs/architecture/05-delivery-roadmap.md#milestone-4-public-preview), [Local data](../docs/architecture/04-data-safety-and-operations.md#local-data)

## ZIT-191: Define the Application Bundle Layout

- **Status:** Done
- **Priority:** P1
- **Estimate:** 1-2 days
- **Dependencies:** ZIT-089, ZIT-189
- **Description:** Define executable, resources, metadata, identity, icons, libraries, and data-location boundaries for the macOS bundle.
- **Acceptance criteria:**
  - [x] User settings, logs, recovery, extensions, and workspace state remain outside the bundle.
  - [x] Bundle identity and resource paths are stable and documented.

The [native bundle layout](../docs/macos-application-shell.md#bundle-layout)
records the executable, metadata, resources, and user data locations.
The packaging helper seals a fresh bundle. The app and headless commands
share a Zig resolver for profile paths.

## ZIT-192: Produce Final Application Assets and Metadata

- **Status:** Done
- **Priority:** P1
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-191
- **Description:** Add required icon assets, property metadata, version fields, and accessibility-facing product name for the candidate.
- **Acceptance criteria:**
  - [x] Assets render correctly at required scales without generated-path leakage.
  - [x] Metadata matches release version, platform, license, and actual capabilities.

## ZIT-193: Implement the Clean Release Build

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-191, ZIT-192
- **Description:** Add one documented command that produces the app bundle and archive from a clean checkout with pinned inputs.
- **Acceptance criteria:**
  - [x] Build succeeds on the target environment without unrecorded manual file edits.
  - [x] Artifact contains no debug-only resources, secrets, or local absolute paths.

## ZIT-194: Generate Checksums and Compare Reproducibility

- **Status:** Done
- **Priority:** P0
- **Estimate:** 1-2 days
- **Dependencies:** ZIT-193
- **Description:** Generate cryptographic digests and compare two clean builds under documented reproducibility conditions.
- **Acceptance criteria:**
  - [x] Checksum verification detects a modified archive.
  - [x] Nondeterministic differences are identified and either fixed or documented.

## ZIT-195: Evaluate Signing and Notarization

- **Status:** Done
- **Priority:** P1
- **Estimate:** 1-3 days
- **Dependencies:** ZIT-193
- **Description:** Determine whether signing/notarization can be completed and document the exact verified state without storing credentials.
- **Acceptance criteria:**
  - [x] Successful signing/notarization is verified end to end, or unsupported status is stated prominently.
  - [x] Credentials, certificates, and secrets never enter repository or agent records.

## ZIT-196: Test Install, Upgrade, Uninstall, and Bundle Integrity

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-193, ZIT-194, ZIT-195
- **Description:** Test archive verification, install, first launch, upgrade from a prior fixture, removal, user-data retention, and bundle inventory.
- **Acceptance criteria:**
  - [x] Removal does not delete user data unexpectedly.
  - [x] Bundle inventory matches dependencies, licenses, notices, and published integrity data.

## Verification

- **ZIT-192 and ZIT-193.** Built the 0.1.0 preview with the
  [clean release command](../docs/macos-packaging.md#build-from-a-clean-checkout)
  on macOS 27.0.1 arm64 with Zig 0.16.0 and Xcode 27.0. Verified the Zigide
  Launch Services name, version, icon sizes from 16 to 1024 pixels, bundled
  licenses, and arm64 executable and SDL3 library. Mach-O inspection confirmed
  the 14.0 deployment target. The generated inventory checks for unexpected
  files. The binary audit checks for debug sections, host library
  dependencies, and build paths.
- **ZIT-194.** Two independent clean checkouts of `d225bbe` produced the
  same archive SHA-256 and all 18 bundle file hashes on the same Mac.
  The archive digest was
  `d0a37dba7eb485347a75fed574bfc5322488329b2d1ffc4303a285f703b773a5`.
  The selected SDK was 27.0, CMake was 3.31.6, and librsvg was 2.60.0.
  Both the Zig verifier and `shasum` rejected an appended-byte fixture.
- **ZIT-195.** The ad-hoc seal verified before and after extraction and
  installation. The local Launch Services launches worked. Gatekeeper
  rejected the explicit distribution assessment. The test keychain reported
  zero valid signing identities. Developer ID signing and notarization remain
  unverified and the packaging guide states this at the top.
- **ZIT-196.** Installed the verified archive in a disposable applications
  directory, launched the 0.0.0 prior fixture and upgraded to 0.1.0. Both
  versions opened with the Arabic fixture file argument. The packaged app
  displayed the Zigide name. The settings, keybindings, recovery record,
  installed Arabic diagnostics extension and workspace files matched
  byte-for-byte after upgrade and after moving the app out of the
  applications directory. All 18 extracted bundle files matched the inventory.
