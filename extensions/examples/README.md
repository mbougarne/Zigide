# Zigide SDK examples

Both examples are standalone Zig 0.16 packages. They use the
[public extension SDK](../sdk/README.md) and install their manifest beside
the executable directory. Build each from its own directory on macOS arm64.

```sh
packages=$(mktemp -d)
packages=$(cd "$packages" && pwd -P)
(cd command && zig build --prefix "$packages/command")
(cd arabic-diagnostics && zig build --prefix "$packages/arabic-diagnostics")
```

Launch Zigide with `ZIGIDE_EXTENSION_DEVELOPMENT` set to the absolute
`$packages` directory. Open a workspace and use the Command Palette.
Review the package, executable, and requested permissions before approval.

- **Say Hello from Zig** displays a notification attributed to
  `example.hello`.
- **Inspect Arabic Text** reads the active document through the SDK. Open
  [نص.zig](../../tests/fixtures/zig-work-loop/src/نص.zig) from a copy of the
  [Arabic workspace](../../tests/fixtures/zig-work-loop/README.md).
  The Problems panel shows the warning **تم العثور على نص عربي**.
  Selecting that row selects the four UTF-8 bytes for `نص`. Use
  **Stop Extension · Arabic Diagnostics** to clear the owned diagnostics
  and output.

The examples keep the SDK as a relative package dependency at
`../../sdk`. Preserve that layout when copying these packages out of the
checkout, or point the dependency at a local SDK copy in your own project.
