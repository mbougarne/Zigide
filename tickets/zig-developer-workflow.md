# Zig Developer Workflow

The next product milestone is completing a real Zig workday in Zigide. Use the official Zig Language extension for VS Code as a reference for what developers can do with language support. Keep native Zigide workflows and the current Zig/DVUI shell.

## Interactive terminal

Open a terminal in the current workspace and run a shell with a real macOS pseudoterminal. Provide keyboard input, paste, resize, scrollback, and session cleanup. Keep Build, Test, and Run available as structured tasks. Verify that `zig build`, `zig build test`, and `git status` run in the workspace. Test an interactive program, interrupt it with Ctrl+C, and verify Arabic input and output. Close the terminal or workspace and confirm that the shell and its processes are cleaned up.

## Zig and ZLS setup

Discover the selected Zig compiler and a compatible ZLS, persist an explicit user override, and provide a clear recovery action when either executable is unavailable or incompatible. Verify the workflow from a fresh install, a project with a different toolchain, and a deliberate correction of an invalid executable path.

## Editing and navigation

Local highlighting covers offline and unsaved edits. ZLS semantic tokens add resolved types, parameters, and error tags and are bound to the synchronized revision. Enable Inlay Hints under Language Server in User Settings to display inferred types and argument names. The editor keeps hints separate from document text, selection, and copy. Test completion while typing, definition, references, rename, formatting, and diagnostic fixes in a workspace that imports a package. Use the Arabic sample for Unicode locations and edits.

## Daily workflow check

Open a Zig project, use the terminal, navigate into a dependency, make a change, format it, follow a compiler diagnostic, and run the tests. Verify the complete path on the supported Mac with the Arabic fixture and a second Zig project. Use the resulting gaps to prioritize debugger integration and further feature work.
