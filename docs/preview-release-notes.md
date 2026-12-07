# Zigide 0.1.0 preview release notes

**Draft.** Publication is on hold pending the
[preview readiness audit](preview-readiness-audit.md#publication-decision).
The release maintainer must link the selected commit, CI run and archive
digest from the audit before publishing.

Zigide is a macOS arm64 editor for Zig projects. The preview supports
workspace browsing, Arabic text and filenames, search, Zig build tasks,
ZLS integration, and out-of-process command and diagnostics extensions.

## Platform and tools

- The app targets macOS arm64 14.0 or newer. Device evidence was collected
  on macOS 27.0.1 (26A434). The packaging guide lists the build and
  verification tools. [macOS packaging](macos-packaging.md)
- The tested Zig and ZLS versions are 0.16.0. Zig and ZLS are supplied
  separately. Extension packages use manifest generation 1 and wire
  protocol 1.0. [Migration and compatibility](preview-versioning.md)
- The local development archive is ad-hoc signed. Developer ID signing,
  notarization and public distribution remain release items. Verify the
  ZIP digest, bundle inventory and seal against the selected release artifact.
  [Verify and install](macos-packaging.md#verify-and-install)

## Trust and limitations

Only run project tasks, language tools and extensions you trust. Zigide
restricts its host interfaces and runs extensions in separate processes.
These controls do not sandbox third-party executables. Use private
vulnerability reporting for security issues. [Security policy](../SECURITY.md)

ZLS can report a diagnostic without a document version. After edits,
rerun the build or language request to refresh the diagnostic before
navigating. Preserve the Recovery directory before upgrading or resetting
settings. [Troubleshooting](troubleshooting.md)

See the [Mac performance and accessibility results](preview-performance-and-accessibility.md)
and the [publication blockers](preview-readiness-audit.md#publication-decision)
for the current VoiceOver, performance, signing and audit status.
