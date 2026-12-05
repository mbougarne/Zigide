# Editor Input, Rendering, and Accessibility

- **Type:** Feature
- **Milestone:** 1 - Dependable Editor
- **Goal:** Connect the text model to responsive rendering, complete text input, selection, clipboard, mouse, and accessibility behavior.
- **Architecture:** [Text model](../docs/architecture/02-system-architecture.md#text-model), [ADR-0004](../docs/architecture/decisions/0004-ui-toolkit-selection.md)

## ZIT-090: Implement Viewport Text Rendering

- **Status:** Done
- **Priority:** P0
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-048, ZIT-085
- **Description:** Render only visible lines plus bounded overscan from stable text snapshots.
- **Acceptance criteria:**
  - [x] Scrolling does not render or allocate proportional to the full document.
  - [x] Empty, long-line, mixed-width, and large-document fixtures render safely.

The viewport captures visible lines and three rows of overscan at each edge
from a single document version. Long rows use overlapping horizontal pages
bounded on UTF-8 scalar boundaries. The bounded-allocation fixture samples a
100,000-line buffer near its end. Moving the caret outside the current
horizontal page advances to its page.

## ZIT-091: Implement Text Measurement and Font Fallback

- **Status:** In Progress
- **Priority:** P0
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-090
- **Description:** Measure glyph runs, line heights, tabs, and fallback fonts through the chosen UI adapter.
- **Acceptance criteria:**
  - [ ] Measurement and rendered positions agree across representative Unicode text.
  - [ ] Missing glyphs use fallback without overlapping adjacent content.

DVUI supplies both measurement and drawing. The macOS adapter loads the
system Hiragino face for CJK rows and Kana composition. Broader script and
color-emoji coverage needs device review.

For Arabic and mixed-direction rows, the native Zig adapter uses Core Text
for contextual shaping, bidirectional layout, and coordinate mapping. A
native test exercises right-to-left caret order, mixed-script selection,
diacritics, Arabic-Indic digits, and bitmap rendering. The signed app was
exercised on the Mac with Arabic-AZERTY input in an Arabic-named file. The
saved UTF-8 matched the input bytes, and the original ABC layout was restored.
Mixed-direction keyboard motion and spoken VoiceOver behavior still need tests.

## ZIT-092: Map Screen Coordinates and Text Positions

- **Status:** In Progress
- **Priority:** P0
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-045, ZIT-091
- **Description:** Convert viewport coordinates to validated text positions and positions back to caret geometry.
- **Acceptance criteria:**
  - [ ] Mapping handles scrolling, tabs, scale changes, and clicks past line ends.
  - [x] No coordinate conversion creates a multibyte-splitting position.

## ZIT-093: Render Carets and Selections

- **Status:** In Progress
- **Priority:** P0
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-058, ZIT-092
- **Description:** Draw active/inactive caret and selected ranges without mutating selection state in the renderer.
- **Acceptance criteria:**
  - [ ] Visual geometry matches model positions across viewport changes.
  - [ ] Selection contrast and focus state remain perceivable.

## ZIT-094: Implement Keyboard Editing Commands

- **Status:** Done
- **Priority:** P0
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-016, ZIT-059, ZIT-074, ZIT-093
- **Description:** Route navigation, insertion, deletion, selection, undo, redo, save, and command shortcuts through commands and transactions.
- **Acceptance criteria:**
  - [x] Key events do not bypass command preconditions or edit validation.
  - [x] Core editing works with keyboard-only operation.

## ZIT-095: Implement Mouse Selection and Scrolling

- **Status:** In Progress
- **Priority:** P1
- **Estimate:** 2-4 days
- **Dependencies:** ZIT-092, ZIT-093
- **Description:** Handle click, shift-click, drag selection, wheel/trackpad scrolling, and autoscroll at viewport edges.
- **Acceptance criteria:**
  - [ ] Pointer gestures produce valid selection transactions.
  - [ ] Hover or drag cannot resize the editor layout unexpectedly.

## ZIT-096: Implement Clipboard Operations

- **Status:** Done
- **Priority:** P0
- **Estimate:** 2-3 days
- **Dependencies:** ZIT-059, ZIT-094
- **Description:** Implement copy, cut, and paste through a platform clipboard port with bounded text input.
- **Acceptance criteria:**
  - [x] Multiline Unicode text round-trips through clipboard operations.
  - [x] Cut and paste are reversible transactions and failures preserve content.

## ZIT-097: Implement IME Composition

- **Status:** Done
- **Priority:** P0
- **Estimate:** 4-7 days
- **Dependencies:** ZIT-091, ZIT-094
- **Description:** Handle marked-text update, replacement, commit, and cancellation without corrupting content or undo history.
- **Acceptance criteria:**
  - [x] Partial composition is not committed as independent typing transactions.
  - [x] Commit and cancel preserve valid selection and document state.

On the signed macOS build, Japanese Kana input generated marked text while
the committed accessibility value remained `left right`. Escape removed the
mark without a dirty indicator. With a reversed selection over `right`, a
fresh composition replaced the same selection with `かち` on Return. One
Command-Z restored the original text and a save preserved the original bytes.
The active input source was restored to ABC after testing.

The final signed build also verified starting another Kana composition
immediately after Escape, without switching input sources. The editor kept
Escape in input order and deferred the Cocoa reset until after key dispatch.
The second composition committed over the preserved selection and remained
one undo step.

## ZIT-098: Expose Editor Accessibility Semantics

- **Status:** In Progress
- **Priority:** P0
- **Estimate:** 4-7 days
- **Dependencies:** ZIT-087, ZIT-092, ZIT-094
- **Description:** Expose editor text, caret, selection, visible range, and editing actions to macOS accessibility APIs.
- **Acceptance criteria:**
  - [ ] VoiceOver can identify, read, select, and edit text around the caret.
  - [ ] Accessibility queries use stable snapshots and do not block input indefinitely.

The native accessibility tree exposes the editor as a multiline text input.
It reports committed visible rows, caret and selection. The adapter validates
selection offsets against the document identity and version that supplied them.
An accessibility selection followed by native multiline Unicode paste replaced
the expected bytes, and one undo restored the fixture. Spoken VoiceOver and
cross-display qualification remain open.

## ZIT-099: Verify Editor Latency, Input, and Accessibility

- **Status:** In Progress
- **Priority:** P0
- **Estimate:** 3-5 days
- **Dependencies:** ZIT-090, ZIT-093, ZIT-094, ZIT-095, ZIT-096, ZIT-097, ZIT-098
- **Description:** Run automated and target-device checks for rendering, typing, scrolling, clipboard, IME, scaling, keyboard, and VoiceOver behavior.
- **Acceptance criteria:**
  - [ ] Large-document and ordinary-input latency meet approved budgets or block milestone exit.
  - [x] Captured manual evidence names exact hardware, OS, toolkit, and known limitations.

Device evidence was captured on a Mac15,6 (arm64) with macOS 27.0.1 build
26A434 at 2× backing scale. The signed ReleaseSafe bundle used Zig 0.16.0,
the pinned DVUI build, SDL 3.4.14 Cocoa and AccessKit. The published evidence
covers Kana preedit, cancel, commit, undo, exact saved bytes, and accessibility
selection and paste. Visible-input and scroll timings require the approved
limits and measurement procedure in the [exit suite](../tests/dependable_editor/README.md#blocking-policy).
