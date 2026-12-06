# macOS application shell

The opt-in macOS arm64 app uses DVUI, SDL3, and AccessKit from the accepted
[ADR-0004](architecture/decisions/0004-ui-toolkit-selection.md). The
existing `zigide` executable remains available for headless commands.

## Build and launch

With Zig 0.16.0, SDL3, and pkg-config installed, prepare the pinned dependencies,
build the app, and package it with the existing bundle helper.

```sh
python3 tools/prepare_ui_native.py --prepare-only
zig build native-shell -Dnative-shell --system .zig-cache/ui-packages -fno-sys=accesskit -Doptimize=ReleaseSafe
python3 tools/ui_spike.py bundle shell
```

Open `zig-out/ui-spike/Zigide.app`. The bundle contains SDL3 and the bundled
third-party notices. The packaging helper verifies the ad-hoc signature
before producing `Zigide.zip`. Distribution signing is a later release task.

The workbench uses the Ember palette. Command-P opens Quick Open for files,
and Command-Shift-P opens it in command mode. Use `>` for commands, `@` for
symbols in the active file, `#` for workspace symbols, or `:` followed by a
line number. The symbol modes use the running language server.

Explorer shows open documents and marks the active file in the workspace
tree. The editor shows a path breadcrumb, line numbers, and Zig syntax
colors. The tab strip offers Open File, Close, and Reload From Disk when
needed. The activity rail brings Explorer, Search, Problems, and Output
into focus. The toolbar runs or cancels Zig Build.
Output shows application messages and offers recovery records for inspection.
The status bar shows the document position and toggles the workspace panel.
F6 and Shift+F6 cycle Explorer, Editor, the visible panel, and Status. Hiding
the panel while it has focus returns focus to Editor.

Closing the window finishes the workspace close before hiding the application.
Activation restores the window. Quit follows the application's shutdown
ordering. A dirty workspace requires Save, Discard, or Cancel. A failed save
keeps the workspace open, and cancellation preserves the in-memory documents.
Recovery inspection distinguishes divergence, and restore opens an unsaved
buffer while keeping the workspace file on disk.

UI tasks post to a bounded application-thread queue. The native picker copies
its selection before returning from the system callback. The application
applies current results in a frame and drops any picker result from a closed
window. Settings are polled and focus loss wakes the recovery service. The
AppKit bridge is limited to activation, application hiding, and the startup
alert. File and editor state stay in the Zig application.

## Evidence and open checks

The arm64 target Mac was running macOS 27.0.1 with SDL3 3.4.14. The signed app
opened a disposable Zig file, rendered its contents and exposed the Explorer,
Editor, Output and Status regions through accessibility. Output could be
hidden and shown again. Zoom retained all four regions. Close cleared the
workspace and Quit exited the test application. The native smoke fixture
resizes the window and drives dirty close, cancellation, save, hide,
activation and quit. It verifies the saved bytes in a temporary workspace.

```sh
zig build check
zig build native-shell-smoke -Dnative-shell --system .zig-cache/ui-packages -fno-sys=accesskit -Doptimize=ReleaseSafe
```

The narrow smoke and the device session used one display scale. The fatal
adapter alert, display-scale transitions, and screen-reader announcement
order still need observation. The
[toolkit qualification notes](../tickets/ui-toolkit-spike.md#december-5-device-checks)
record the separate marked-text and VoiceOver observations.
