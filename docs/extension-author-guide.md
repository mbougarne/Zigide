# Author a Zigide native extension

The public [v1 protocol](../extensions/v1/README.md), its manifest and RPC
schemas, and its compatibility fixtures define the contract. The
[Zig SDK](../extensions/sdk/README.md) provides a convenient implementation
of that contract and a deterministic test transport.

## Build and try an example

Use macOS arm64 and Zig 0.16.0. From the repository root, build both examples
and launch the packaged app with their development root. Replace the app path
with the verified `Zigide.app` from the [packaging guide](macos-packaging.md).

```sh
packages=$(mktemp -d)
packages=$(cd "$packages" && pwd -P)
(cd extensions/examples/command && zig build --prefix "$packages/command")
(cd extensions/examples/arabic-diagnostics && zig build --prefix "$packages/arabic-diagnostics")
open -n -a /absolute/path/to/Zigide.app --env "ZIGIDE_EXTENSION_DEVELOPMENT=$packages"
```

1. Open a disposable copy of the [Arabic Zig workspace](../tests/fixtures/zig-work-loop/README.md).
   Open its `src/نص.zig` in the editor.
2. In the Command Palette, run **Say Hello from Zig**. Review the executable
   and requested capabilities, approve it, and look for the notification.
3. Run **Inspect Arabic Text** and review and approve that package. Select
   **تم العثور على نص عربي** in Problems to select the matching `نص`
   in the editor. Check the Extensions channel in Output and use **Stop
   Extension · Arabic Diagnostics** to clear the worker's contributions.

## Package and negotiate

Keep `zigide-extension.json` in the package root beside `bin/`. Choose a
stable package ID, a package version, and the protocol range you support.
Executable packages provide a `macos-arm64` entrypoint at a relative path.
Use a regular executable file inside the package. Each command ID belongs
under the package ID. An `onCommand` event can start the approved worker
when that command is invoked.

Declare the IDE capabilities the worker needs. Put only mandatory grants
in `requiredPermissions`. The host verifies the accepted grants against
the offered grants and applies them to each request. Opening a workspace
or indexing a manifest does not approve execution. The worker itself runs
with the local account's permissions. See the
[trust boundary](architecture/03-extension-model.md#version-1-trust-boundary).

Initialize using the negotiated protocol and accepted grants. The v1.0
host rejects incompatible major versions and supports compatible optional
metadata. Keep stdout for framed RPC and use granted output for user-facing
messages. Respect the [wire and contribution limits](../extensions/v1/README.md)
and check cancellation in long work. Use byte ranges of the document revision
supplied by the host. The [SDK ownership guide](../extensions/sdk/README.md#ownership-and-cancellation)
describes how to retain data beyond a handler.

## Verify and debug a package

```sh
(cd extensions/sdk && zig build test)
zig build extension-compatibility-test -j2
zig build run -- zigide.extensions.list "$packages"
```

The repository compatibility check covers the shipped manifests, valid and
invalid fixtures, negotiation, and real extension startup and cleanup. Use
the catalog's rejection reason to fix missing, duplicate or incompatible
packages. Diagnose a running worker in the Extensions Output channel.
After changing a binary, restart Zigide to refresh the catalog and approve
the updated worker. For further details see the
[extension verification suite](../tests/extension_minimum/README.md).
