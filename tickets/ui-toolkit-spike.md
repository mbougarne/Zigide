# UI Toolkit Spike

- **Type:** Feature
- **Milestone:** 0 - Foundations and Spikes
- **Goal:** Select the production UI strategy using IDE-grade input, accessibility, packaging, and performance evidence.
- **Architecture:** [ADR-0004](../docs/architecture/decisions/0004-ui-toolkit-selection.md)

## ZIT-034: Build the Shared UI Spike Scenario

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-005, ZIT-012
- **Description:** Define the same explorer/editor/panel scenario, document fixture, background result, measurements, and scoring weights for all candidates.
- **Acceptance criteria:**
  - [x] Candidate implementations are compared against identical required behavior.
  - [x] Correct input and accessibility carry more weight than visual novelty.

## ZIT-035: Spike Direct AppKit Integration

- **Status:** Done
- **Priority:** P0
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-034
- **Description:** Implement the shared scenario through Zig-to-AppKit integration and record binding and platform costs.
- **Acceptance criteria:**
  - [x] The scenario builds and bundles on macOS arm64 or documents the exact blocker.
  - [x] Toolkit types remain confined to the spike adapter.

## ZIT-036: Spike the Strongest Native Zig Toolkit

- **Status:** Done
- **Priority:** P0
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-034
- **Description:** Select the best-maintained candidate among the documented native Zig options and implement the shared scenario.
- **Acceptance criteria:**
  - [x] Exact version, license, maintenance evidence, and missing IDE capabilities are recorded.
  - [x] Build or behavior failures remain published evidence rather than being hidden.

## ZIT-037: Spike the System WebView Option

- **Status:** Done
- **Priority:** P1
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-034
- **Description:** Implement the shared scenario with WKWebView without bundling a browser runtime and measure the non-Zig surface.
- **Acceptance criteria:**
  - [x] Native/web boundary, packaging, startup, memory, and debugging costs are recorded.
  - [x] The scenario does not imply future webview extension support.

## ZIT-038: Verify Clipboard and IME Behavior

- **Status:** Blocked
- **Priority:** P0
- **Estimate:** 1-2 days per viable candidate
- **Dependencies:** ZIT-035, ZIT-036, ZIT-037
- **Description:** Test multiline Unicode clipboard and marked-text IME update, commit, and cancellation on the target Mac.
- **Acceptance criteria:**
  - [ ] Behavior is exercised manually and captured for every viable candidate.
  - [ ] Candidates that corrupt or prematurely commit composition are marked failed.

## ZIT-039: Verify UI Accessibility Behavior

- **Status:** Blocked
- **Priority:** P0
- **Estimate:** 1-2 days per viable candidate
- **Dependencies:** ZIT-035, ZIT-036, ZIT-037
- **Description:** Test labels, focus order, text exposure, selection reporting, and basic editing with VoiceOver.
- **Acceptance criteria:**
  - [ ] Results come from target-device inspection rather than documentation claims.
  - [ ] Missing accessibility primitives are scored as production costs.

## ZIT-040: Measure UI Performance and Packaging

- **Status:** Blocked
- **Priority:** P1
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-035, ZIT-036, ZIT-037
- **Description:** Measure startup, idle memory, large-document scrolling, background-result responsiveness, package size, and bundling complexity.
- **Acceptance criteria:**
  - [ ] Measurements identify hardware, build mode, fixtures, and limitations.
  - [ ] Each viable candidate produces a distributable bundle or an exact packaging blocker.

## ZIT-041: Score Candidates and Resolve ADR-0004

- **Status:** Blocked
- **Priority:** P0
- **Estimate:** 1-2 days
- **Dependencies:** ZIT-038, ZIT-039, ZIT-040
- **Description:** Publish the scored comparison and accept, reject, or supersede ADR-0004 with the selected production UI strategy.
- **Acceptance criteria:**
  - [ ] Source, versions, licenses, measurements, screenshots, and failures are linked.
  - [x] Production editor UI work remains blocked until an accepted ADR exists.

The decision component is recorded: Mourad selected DVUI on 2026-10-14 and
[ADR-0004](../docs/architecture/decisions/0004-ui-toolkit-selection.md) is Accepted.
ZIT-041 remains Blocked because its ZIT-038–ZIT-040 qualification prerequisites
are incomplete. The accepted direction does not claim that physical IME,
VoiceOver, performance or other unrun checks passed.

## Implementation evidence and remaining acceptance

The [shared contract, adapters and commands](../src/ui/spike/README.md) implement
all three candidates in one spike. ZIT-034–ZIT-037 are implemented and build on the
target Mac. The [ADR comparison](../docs/architecture/decisions/0004-ui-toolkit-selection.md#preliminary-scored-comparison)
records exact native pins, source-based selection, adapter costs and provisional
scores. All generated measurements, bundles and logs remain ignored build artifacts;
no milestone document is added.

ZIT-038 and ZIT-039 remain blocked: automated contracts and AppKit device inspection
exist, but physical Japanese IME and VoiceOver checks for every viable candidate do
not. The user initially chose the existing Arabic input source and silent/offscreen
tests, then added Japanese Kana input and authorized a brief qualification session.
The subsequent run was interrupted without completing manual evidence. Arabic/RTL
coverage is separate from marked-text composition. The computer-use transport
closed before the remaining inspections. Visible checks are deferred until an
uninterrupted, explicitly authorized review.
ZIT-040 has reproducible warm-launch, RSS, fixture-scroll, background and packaging
measurements; physical scrolling under input, display-scale changes, cold launches
and complete WebKit process memory remain unverified. The preliminary comparison
favored AppKit; Mourad subsequently selected DVUI as the accepted implementation
direction. ZIT-041 remains blocked on qualification prerequisites. Production
shell/editor feature tickets are still unimplemented. These gaps are not replaced
by the architectural choice, synthetic events or CI success.

## December 5 device checks

On macOS arm64 27.0.1 the signed DVUI spike exposed Explorer, its file and
search buttons, the editor text value, and Search Results through native
accessibility before and after zoom. VoiceOver was switched on for traversal
and verified off again afterward. The tool exposed the application controls
while VoiceOver was on. Spoken announcements and the complete VoiceOver cursor
order were not captured.

The Japanese Kana input mode was selected through the on-device keyboard
shortcut. The editor received Japanese characters. A Kana character still
appeared in the editor after Escape, so marked-text cancellation remains
unverified. The original ABC input source was restored and verified. The
interactive comparison of AppKit and WebView and display-scale transitions
remain outstanding. ZIT-038 through ZIT-041 retain their qualification status.
