# Troubleshooting the Zigide preview

## Find the failure

| Symptom | First check |
| --- | --- |
| macOS declines to open the app | Check the archive and bundle against the published checksums and review the signing status. Keep macOS security settings in place. [Packaging guide](macos-packaging.md#verify-and-install) |
| The build uses the wrong files | Confirm the workspace and executable in the build dialog. Choose **Save and Build** if your edits should be included. |
| Build fails, times out, or is cancelled | Read the Task channel in Output, then check Problems. Review the Zig tool path and build deadline before retrying. A timeout or cancellation stops Zigide's owned task, and compiler output can be partial. |
| ZLS cannot start | Open **Show Language Server**, open **Toolchain Settings**, and check both executable paths and versions. Choose arm64 Zig 0.16.0 and ZLS 0.16.0, then start ZLS in a trusted workspace. |
| A Problems row cannot navigate | Save or rerun the relevant build or language request after changes to the file. Zigide refuses stale ranges. ZLS 0.16.0 diagnostics can have an unverified location because the server omits the document version. |
| Extension command is missing or fails | Confirm the manifest and executable are in one package under the extension root. Reopen Zigide after changing installed packages. Inspect the Extensions channel, check protocol/platform eligibility, and stop the worker before trying again. [Extension author guide](extension-author-guide.md#verify-and-debug-a-package) |
| Edits are missing after a crash | Keep the recovery folder in place. Open Output and review the listed snapshots before changing the original file. Keep a copy of both the workspace file and snapshot if you need to investigate. |
| Settings or keybindings seem ignored | Review the active scope and file diagnostics. Back up the relevant JSON first, then reset one setting or move the suspect file aside with Zigide closed. Keep the backup until you confirm the reset helped. [Configuration reference](configuration-and-keybindings.md) |

## Local data

Zigide stores user files separately from the installed app.

| Data | Location |
| --- | --- |
| User settings and keybindings | `~/Library/Application Support/Zigide/settings.json` and `keybindings.json` |
| Recovery snapshots | `~/Library/Application Support/Zigide/Recovery/`. Snapshots can contain full document text and absolute paths. |
| User extensions | `~/Library/Application Support/Zigide/Extensions/`. An explicit development root can be set in `ZIGIDE_EXTENSION_DEVELOPMENT` before launch. |
| Source and workspace configuration | The folder you opened. Workspace settings live in `.zigide-settings.json` there. Zig builds may create `.zig-cache/` and `zig-out/` in the project. |
| Live workspace state and Output | The running app holds open tabs, selections and bounded Output. Launch diagnostics may also appear on standard error. |

Copy the file or subdirectory you plan to troubleshoot before making changes.
To reset a single setting use its **Reset** control in the corresponding
scope. When diagnosing a damaged JSON file, close Zigide, rename the file
with a backup suffix, and relaunch. Restore the original filename with
Zigide closed if you need your old settings back.

## Share a useful report

Include the Zigide version, macOS version, Zig and ZLS versions, expected and
observed results, and steps from a small disposable workspace. Copy the
shortest relevant Output or Problems excerpt. Raw build output, screenshots,
extension messages and recovery records may contain workspace names, home
paths, source text, tokens or credentials. Remove that material before
sharing. Use the [private security route](../SECURITY.md) for a security issue.
