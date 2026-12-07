# Preview performance and accessibility review

The target is a macOS arm64 development Mac. Use the packaged preview for
keyboard, VoiceOver, IME and layout checks. Use a disposable user profile and
the [Arabic work-loop workspace](../tests/fixtures/zig-work-loop/README.md)
for device checks. Save the app version, source revision, Mac model, OS build,
toolchain, scale, and changes made to input sources or assistive settings.

## Benchmark cases and thresholds

The maintainer approved the existing
[production text checkpoints](../src/text/production-budgets.md#proposed-gates-and-results)
as preview gates on December 7, 2026. Run that suite in ReleaseFast. It includes
4 KiB, 256 KiB, 4 MiB, 4 MiB single-line, and mixed-width UTF-8 fixtures,
1,024 sustained replacements, and lookup after fragmentation. Peak
requested allocations and process RSS measure different quantities.

The maintainer also approved the following target-Mac thresholds for the
defined native samples. Missing or failed release evidence is tracked
separately from PR CI.

| Measurement | Approved threshold | Operation and sample count |
| --- | --- | --- |
| Native first draw | ≤750 ms | Process entry to first draw recording, one first process and four warm processes |
| Workspace and 4 MiB editor open | ≤250 ms | Open a generated workspace and file through the native host and record the resulting frame, five runs |
| Native edit and scroll work | p95 ≤33.4 ms per operation | Alternating Unicode insert and undo with viewport reveal, after one warmup of each, 31 times per operation per run |
| Native workbench RSS | ≤256 MiB | Current process RSS after first draw, at least one second of idle, file open and final measured frame, five runs |
| Native clean shutdown | ≤500 ms | Quit request through native event loop return and workbench teardown, five runs |
| Workspace text search | ≤500 ms | Find an Arabic marker near EOF of a generated 256 KiB file while editing and revealing lines in the large file, five runs |

The native synthetic file is 4 MiB, with a 16 KiB comment at the top and
many short lines containing Arabic, combining marks, Latin and CJK text.
The 256 KiB search fixture uses the same line pattern and stays within
the workspace search per-file limit.
The profile is a ReleaseSafe development build using a hidden native
Metal window. Its timers stop after workbench draw recording. Presentation,
GPU completion and keyboard-to-photon latency require separate evidence.
Process repetitions leave system caches alone. The first measured process
is a fresh launch, rather than a measurement after a device reboot.
Use nearest-rank p95 and retain the count, median and maximum.

## Commands

With the [native development dependencies](macos-application-shell.md#build-and-launch)
prepared, retain five runs. The first edit and first scroll in each run
are labeled sample zero and are excluded from the p95.

```sh
for run in 1 2 3 4 5; do
  zig build preview-native-benchmark -Dnative-shell \
    --system .zig-cache/ui-packages -fno-sys=accesskit -Doptimize=ReleaseSafe -j2 \
    > ".zig-cache/preview-native-$run.log" 2>&1 || break
done
zig build production-text-benchmark -Doptimize=ReleaseFast -j2 -- .zig-cache/preview-text.csv
zig build production-text-summary -Doptimize=ReleaseFast -j2 -- \
  .zig-cache/preview-text.csv .zig-cache/preview-text-summary.csv --check-budgets
zig build workspace-test -Dpreview-service-timings -Doptimize=ReleaseSafe -j2
zig build zls-spike -Dpreview-service-timings -Doptimize=ReleaseSafe -j2 \
  -Dzls=/absolute/path/to/pinned/zls
```

The raw native rows are `preview,metric,sample,elapsed_ns,resident_bytes`.
Store machine observations under ignored `.zig-cache/` paths. Publish
summary data and any release blocks with the reviewed revision.

The optional service timings reuse the real task subprocess, filesystem
watcher, and ZLS fixtures. They record first task output, completion,
cancellation, timeout, task reuse, file-event delivery, ZLS startup,
Arabic symbols, cancellation and restart. Task and watch times range from
the adapter call to the test observing the result. The watch samples do
not time Explorer reconciliation. Service fixture times are diagnostics
rather than visible-input latency and use the existing bounded deadlines.

## December 7 target-Mac results

Apple M3 Pro (Mac15,6), 18 GiB RAM, connected to power, macOS 27.0.1
(26A434), aarch64. Zig and ZLS 0.16.0, SDK 27.0, SDL 3.4.14. The
packaged 0.1.0 arm64 release was first checked from
`416a826e4cbfabbd45b53ca8f71aef3f1641d447`. Keyboard, VoiceOver and
Kana were retested from `bd166d46dff60f9930a73b7d2ddc565564a7b673`
with the final Zig instrumentation. The test window used a 2× backing scale
and started at the default content scale.

All measured native thresholds passed. The first process took 257.35 ms
to record its initial workbench draw. The other processes took 132.06 to
150.24 ms. The earlier
[UI toolkit spike](architecture/decisions/0004-ui-toolkit-selection.md#spike-implementation-and-decision-gate-2026-10-13)
used different adapters, fixtures and timing bounds. Its committed record
has no like-for-like numeric baseline for this measurement.

| Native measurement | Samples | Minimum | Median | p95 | Maximum |
| --- | ---: | ---: | ---: | ---: | ---: |
| First workbench draw (ms) | 5 | 132.06 | 139.15 | 257.35 | 257.35 |
| Workspace and file open (ms) | 5 | 25.03 | 29.32 | 36.25 | 36.25 |
| Edit and draw (ms) | 155 | 2.12 | 3.16 | 5.66 | 7.26 |
| Undo, viewport reveal and draw (ms) | 155 | 2.20 | 2.92 | 5.59 | 6.20 |
| Workspace search during edits (ms) | 5 | 24.68 | 27.10 | 33.55 | 33.55 |
| Native shutdown (ms) | 5 | 38.85 | 41.57 | 45.88 | 45.88 |

Maximum process RSS was 93.28 MiB at first draw, 94.53 MiB at idle,
111.22 MiB after opening the workspace and 118.06 MiB after the final
measured frame. These samples cover the Zigide process. A cold-cache
launch after restarting the Mac remains open.

The production text summary passed all thresholds across its 85 groups.
The 4 MiB many-line file opened in 6.66 ms p95. Its sustained replacement
was 0.169 ms p95 and the two-edit batch was 5.206 ms p95. The 4 MiB
single-line sustained replacement was 9.792 µs p95. The many-line
fragmented offset-to-position lookup was 0.125 µs p95. Peak requested
allocation for the 4 MiB many-line file with four snapshots was
23,805,768 bytes. No performance exception was requested.

| Service diagnostic (three samples each) | Median (ms) | Maximum (ms) |
| --- | ---: | ---: |
| Task first streamed output | 7.43 | 185.75 |
| Task output and successful completion | 33.49 | 218.13 |
| Task cancellation and process cleanup | 319.48 | 319.87 |
| Task timeout and process cleanup | 347.83 | 348.99 |
| Task failure observed | 16.06 | 16.68 |
| Task reuse after failure | 16.00 | 16.64 |
| Create event delivered | 142.76 | 147.41 |
| Rename event delivered | 130.52 | 137.77 |
| Delete event delivered | 125.14 | 138.64 |
| ZLS startup | 184.75 | 358.09 |
| ZLS first Arabic document symbols | 7.31 | 7.54 |
| Client-side ZLS cancellation | <0.01 | 0.01 |
| ZLS crash and supervised restart | 637.56 | 661.93 |

The restart interval includes supervision and startup. Cancellation
measures the client accepting cancellation. Workspace search overlapped
the edit and viewport workload. Watcher delivery and task and ZLS
activity were checked independently. Visible input latency with those
services active and Explorer reconciliation timing still need measurement.

## Packaged Arabic sample

| Check | Procedure and observation |
| --- | --- |
| Keyboard | Use Command-P and Return to open `src/نص.zig`. Replace the source with an Arabic `@compileError`, use Command-B and Tab to select Save and Build, then use Command-Shift-M and Space to open the problem. The caret moved to line 2, byte 21. Restore the source and rebuild. The build succeeded and Problems cleared. |
| VoiceOver diagnostic | Enable VoiceOver and open Problems on a fresh Arabic build error. The macOS accessibility tree exposed severity, source, Arabic path, and message. The activation attempt with VoiceOver enabled moved the caret on the first package. The final package also navigated with the same synthetic key combo while VoiceOver was off. That control makes the activation evidence inconclusive. Test actual VoiceOver navigation, activation and announcements before qualification. |
| Kana IME | Select the enabled Japanese Kana input source, open the source editor and enter marked text on the empty third line. Escape removed the visible composition, left the caret at line 3, byte 1 and kept the file clean. Compose again and commit with Return. A single `た` was committed, the caret moved to byte 4 and Undo restored the clean buffer. |
| Scaling and fallback | With all 107 source bytes selected, increase content scale twice using Command-Equals. The selection stayed at 107 bytes. The mixed Arabic and Latin text, line numbers and panel headings remained readable without overlapping. Problems filters collapsed at the larger scale. Return to the original content scale with Command-Minus. Kana and mixed-width rendering were visible at the default scale. A change in display backing scale and fallback across additional fonts still need device verification. |

The keyboard loop used clipboard data for the Arabic fixture. Kana was sent
through the Mac keyboard event path. VoiceOver returned to Off, the input source
returned to ABC, and the Arabic fixture was restored byte-for-byte. For a
complete VoiceOver pass, verify announcements, order and activation separately
across Explorer, Quick Open, editor and selection, Problems, actionable errors
and status. Apple documents the
[VoiceOver navigation commands](https://support.apple.com/en-ae/guide/voiceover/cpvokys01/mac)
and [Japanese input method](https://support.apple.com/en-mt/guide/japanese-input-method/jpim10265/mac).

The outstanding device checks and latency measurements remain preview
qualification work under
[ZIT-204–209](../tickets/performance-and-accessibility-review.md#zit-204-measure-startup-and-memory).
The [release-candidate checklist](preview-release-candidate-checklist.md)
requires that evidence before publication.
