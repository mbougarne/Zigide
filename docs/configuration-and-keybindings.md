# Configuration and keybindings

Zigide reads JSON from these locations on macOS.

| Scope | Resource |
| --- | --- |
| User settings | `~/Library/Application Support/Zigide/settings.json` |
| Workspace settings | `.zigide-settings.json` at the workspace root |
| User keybindings | `~/Library/Application Support/Zigide/keybindings.json` |

An absent settings file is an empty layer. Workspace settings override user
settings for keys that accept workspace values. User settings override built-in
defaults. A changed key reports the edited layer and whether its effective value
or source changed. A workspace change clears the old workspace layer before
admitting results from the new one.

## Core settings

In the macOS app, open Settings with Command-Comma or the gear in the
activity rail. Select User or Workspace to change tab size, insert
spaces, font size, or the task timeout where permitted. The panel
shows the effective source, and Reset removes the selected layer's
override. Use Open JSON to edit the scoped file directly.

| Key | Type | Default | Accepted values | Editable scopes |
| --- | --- | --- | --- | --- |
| `editor.tabSize` | Integer | `4` | `1`–`16` | User, workspace |
| `editor.insertSpaces` | Boolean | `true` | `true`, `false` | User, workspace |
| `editor.fontSize` | Integer | `14` | `8`–`72` | User |
| `editor.minimap` | Boolean | `true` | `true` or `false` | User |
| `editor.wordWrap` | Boolean | `false` | `true`, `false` | User, workspace |
| `tasks.buildTimeoutSeconds` | Integer | `120` | `0`–`3600`, with `0` disabling the deadline | User, workspace |
| `workbench.iconTheme` | String | `"minimal"` | `"minimal"` for line icons, `"colorful"` for filled badges | User |

The build deadline applies to the next run. Cancel Build remains available
for tasks without a deadline.

Settings use flat, case-sensitive keys. JSON syntax, root shape, and file limits
are checked before admitting a layer. A well-formed object can still contain
unknown keys, wrong types, values outside the allowed range, or settings at the
wrong scope. Zigide reports those keys and applies the valid siblings. Repeating
a recognized key excludes that key from the layer. Malformed whole documents
keep the last usable layer until a valid replacement or deletion is observed.
Diagnostics identify the setting or binding entry and a one-based JSON location.

## Keybindings

User keybindings are a JSON array of objects with `key` and `command` strings.

```json
[
  {
    "key": "cmd+k cmd+s",
    "command": "zigide.configuration.inspectSettings"
  }
]
```

A key sequence contains one or two strokes. A stroke uses a key name such as
`s`, `1`, `f5`, `left`, or `comma`, with optional `ctrl`, `alt`,
`shift`, and `cmd` modifiers joined by `+`. Key and modifier names are
case-insensitive. Command IDs are case-sensitive namespaced IDs and bindings
pass no arguments.

An eligible single-stroke match dispatches immediately. When there is only an
eligible prefix, Zigide waits up to one second for the second stroke. A
nonmatching second stroke is evaluated as a new shortcut. Bare Escape cancels
the pending prefix if there is no matching two-stroke binding. The host can
clear a pending prefix on focus loss. For the same chord, later user bindings
have priority over earlier user bindings, followed by built-ins in declaration
order. Unregistered, disabled, or argument-requiring commands are skipped.
Invalid entries are reported independently. The built-in `cmd+comma` requests
the editable user settings resource.

## Inspection and editing

The headless executable runs the same configuration commands a host can
register with the application command registry.

```sh
zig build run -- zigide.configuration.inspectSettings
zig build run -- zigide.configuration.inspectKeybindings
zig build run -- zigide.configuration.editUser
zig build run -- zigide.configuration.editWorkspace .
zig build run -- zigide.configuration.editKeybindings
```

An optional last argument selects the workspace directory. Inspection lists
effective values and sources or bindings and conflicts. Edit commands return
the target path and current diagnostics to their caller so a host can open the
original text for repair. The headless executable prints this result.

The configuration service can poll the three resources at a 250 ms interval
while a host runs. Worker hosts can also read a versioned request using a
dedicated file adapter and deliver the result to the application thread. Results
issued before a newer read, a workspace change, or a save are discarded.
Configuration files are limited to 64 KiB and 256 top-level entries. Hosts
should use a file adapter with the same read limit.

Programmatic writes validate the proposed bytes and check the editor's base
stamp. Existing content with diagnostics must be explicitly repaired through
the document editor. The atomic writer uses a complete, synced replacement
before rename and checks for external edits. Its guarantees and limits are
documented in [Safe File I/O](safe-file-io.md). The native shell still owns
physical keyboard input, an editor surface, and watch-loop scheduling.

Run `zig build configuration-test` for the headless configuration and
temporary-file integration tests. The full suite also runs these tests.
