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

In a disposable copy, open the **Language Server** panel. Choose compatible tools in **Toolchain Settings**
or let Zigide discover them, then use **Start ZLS** and verify **ZLS ready**.
Open the Arabic source and use **Document Symbols**. Append an unsaved
declaration such as `pub const native_probe = "تزامن من Zig";` and check
again. ZLS should report two symbols after seeing the edit. Save and close
the file and check the activity counters. Select **Stop ZLS** and verify
**ZLS stopped**.

With ZLS ready, open `src/greeting.zig` and place the caret inside `message`
in `arabic.message`. Open the command palette with Command Shift P:

- **Show Hover Information** displays the Arabic constant next to the caret.
  Escape dismisses it.
- **Go to Definition** and **Find References** list workspace locations.
  Activate a row with Space. The definition selects `message` in `src/نص.zig`.
- Replace `message` with `me` and run **Complete at Cursor**. Type `mes` in the
  completion filter and press Return to apply the matching item. Undo restores
  the partial identifier.
- **Find Workspace Symbols** accepts `message` as the query. The row includes
  the symbol kind and the Arabic filename. **Show Document Symbols** works
  against the active document, including unsaved declarations.
- On the disposable formatting file, run **Format Document**. Command Z
  restores the original one-line function in a single step.

Navigation excludes external paths and symbolic links. A location whose file
changes or disappears after the results arrive is rejected when selected.
The results panel shows a maximum of 100 entries per request. Hover content
is displayed as literal text.

The headless check uses the same project and also covers cancellation,
staleness, deadline expiry, shutdown, and a single bounded restart.

```sh
zig build zls-spike -Dzls=/absolute/path/to/zls
```

## Arabic diagnostics and Problems

Open a disposable copy as a workspace. Put this declaration in
`src/نص.zig` and save the file.

```zig
pub const message = @compileError("خطأ تشخيص عربي");
```

- Run **Run Zig Build**. The **Task** channel in **Output** shows build
  status. **Show Raw Task Output** reveals the locally retained compiler
  stream, which can include source excerpts.
- Press Command Shift M to open **Problems**. The Zig Build error names
  `src/نص.zig` and shows the Arabic message. Press Space on its row to move
  the editor to the reported byte column.
- Start ZLS and change the declaration to `pub const message = ;` without
  saving. The saved build location becomes stale and ZLS reports an error
  for the unsaved buffer. Use the source and severity filters in Problems.
- Restore the original Arabic declaration. Verify the live error clears.
  Save, rebuild, and check that the build problem clears too.

ZLS 0.16.0 publishes diagnostics without a document version, so its messages
appear with an unverified location. Versioned servers can supply a range
that Zigide validates against the synchronized document snapshot.
