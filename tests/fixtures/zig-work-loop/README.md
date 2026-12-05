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

In Zigide, open **Search** and enter `أهلًا`. Open the result in
`src/نص.zig` and check the selected word in the editor. Choose **Build**
and review the executable and working directory on the first run.

To reproduce a compiler error, append the following line to the Arabic
file in a disposable workspace, save it, and build again.

```zig
comptime { @compileError("ZIT-107 Arabic work-loop proof"); }
```

Open the matching **Problems** entry. The caret lands at line 3, byte 12.
Undo the edit, save, and build again. The build succeeds and the problem
disappears. Use **Output** to inspect the compiler's original context.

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

The ZLS and file-watching portions of the journey have separate acceptance
in ZIT-108 and its dependency tickets.
