# Preview versioning and migration

The macOS app and archive use the version in [build.zig.zon](../build.zig.zon).
Identify a preview build by its app version, full source revision and archive
SHA-256. Two archives can carry the same app version during development.
Use the archive and checksum files for the same build. The app version,
extension package version, manifest generation and wire protocol version
each have their own compatibility rules.

## Upgrade and rollback

Save open files, quit Zigide, and back up the data you will reuse before
replacing the app bundle. Verify the replacement using the
[packaging guide](macos-packaging.md#verify-and-install). Keep the prior
verified bundle and the matching backup for rollback. Quit the newer build
before restoring the older bundle and data. Back up current work separately
before restoring an older copy so edits made since the upgrade are retained.

| Data or interface | Upgrade, reset and rollback |
| --- | --- |
| User settings and keybindings | Keep the existing JSON files. Supported entries use the normal configuration rules. Fix entries reported by the app, reset one override in Settings, or move the affected file aside with Zigide closed. Restore the original file from backup to roll back. |
| Workspace settings and search rules | Keep `.zigide-settings.json` and `.zigide-search-ignore` alongside the workspace. Remove an override or rule explicitly to reset it. Save the original first if you need to roll back. Preserve workspace files and unsaved work separately. |
| Tabs, selection, task output and trust | Reopen the workspace and any files after quitting. The live session ends on exit. Confirm trust and tools again where the app prompts. Workspace build outputs and Zig caches can be regenerated. |
| Recovery snapshots | Keep the Recovery directory with the original profile. The preview reads generation 1. Retain unsupported or damaged records and use the build that produced them or a backup to recover the document. Review the recovered buffer before saving. |
| Installed extensions | Keep the package directories and restart to rediscover them. If a package is incompatible, move its directory outside discovery roots while Zigide is closed. Restore a previously verified package and reapprove its grants on rollback. |
| Extension manifests and wire protocol | The preview accepts manifest generation 1 and implements wire 1.0. Different protocol majors are rejected. For a matching major the selected minor is the lower advertised minor, subject to required capabilities remaining supported. Separate package SemVer identifies the extension release. |
| Language server | Select the compatible Zig and ZLS 0.16.0 toolchain for this preview. Language service state is rebuilt when the server and workspace reopen. |

Unknown settings and malformed files follow the
[configuration rules](configuration-and-keybindings.md). An unsupported
recovery record is reported for review and remains separate from the saved
workspace file. See the [profile locations](troubleshooting.md#local-data),
[recovery walkthrough](user-guide.md) and the
[extension compatibility fixtures](../extensions/v1/README.md).
