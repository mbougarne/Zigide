# Build and verify the macOS preview

**Distribution status**. The preview build is ad-hoc signed for local use.
Developer ID signing and Apple notarization remain unverified. Use these
artifacts on a development Mac where local policy permits them. Public
publication requires the [release-candidate decision](preview-release-candidate-checklist.md#decide-whether-to-publish).

## Build from a clean checkout

Use an arm64 Mac with Xcode selected, Zig 0.16.0, CMake, pkg-config, and
librsvg. The release tool uses Xcode and macOS utilities to link, build the
icon, sign and archive the app. The build fetches pinned DVUI, AccessKit and
SDL3 inputs, verifies their hashes, and builds SDL3 locally. It takes the
application version from [build.zig.zon](../build.zig.zon). The SDL3
source checksum is published with the [SDL3 3.4.14 release assets](https://github.com/libsdl-org/SDL/releases/expanded_assets/release-3.4.14).

```sh
zig build macos-release -j2
```

The default output is `zig-out/macos-release`. Pass a different new directory
after `--` to keep a previous result. The builder stages its work and publishes
the output directory only after verification.

| Output | Purpose |
| --- | --- |
| `Zigide.app` | arm64 app with the developer-tools category and the Zigide icon |
| `Zigide-0.1.0-macos-arm64.zip` | Archive containing the app |
| `SHA256SUMS` | SHA-256 of the complete ZIP |
| `BUNDLE-SHA256SUMS` | Sorted SHA-256 inventory of the app files, including signatures and notices |
| `BUILD-INFO.txt` | Source revision, checkout status, toolchain, dependency pins, and signing state |

The [bundle layout](macos-application-shell.md#bundle-layout) documents the
resource and profile paths. The build compares the archived files with the
audited bundle, checks for local build paths and private-key envelopes in
the bundle and sidecars, checks linked libraries and verifies the ad-hoc
seal. The release tool removes known
upstream AccessKit build-home prefixes from embedded source diagnostics
before signing. The deployment target is macOS 14.0.
Check the [packaging evidence](../tickets/macos-packaging-and-integrity.md)
for the macOS version actually exercised.

## Verify and install

Get the checksum files from the same trusted distribution source as the archive.
In the download directory, verify the ZIP before extracting it. Then verify its
contents and signature before moving the app into an applications directory
you control.

```sh
shasum -a 256 -c SHA256SUMS
ditto -x -k Zigide-0.1.0-macos-arm64.zip .
shasum -a 256 -c BUNDLE-SHA256SUMS
codesign --verify --deep --strict Zigide.app
```

Open the app using the normal macOS launch flow. A policy refusal should be
recorded against the candidate and the tested Mac. For an upgrade, quit the
app and replace the previous `Zigide.app` with the verified new bundle, then
launch again. To uninstall, quit and move only the app bundle to Trash.
The [user-data locations](macos-application-shell.md#user-data) remain
available for a later installation. Workspace files stay in their folders.
Use the [preview migration policy](preview-versioning.md) for settings,
recovery and extension rollback.

On a development checkout, the same integrity checks can be repeated on the
generated app and archive together.

```sh
zig build macos-release -- verify zig-out/macos-release
```

## Compare two builds

Use two clean checkouts of the same revision and match the architecture,
macOS build, SDK, Xcode, Zig, CMake and librsvg versions. Compare the two
`SHA256SUMS` files first, then `BUNDLE-SHA256SUMS` to identify any differing
item. The release ZIP uses sorted entries, fixed timestamps and permissions,
and excludes extra ZIP metadata. `BUILD-INFO.txt` lives beside the archive.
Report differences alongside these conditions. A successful same-Mac
comparison does not cover different SDKs or tool versions.

## Packaging smoke checks

On the target Mac, verify that the Finder icon and the application name appear
at the expected sizes. Use a disposable user profile or test account to run
first launch, upgrade from the previous packaging fixture, and uninstall.
Compare the settings, keybindings, recovery files, installed extensions, and
workspace bytes before and after the upgrade and removal. Verify the archive
and ad-hoc seal again after relocation.

Keep the [Arabic work-loop fixture](../tests/fixtures/zig-work-loop/README.md)
in the Mac check. Open the packaged app on an Arabic path and use a disposable
sample to check rendering, search, build diagnostics and repair. The
[extension preflight](../tests/extension_minimum/README.md#runnable-preflight)
also checks the exact Arabic Zig output, real ZLS and extension diagnostics.
The broader [release-candidate checklist](preview-release-candidate-checklist.md)
owns keyboard, VoiceOver and full new-user qualification.
