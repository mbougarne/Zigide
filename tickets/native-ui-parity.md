# Native UI Parity

Use the maintainer's HTML prototype as the reference for the macOS workbench. Compare the same Arabic workspace and UI state at matching logical viewport sizes. Record the screenshots and native behavior for each pull request. Keep the native implementation in Zig and DVUI.

## Workbench

1. **File icon themes.** Port the Minimal line icons and Colorful badges as a saved User setting. Match file and folder classification, including Arabic filenames, and check the icons in the Explorer, open editors, tabs, breadcrumb, Quick Open, Search, and Problems. Verify a theme switch and relaunch.
2. **Activity bar and Explorer.** Match the Explorer, Search, and Extensions positions and the lower Welcome and Settings icons. Give Explorer real New File, Collapse Folders, and Refresh actions. Connect Welcome to native start and work-loop actions. Check Arabic filenames, create-only file behavior, and the effect of refresh on folder expansion.
3. **Layout and density.** Match the title bar, editor strip, sidebars, panel, and status bar. Compare type size and weight, control heights, padding, dividers, icon scale, and truncation. Check the docked and narrow-window layouts in light and dark themes.
4. **Settings.** Render Settings in an editor tab with searchable categories and User and Workspace scopes. Carry over supported settings and JSON file access. Wire the editor, ZLS, and appearance options to their owners, and label proposed options until they have working behavior.

## Navigation and tools

5. **Search and Outline.** Use the dedicated Search sidebar for the existing text and filename workflows. Add the remaining prototype controls for match options, include patterns, and replacement. Verify Arabic text and filename matches, result activation, and replace behavior. Match the Outline inspector with typed symbols, counts, Problems in File, and file details. Check connected and disconnected ZLS states.
6. **Extensions.** Build on the native Extensions catalog and Output link. Add package capabilities and supported lifecycle actions using the native supervisor and trust controls. Test a package that contributes Arabic diagnostics and verify an action after a supervisor failure.
7. **Integrated Terminal.** Provide an interactive shell with PTY-backed input, resize, scrollback, and session cleanup. Keep task output available as its own workflow. Verify keyboard behavior and Arabic text in a disposable Mac workspace.

Existing preview qualification gates remain recorded in the [preview readiness tickets](preview-readiness-and-audit.md).
