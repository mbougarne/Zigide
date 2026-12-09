# Zigide preview user guide

Zigide opens one local workspace folder at a time. The preview targets Apple
silicon Macs and uses Zig 0.16.0 and ZLS 0.16.0 for the examples below.

## Install and open a project

Use the [macOS packaging guide](macos-packaging.md#verify-and-install) to
verify the archive, extract it, and open `Zigide.app`. Check the
[distribution status](macos-packaging.md) before installing.

1. On Welcome, choose **Set Up Zig and ZLS** to check the executables. Close
   Settings and choose **Open Folder…**. Select a local Zig project, such as
   a disposable copy of the [Arabic work-loop sample](../tests/fixtures/zig-work-loop/README.md).
2. Open a file from Explorer, or press Command-P and enter part of its path.
   On the sample, try `نص.zig`. Command-S saves the active editor.
3. Press Command-Shift-P and choose **Find in Workspace**. Use **Names** for
   filenames and paths or **Text** for saved file contents. Search for
   `أهلًا` in **Text**, press Return, and open the matching line.

The editor prompts on close when there are unsaved changes. If a file changed
on disk, keep a separate copy of it before deciding whether to reload or
overwrite it. See the [file conflict rules](safe-file-io.md#conflicts-failure-context-and-recovery).

## Configure Zig and ZLS

Open **Settings → Toolchain** under **User**. Zigide searches the launch
PATH, then the usual Homebrew and local binary directories. The settings
show the version of each executable and whether it is ready. For this
preview use Zig 0.16.0 and ZLS 0.16.0.

Use **Choose…** to save either executable for future launches, **Use Automatic**
to clear its saved path, and **Recheck** after installing or replacing a tool.
Builds use the verified Zig executable. Starting ZLS also requires a verified
ZLS executable.

## Build and fix a problem

Press Command-B or choose **Run Zig Build** from the Command Palette. On the
first build in a workspace, review the Zig executable, working directory, and
arguments before approving. With pending edits, **Save and Build** writes the
changes first. **Build Saved Files** runs against the on-disk files.

Open **Problems** with Command-Shift-M. Select a diagnostic to move the
editor to the reported location when the location is still valid. Fix the
error, save, and build again. The **Task** channel in **Output** shows build
status. **Show Raw Task Output** reveals the retained compiler stream, which
can contain source excerpts and paths. There is a cancel control while the
build is running.

The [Arabic diagnostic walkthrough](../tests/fixtures/zig-work-loop/README.md#arabic-diagnostics-and-problems)
provides a deliberate compile error with Arabic text and an Arabic filename.

## Use the integrated terminal

Open a workspace and choose **View → Terminal** or **Open Terminal** from
the Command Palette. Zigide starts your login shell in the workspace folder.
Use Command-V to paste, Control-C to interrupt a foreground command, and
Shift-Page Up or the mouse wheel to look through scrollback. The terminal
follows the panel size. **Close Terminal Session** ends the session. Hiding
the panel keeps it running, and closing the workspace ends it.

## Navigate with the minimap

Click or drag the minimap to scroll through the active document. With the
minimap focused, use the arrow keys, Page Up, Page Down, Home, or End. The
**Minimap** setting under **Editor** controls its visibility. Enable **Word
Wrap** in the same section to fit long lines to the editor width. Saving,
search, and diagnostics still use the original source lines.

## Use ZLS

Click **ZLS stopped** in the status bar or choose **Show Language Server**
from the Command Palette. Use **Toolchain Settings** to review both executables.
In a trusted workspace, click **Start ZLS** and
wait for **ZLS ready**. ZLS may evaluate the workspace build configuration.

For a trusted workspace, the native executable can open a specific file and
start ZLS in the same launch. Use a workspace-relative path for the file.

```sh
zig-out/bin/zigide-native --workspace /path/to/zigide --file tools/production_text_summary.zig --start-zls
```

Enable **Inlay Hints** in Settings to display inferred types and argument names.
With **Suggest While Typing** enabled, suggestions appear as you enter a name
or type `.`, `->`, or `::` where supported. Use **Complete at Cursor** from the
command palette to request them on demand. Select a result with the arrow keys
and press Tab to insert it.

Pause over a symbol for its signature and documentation when the language
server provides it. A few common Zig keywords and built-ins also have built-in
help. Use **Show Hover Information** from the command palette for the symbol
at the caret.

Open `src/greeting.zig` in the Arabic sample, place the caret on `message`
in `arabic.message`, and run **Go to Definition**. Activate the result to
open `src/نص.zig`. The Language Server panel also offers **Stop ZLS**.
Follow the [sample's ZLS walkthrough](../tests/fixtures/zig-work-loop/README.md#zls-lifecycle-on-macos)
for completion, references, symbol search, and formatting.

## Use clangd for C and C++

When you first open a C or C++ file in a workspace, Zigide looks for clangd on
`PATH`. To select another installed copy, launch Zigide with
`ZIGIDE_CLANGD` set to its absolute path. A project's `compile_commands.json`
gives clangd the include paths, defines, and language standard used by the build.
See the [clangd project setup guide](https://clangd.llvm.org/installation#project-setup).

When **clangd ready** appears, suggestions and hover documentation use clangd.
Click the status item to stop or restart clangd. The Zig and ZON connection has
its own controls.

## Use rust-analyzer for Rust

Install the rust-analyzer component for your Rust toolchain and open the folder
containing your project's `Cargo.toml`. Opening a `.rs` file starts
rust-analyzer. Zigide checks `PATH` and the Cargo bin directory, including
`~/.cargo/bin` for a standard rustup installation. Set
`ZIGIDE_RUST_ANALYZER` to an absolute path to use a different copy.

When **rust-analyzer ready** appears, use the editor's completion, hover,
navigation, and inlay hints. **Problems** shows rust-analyzer diagnostics.
Rust syntax colors also work while the server is stopped.

Zigide uses rust-analyzer's built-in analysis and keeps automatic Cargo checks,
build scripts, and procedural macro expansion disabled. Run Cargo commands in
the integrated terminal when needed.

## Use gopls for Go

Open a Go module or workspace folder and then a `.go` file. Zigide starts
gopls from `PATH`, `GOBIN`, or your Go bin directory, normally
`~/go/bin`. Set `ZIGIDE_GOPLS` to an absolute path to select another
installation. See the [gopls installation guide](https://go.dev/gopls/).

When **gopls ready** appears, use **Complete at Cursor**, **Show Hover
Information**, **Go to Definition**, or **Format Document**. Diagnostics
appear in **Problems** with a **gopls** source filter. Go keywords, built-ins,
and types retain syntax colors while the server is stopped.

## Use SQLLens for SQL

Install `sqllens-language-server` and make it available on `PATH`, or set
`ZIGIDE_SQLLENS` to its absolute path. SQLLens uses Node.js. Opening a `.sql`
file starts the server and enables suggestions, hover and diagnostics in
Zigide. [SQLLens installation](https://github.com/NiclasOlofsson/sqllens-language-server#install-and-run)

Set the dialect and optional schema catalog in the workspace's
`.sqllens.json`. For example, `{"default":"postgres","schema":"schema.json"}`
uses PostgreSQL and reads table and column definitions from a local file.
SQLLens defaults to Databricks when no dialect is configured. Zigide runs
SQLLens with workspace plugin loading disabled.

## Recover edits and change settings

If Zigide finds a recovery snapshot after an interruption, choose **Show
Output** and use **Review recovery for…**. Read the recovery message and choose
**Restore to Editor** to open the snapshot as an unsaved buffer. Review the
buffer before saving. Treat the original file and recovery data as separate
copies. A recent edit can still be waiting for the snapshot worker when the
process exits. See the [recovery guarantees](crash-recovery.md#cadence-and-interruption).

Press Command-Comma for **Settings**. Choose **User** or **Workspace** and
review the effective setting before changing or resetting it. User
keybindings are read from `keybindings.json`. Use the
[settings and keybindings reference](configuration-and-keybindings.md)
for the file locations, supported keys, and chord format.

## Run an extension and remove Zigide

Install trusted native packages in
`~/Library/Application Support/Zigide/Extensions/`, with one immediate
subdirectory per package. Launch Zigide, open a workspace, and select a
contributed command in the Command Palette. Inspect the package, executable,
and requested capabilities before choosing **Trust and Run**. A native
extension runs with your account's permissions.

The [SDK examples](../extensions/examples/README.md) show a complete package,
including an extension that publishes an Arabic diagnostic. Use its **Stop
Extension** command to remove the worker's contributions.

Quit Zigide and move only `Zigide.app` to Trash to remove it. Keep the
[profile and workspace files](troubleshooting.md#local-data) if you plan to
reinstall or recover work.
