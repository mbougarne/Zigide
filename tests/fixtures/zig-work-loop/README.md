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

To exercise the keyboard and VoiceOver build workflow, use a disposable
copy of this workspace. With `src/نص.zig` open, change the declaration to
introduce a type error.

```zig
pub const message: u8 = "مرحبًا من Zig ١٢٣";
```

Press Command-B and choose **Save and Build**. Confirm the exact tool and
working directory on first run. In **Build Output**, verify the failing
exit and the diagnostic on line 2. Press Command-Shift-M and Return to
open the diagnostic at line 2, byte 25. With VoiceOver active, use its
activation command on the focused button. Remove `: u8`, choose **Save
and Build** again, and verify that the build succeeds and the diagnostic
count clears. To check the saved-files choice, choose **Build Saved Files**
while the fix is unsaved. The build still sees the old on-disk contents
and the repair remains in the editor.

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

## ZLS lifecycle on macOS

In a disposable copy, open the **Language Server** panel. Choose ZLS 0.16.0
or let Zigide discover it, then use **Start ZLS** and verify **ZLS ready**.
Open the Arabic source and use **Check Document Symbols**. Append an unsaved
declaration such as `pub const native_probe = "تزامن من Zig";` and check
again. ZLS should report two symbols after seeing the edit. Save and close
the file and check the activity counters. Select **Stop ZLS** and verify
**ZLS stopped**.

The headless real-ZLS check covers the same document flow, cancellation,
deadline expiry, shutdown, and a single bounded restart.

```sh
zig build zls-spike -Dzls=/absolute/path/to/zls
```
