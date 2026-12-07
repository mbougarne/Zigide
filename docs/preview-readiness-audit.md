# Preview readiness audit

This review covers [ZIT-210–216](../tickets/preview-readiness-and-audit.md).
The release criteria are in the
[candidate checklist](preview-release-candidate-checklist.md#decide-whether-to-publish).
The [versioning policy](preview-versioning.md) covers persistence and
extension compatibility. [Draft release notes](preview-release-notes.md)
describe the candidate and its limits.

## Publication decision

**Hold.** The release maintainer can record a proceed decision once the
outstanding publication evidence is available for the same artifact.
The following checks also apply to subsequent candidates. The PR review
records the automated and on-device checks for the code in this phase.

| Priority | Finding and disposition | Owner ticket |
| --- | --- | --- |
| P0 | VoiceOver announcement, navigation and activation on the Arabic diagnostic remain open. The prior run identified a macOS window-sharing control during the remote test. Repeat on a Mac with direct VoiceOver interaction. | [ZIT-208](../tickets/performance-and-accessibility-review.md#zit-208-review-voiceover-behavior) |
| P0 | Required device evidence remains open for the full keyboard focus sweep, display backing-scale changes and visible input latency with tasks, watching and ZLS active. Measured Zig/native thresholds passed for the defined benchmark. | [ZIT-204–209](preview-performance-and-accessibility.md) |
| P0 | The local ad-hoc bundle passed signature verification. The earlier Gatekeeper distribution assessment declined it. Obtain and verify the approved distribution path before offering a general download. | [ZIT-195](../tickets/macos-packaging-and-integrity.md#zit-195-evaluate-signing-and-notarization) |
| P0 | The shipped AccessKit C notices cover the upstream library. Linked Rust crate and runtime notice coverage still needs a complete reconciliation against the pinned upstream build. | [ZIT-213](../tickets/preview-readiness-and-audit.md#zit-213-audit-licenses-and-third-party-notices) |
| P0 | A historical public trace contains an unrelated mounted-volume path. The audit records it in redacted form. Confirm the disposition of the original occurrence before qualification. | [ZIT-214](../tickets/preview-readiness-and-audit.md#zit-214-audit-public-ai-records-for-privacy-and-ip) |
| P0 | Final new-user sign-off needs evidence for each of install, recovery, language tooling, extensions and issue intake on the release artifact. Partial Mac and preflight evidence is recorded below. | [ZIT-190](../tickets/public-preview.md#zit-190-verify-the-clean-new-user-journey) |
| P1 | ZLS 0.16.0 can omit a diagnostic's document version. Treat its location as unverified and rerun a request or build after editing. Zig Build diagnostics supply the verified navigation path from this Mac check. | [Diagnostics guide](troubleshooting.md#find-the-failure) |

The ZLS limitation and workaround are in the draft notes for maintainer
review. This review grants no release exceptions.

## Mac candidate evidence

The local 0.1.0 Mac candidate was built from clean source
`e0b041b36d08c8c4e277bf67618b5c801dbe5d4f` with
`zig build macos-release -j2`. Evidence was collected on Apple silicon
running macOS 27.0.1 (26A434), with the macOS 27.0 SDK, Xcode 27.0,
Zig 0.16.0, CMake 3.31.6 and librsvg 2.60.0. The deployment target
is macOS 14.0. This candidate contains the native implementation in
the PR. The audit and ticket notes were added afterward.

| Check | Result |
| --- | --- |
| Integrity and install | The ad-hoc sealed ZIP SHA-256 is `e56f4e3bad7c4c4d1b3d358bdd964fdd1618f19cd623b4d4e00528aa2ca23f6a`. All 19 bundle digests and the seal verified after extraction into a disposable install directory. |
| Integrity regression | Verification rejected the changed archive member after its outer digest was recomputed. It also rejected a synthetic private workstation path in a metadata sidecar and reported the prefix without echoing the value. |
| First launch and Recovery | In an existing empty home, launch created private profile directories and the Recovery directory at mode 0700. The app found the unsaved Arabic test edit after a controlled interruption and restored it to an unsaved buffer. The original workspace file stayed byte-identical. |
| Arabic search, build and navigation | Workspace search found an Arabic phrase in `src/نص.zig`. The saved workspace tab size of six was applied. The intentional Arabic build error appeared in Problems and keyboard activation reached line 2, byte 21. Restoring the source produced a successful build, cleared Problems and left the fixture byte-identical. |
| Arabic language and extension fixtures | The automated preflight exercises the pinned real ZLS and the trusted Arabic extension contribution. The packaged device walkthrough here covers search, build, Recovery and diagnostic navigation. |

The archive used the locked DVUI revision, AccessKit C 0.23.0 and
SDL3 3.4.14. The published packaging evidence records the previous
install, upgrade, removal and reproducibility checks. Select and qualify
the release archive before distributable publication.
[Packaging evidence](../tickets/macos-packaging-and-integrity.md)

## Issue intake

The [bug form](../.github/ISSUE_TEMPLATE/bug_report.yml) requires reproduction
steps, expected behavior, actual behavior and environment. It asks reporters
to check the report and attachments for private data. Use the architecture
form for ADR changes. GitHub issues and private vulnerability reporting
were both enabled during this review. The public form and contact links
direct suspected vulnerabilities to the
[private reporting form](https://github.com/mbougarne/Zigide/security/advisories/new).

The following draft demonstrates the amount of detail a maintainer can
act on. It uses the disposable sample and contains an intentionally
illustrative report of a navigation failure. It stayed local.

| Field | Sample |
| --- | --- |
| Reproduction | Open a copy of the Arabic work-loop workspace. Add the documented Arabic compile error in `src/نص.zig`, save and build. Open the first Problems entry. |
| Expected | The editor opens `src/نص.zig` and places the caret at line 2, byte 21. |
| Actual | In this example the diagnostic appears but activating it leaves the caret on line 3. |
| Environment | Zigide 0.1.0, macOS 27.0.1 (26A434), macOS arm64, Zig 0.16.0. |
| Safe excerpt | `Error · Zig Build · src/نص.zig:2:21 · خطأ تشخيص عربي` |

## Redistribution inventory

The required file roster is enforced by the
[packager](../tools/macos_release.zig). Its verify command compares archive
members to the bundle, enforces the archive's file modes and checks the
sealed app. Names below are relative to `Zigide.app/Contents`.

| Distributed item | Provenance and notice |
| --- | --- |
| Zigide executable, Info.plist and app icon | Project ISC license in `Resources/LICENSE`. The ICNS is rendered from the repository's vector [icon](../src/ui/macos/Zigide.svg). |
| Zig code linked into the executable | Compiler distribution pinned to 0.16.0. The matching MIT notice is retained at `Resources/ThirdPartyNotices/Zig/LICENSE`. Zig is an external user tool. |
| DVUI and embedded font assets | The [DVUI pin](../build.zig.zon) supplies the MIT notice, Aleo, OpenDyslexic, PS Interceptor and Pixelify Sans font notices, and the Bitstream Vera and Hack notices under `ThirdPartyNotices/DVUI`. The bundle uses installed macOS fonts for Core Text fallback. |
| AccessKit C static library | The [0.23.0 release](https://github.com/AccessKit/accesskit-c/releases/tag/0.23.0) supplies MIT, Apache-2.0 and Chromium notices under `ThirdPartyNotices/AccessKit`. |
| SDL3 shared library | The pinned [SDL3 3.4.14 source](https://github.com/libsdl-org/SDL/blob/release-3.4.14/LICENSE.txt) supplies the zlib notice at `ThirdPartyNotices/SDL3/LICENSE.txt`. The bundle contains the relocated arm64 dylib in `Frameworks`. |
| OS frameworks, ZLS and extension examples | The app links SDK system frameworks by system load name. They remain part of macOS. ZLS and the SDK examples are separate user installs. |
| Signature metadata | Generated by macOS tooling for the sealed payload. It is part of the bundle and archive digest inventory. |

Rust diagnostics embedded in the binary identify the AccessKit core,
consumer and macOS crates, hashbrown, objc2 crates and uuid. The locked
arm64 macOS dependency tree also enumerates bitflags, foldhash and
objc-sys. The crate declarations list MIT, Apache-2.0 or zlib terms.
The upstream asset supplies AccessKit's notices. Match each linked crate
and the Rust runtime to its required notice in the final bundle. The
upstream macOS publishing job is identifiable and its detailed toolchain
log has expired. [Pinned Cargo lockfile](https://raw.githubusercontent.com/AccessKit/accesskit-c/0.23.0/Cargo.lock)
[Upstream macOS publishing job](https://github.com/AccessKit/accesskit-c/actions/runs/34162815459/job/101867938856)

## Public record and data review

The audit inspected reachable Git blobs and commit records, tracked files
and public conversation, research and command records. Automated checks
flagged private-key envelopes, common provider token shapes, literal
credential assignments, email-like text, local paths and internal URLs.
The checks report counts and categories. Review flagged matches against
the source and artifact before recording a disposition.

The historical mounted-volume reference is a private workstation path.
Its intended public meaning is that the maintainer used a local copy of
another editor for research. Apply the append-only
[trace policy](../agents/README.md#machine-history) to this correction.
Other path candidates were profile test fixtures or build-environment
references. Flagged trace email values matched existing public project
author metadata. Public traces mention model internals in educational
explanations or instructions about honest reporting. A keyword match
does not establish that a record exposes actual model internals.

Review future public attachments, archive sidecars and collected logs as
individual release inputs. The source tree currently contains the app's
vector icon as its tracked image asset. The verifier checks release
files for known local path prefixes and private-key envelopes. It does
not detect arbitrary secrets in screenshots, encrypted data or unused
text formats. Keep raw project logs and recovery records out of public
reports. The targeted scan found no candidate provider token, private-key
envelope or literal credential assignment in the reviewed Git material.
