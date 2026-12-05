# Zig Work Loop sample

Open this directory as its own Zigide workspace. Use Zig 0.16.0 and ZLS
0.16.0. The fixture has no package dependencies and builds offline.

Run the baseline from this directory.

| Action | Expected result |
| --- | --- |
| `zig build` | Installs `work-loop-sample`. |
| `zig build test` | Checks the Arabic and English greeting bytes. |
| `zig build run` | Prints `أهلًا من Zig ١٢٣` followed by LF. |
| `zig build -Dfail-build=true` | Fails at the explicit compile error in `src/main.zig` with `ZIT-107 intentional work-loop fixture failure`. |
| `zig build` again | Succeeds after removing the deliberate failure option. |

Open `src/main.zig` and find the definition of `welcome` in
`src/greeting.zig`. Find its references in the entry point and both test
assertions. Trigger completion after `greeting.` or at the locale argument.
The Arabic path `src/نص.zig` is referenced from `src/greeting.zig`. A literal
search for `أهلًا` in the Zig source finds the definition and its test
expectation. Create an unsaved copy of a file with that Arabic basename to
exercise navigation without changing the fixture.

For a formatting check, copy `format-input.txt` into a disposable
`format-example.zig` file. Formatting places the return statement on its own
indented line and preserves the value `42`. Creating, renaming, and deleting
that disposable file also supplies file-watch events.

This sample is the starting point for the in-app Zig Work Loop. The CLI
baseline exercises fixture behavior. Search, task cancellation, ZLS recovery,
and Problems integration have separate acceptance in ZIT-108.
