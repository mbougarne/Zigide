# Zigide extension protocol 1.0

This is the wire and package contract for the version 1 native extension host.
The [manifest](manifest.schema.json) and [RPC](rpc.schema.json) schemas specify
JSON shape. This document also specifies byte limits, cross-field checks,
state, and filesystem rules. The [fixtures](fixtures.json) and
[compatibility cases](compatibility.json) exercise the public contract.
Discovery, supervision, and the SDK use this contract as they are implemented.

The [standalone Zig SDK](../sdk/README.md) and its
[command and Arabic diagnostics examples](../examples/README.md) use this
contract over standard I/O.

## Package manifest

Read UTF-8 JSON from `zigide-extension.json` at the root of an approved local
package. Limit the file to 64 KiB before parsing and reject a BOM, duplicate
object keys, more than 24 nested containers, or invalid JSON. JSON Schema
lengths count Unicode scalars. Manifest paths also have a 1,024 UTF-8 byte
limit. Package and diagnostic labels must be presented as literal text.
Distinguish `manifestVersion: 1`, the package's SemVer `version`, and the
`protocol` object defined by [ADR-0005](../../docs/architecture/decisions/0005-extension-protocol-version.md).

An extension with declarative language metadata can omit `entrypoints`.
Executable contributions require a selected entrypoint. An executable
package declares at least one activation event. A package may contribute
commands, keybinding defaults for its own commands, language metadata, and
task providers. Each command, provider, and language ID must be unique within
its category. Command and provider IDs start with the exact package ID and a
dot. Keybindings reference an own command and parse as a single Zigide chord.
User and workspace settings retain their higher precedence. Language
filenames are basenames and an extension starts with a dot. Declarative
indexing launches no processes.

`onCommand:<id>` must reference a contributed command. Dispatch of a code
command requires its owner's matching activation event or an already active
owner. `onLanguage:<id>` can refer to a built-in or contributed language.
`onStartup` requires an explicitly approved startup policy. Merely opening
a workspace or finding a manifest cannot approve execution. Task-provider
queries are available to active owners.

`permissions` lists requested IDE capabilities. `requiredPermissions` is a
subset whose absence prevents activation. Optional unknown capability tokens
are valid declarations and receive no grant. Executable commands and task
providers require declarations of `commands:execute` and `tasks:provide`
respectively. Optional `metadata` is an ignored bag of bounded scalar
`x-*` fields. The schema closes all other objects.

## Entrypoints and resources

Version 1.0 launches only `entrypoints["macos-arm64"]`. Other recognized
platform names can be added by a later host. Unknown selectors are ignored.
A package with executable code and no current platform entry is unavailable.
There is no platform fallback.

The manifest, executable, and workspace-relative resources use literal UTF-8
paths with slash separators. Reject empty, absolute, drive-qualified,
traversing, backslash-separated, and control-character paths. Dot segments,
empty segments, and trailing slashes are invalid. Apply the same rules to
workspace resource paths. Percent encodings have no special meaning.

Resolve the package from an approved location. Open and walk from the
validated root without following symbolic links, including the manifest,
intermediate components, and executable leaf. Require containment in the
same package with a regular executable leaf. Reject missing files, link
targets, directories, files without execute permission, and Mach-O binaries
that cannot run natively on arm64. A universal binary may include an arm64
slice. Recheck identity, containment, and executable eligibility immediately
before launching to catch package replacement. If identity or containment
cannot be confirmed, report the package as unavailable. Use direct argv
launch with a package working directory, an explicit minimal environment, and
no manifest-controlled interpreter or shell.

| Package fixture | Discovery result on macOS arm64 |
| --- | --- |
| Package-owned executable arm64 Mach-O at `bin/arabic` | Eligible after local approval. |
| Absolute path, dot segment, or empty segment | Manifest schema rejection. |
| Only a Linux entrypoint | Unavailable on the current platform. |
| Missing leaf or regular file with no execute permission | Unavailable with an actionable reason. |
| A symlink at the leaf or any parent below the root | Reject regardless of its target. |
| Mach-O with only x86_64 code | Unavailable on the native target. |
| Entrypoint identity changed after validation | Reject until the package is revalidated. |

## Local discovery on macOS

Run `zig build run -- zigide.extensions.list` to inspect packages under
`~/Library/Application Support/Zigide/Extensions`. Pass an absolute directory
as the last argument to include an explicit development root. A root's
immediate subdirectories are the package candidates. Discovery omits hidden
entries and reports symbolic links at candidate locations as unsafe.

Development packages appear first, then user packages. Within each root,
discovery sorts candidates by directory name. A single valid development
package takes precedence over all user packages with that ID. A tie at the
highest precedence makes every valid copy of that ID unavailable. Invalid
or incompatible packages remain inspectable and do not take precedence.

Missing and unavailable roots get their own diagnostic. Discovery accepts
up to 128 directory entries per root, including entries it would otherwise
skip. In an oversized root it reports the limit and continues with the other
root. Package failures show their source, directory name, and a specific
reason. The index contains validated contributions, activation events,
and file identities. Rescanning replaces the snapshot. Opening the catalog
does not start a process or load a library.

On macOS arm64, `zig build extension-preflight -Dzls=/absolute/path/to/zls`
checks filesystem packages, process supervision, and the Arabic Zig sample.

## Supervised execution on macOS

Run `zig build run -- zigide.extensions.probe <package-id> [development-root]`
to review the executable and its requested capabilities. Place `--trust`
before the package ID to run the startup and shutdown probe. The probe
grants zero IDE capabilities. Packages that require a grant need a caller
that explicitly approves the capability and its scope.

The supervisor reopens the package and rechecks the catalog's manifest and
executable identities before every launch, including a restart. It launches
the package-relative executable with the opened package directory as the
child's working directory. The child receives its executable as its only
argument and `PATH=/usr/bin:/bin` as its only environment entry. Code runs
with the OS account's permissions.

One supervisor owns one package, its process group, its pending calls,
and its output. Startup moves to active after the identity, version, and
effective grants are verified and the `initialized` frame is queued.
EOF and broken pipes fail pending calls. One unexpected failure after
activation allows one restart with a fresh handshake. Pending calls end
with a disconnection result and the next session accepts new calls.
An explicit stop or initialization failure requires a fresh start.
Stop sends `shutdown`, waits for `null`, sends `exit`, and reaps the child.
A worker that misses the deadline is force-terminated with its process
group, and the supervisor reports the failure.

The application owner drains the transport at each tick. Stderr is drained
and counted with its contents redacted. Granted `output/write` requests
can add bounded text to the package's Output channel. The host removes
the extension's owned state before it allows a replacement session.

## Contributions in the macOS editor

The editor indexes the same user packages as the CLI. To include an explicit
development directory, set `ZIGIDE_EXTENSION_DEVELOPMENT` to its absolute
path before launching Zigide. Open a workspace, then find contributed
commands in the Command Palette. A command with a matching `onCommand`
event opens the trust prompt on first invocation. The prompt shows the
package, executable, workspace, and requested IDE capabilities. Approval
lasts for that worker and its one allowed restart in the current workspace.

User keybindings and Zigide defaults take precedence over extension
defaults. An extension default must include Command, Control, or Option.
Zig and ZON keep their built-in language handling. For other files, exact
filenames take precedence over suffixes, and ties follow catalog order.
Language declarations supply labels without starting code.

The **Show Tasks** commands for active providers list scoped Zig build
tasks. Selecting one opens the standard build confirmation with the
extension ID and the actual Zig executable and arguments. The approval is
revoked if the worker or workspace changes before the build begins.

Extension diagnostics appear in Problems with the package ID as source.
Selecting a diagnostic opens the current document at its reported byte
range. The editor drops the set when the document changes or closes.
Notifications identify the extension in the status bar. The Extensions
channel in Output labels each entry with its owner. **Stop Extension**
commands dispose the corresponding owner's registrations, diagnostics,
task offers, and output. Switching workspaces revokes existing approvals.

## Framing and negotiation

Use [JSON-RPC 2.0](https://www.jsonrpc.org/specification) over standard I/O.
Each frame contains one JSON object, preceded by ASCII headers terminated by
an empty CRLF line. Require one case-insensitive `Content-Length` header
with the decimal count of UTF-8 body bytes. Ignore other well-formed ASCII
headers. Reject malformed, duplicate, oversized, and truncated framing
without trying to resynchronize. Standard error is the separate log stream.
Batches are unsupported. Request IDs are positive safe JSON integers and
increase per sender per session. A response carries the corresponding
request ID. Use `null` only for an error whose request ID cannot be recovered.

The IDE launches an authorized package and sends `initialize` first. The
request identifies the IDE and exact package ID and version, offers the
host protocol range, copies declared and required capability tokens, and
offers supported, approved grants. Root descriptors name the scoped
workspace roots with opaque session IDs and local display names. They expose
no OS paths. The request includes the versioned limits listed below.

The package replies with its manifest identity and the exact selected
protocol version. Matching majors select the smaller of the two highest
supported minors. Both peers must implement every minor up to their
advertised maximum within that major. The reply's accepted grants must be a
subset of the offered grants and include all required grants. The IDE verifies
the response and sends the empty `initialized` notification. Contributions
can execute once this notification is sent. The optional `metadata` object
on either side is ignored for compatibility and grants. Unsupported majors,
required capabilities, incorrect identity, an invalid selection, or an
initialization deadline stop activation and dispose the session.

| IDE maximum | Package maximum | Result |
| --- | --- | --- |
| 1.0 | 1.0 | Supported if required grants are met. |
| 1.0 | 1.x above 0 | Select 1.0. Ignore optional features unavailable at 1.0. |
| 1.0 | Any major other than 1 | Reject with `-32001`. |

The first implementation targets the 1.0 contract. Later minor values in
the matrix exercise fallback to the same 1.0 wire features.

## Methods

Every method uses an object for `params`. Empty results below are `{}`
unless explicitly stated. Hosts validate the expected result schema using
the correlated request, since a JSON-RPC reply carries no method name.

| Method | Direction | Parameters and successful result |
| --- | --- | --- |
| `initialize` | IDE → package, request | Initialization described above. Returns package identity, selected protocol, and accepted grants. |
| `initialized` | IDE → package, notification | Empty params after verified initialization. |
| `command/execute` | IDE → package, request | Owned command ID and optional active document reference. Returns an empty result. |
| `task/provide` | IDE → package, request | Owned provider ID and scoped root ID. Returns up to 16 task descriptors with owned IDs, labels, the requested root, and kind `zig.build`. Task launch uses the IDE's existing approval and Zig build service. |
| `document/read` | Package → IDE, request | Granted root ID, workspace-relative path, and exact open document version. Returns the same reference and UTF-8 text. No disk I/O API or edit capability is exposed. |
| `diagnostics/publish` | Package → IDE, request | A current granted document reference and complete diagnostic set. Positions are zero-based UTF-8 byte offsets with an exclusive end. Validate order, size, and scalar boundaries against that revision. Replace atomically for this owner and document. An empty set clears it. |
| `notification/show` | Package → IDE, request | One bounded plain message with severity. Returns acceptance after admission. |
| `output/write` | Package → IDE, request | One bounded plain line in the owner's Output channel. Returns acceptance after admission. |
| `$/cancelRequest` | Either direction, notification | The sender's outstanding request ID. IDs already completed or unknown have no effect. |
| `shutdown` | IDE → package, request | Empty params. Cancel owned work and return `null`. |
| `exit` | IDE → package, notification | Empty params after the shutdown reply. The worker exits with status zero. |

A document reference is `{root,path,version}`. Versions are positive safe
integers. They identify the current open document instance and revision within
the session, including after reopening a path. Only approved roots and
current buffers may be addressed. A scope change revokes the affected grants
and clears their owned state. Revoke or restart the session before sending
work that relies on a changed grant set. IDs, source labels, and revisions
that Zigide owns are assigned or verified by the host.

## Permissions

| Capability | Effective grant |
| --- | --- |
| `commands:execute`, `tasks:provide` | Dispatch owned commands and provider queries. A returned task still goes through Zigide's task approval. |
| `documents:read` | Read the exact open document revision inside the approved roots. |
| `diagnostics:publish` | Publish owned results for the exact open document revision inside the approved roots. |
| `notifications:show`, `output:write` | Submit bounded text through the corresponding Zigide surface. |

The IDE intersects user approval with the manifest and negotiated support.
Validate the session, effective grant, owner, scope, and version on each
operation even if the caller declared the capability. Use language such as
**Read open documents in the selected workspace through Zigide**. Show the
package identity and executable before launch. Direct OS access follows the
signed-in user's permissions as described in the
[trust boundary](../../docs/architecture/03-extension-model.md#version-1-trust-boundary).

## Errors, limits, and cleanup

| Code | Meaning |
| --- | --- |
| `-32700`, `-32600` | Parse error or invalid request envelope. |
| `-32601`, `-32602`, `-32603` | Unknown method, invalid params, or internal error. |
| `-32001`, `-32002` | Incompatible protocol major or unavailable required capability. |
| `-32003`, `-32004`, `-32005` | Permission denied, resource unavailable, or stale document. |
| `-32006`, `-32007`, `-32008` | Limit exceeded, invalid lifecycle state, or deadline exceeded. |
| `-32800` | Request cancelled before committing its operation. |

Every request has at most one terminal result or error. Check the lifecycle
and scope before accepting work. Invalid parameters return `-32602` without
effects. Unknown methods return `-32601`. Invalid result shapes terminate the
corresponding pending operation as a protocol failure. Ignore results for
unknown, cancelled, expired, or completed IDs. Cancellation completes work
that has not committed with `-32800`. Once the sender observes its deadline,
it fails locally with `-32008`, retires the ID, and sends cancellation. A
receiver that hits its own bound may return `-32008`. A completed operation
remains completed if a later cancel arrives. Notifications have no replies.
Error messages contain bounded, public-safe text.

| Fixed 1.0 limit | Value and behavior |
| --- | --- |
| Headers, message, and JSON nesting | 8 KiB headers, 1 MiB body, depth 24. Close an invalid framed stream and retire pending work. Reject malformed JSON with a safe RPC error when framing remains valid. |
| Pending calls | 32 per direction. Reject additional calls with `-32006` while still processing replies and cancellation. |
| Startup, request, and shutdown | 5 seconds for startup, 5 seconds per normal request, and 2 seconds total for shutdown. Allow up to 250 ms for cooperative cancellation before closing a stalled worker. Honor an earlier phase deadline. |
| Restart | At most one automatic restart after an established session fails unexpectedly. Deterministic startup failures and explicit stop require a fresh user action. |
| Document, diagnostics, and tasks | 128 KiB UTF-8 per document, 32 diagnostics per set, 16 tasks per provider result. Reject oversized edits to owned state as a unit with `-32006`. |
| Output and notifications | UTF-8 lines up to 240 bytes, latest 40 entries and at most 16 KiB of retained logs per owner, 8 notifications per 10-second window starting with the first accepted notification. Reject excessive RPC text with `-32006`, visibly count discarded or evicted log data, and keep draining stderr. |

Use a monotonic clock. Shutdown clears pending work and owned registrations,
diagnostics, and output. If graceful shutdown fails, terminate the owned
process group and reap the direct child. A surviving owned process is a
cleanup failure. Initialize and request failures may be reported without
copying raw frames, credentials, or document contents into logs.

## Reproduce the fixture checks

```sh
zig build extension-spec-test
zig build extension-preflight -Dzls=/absolute/path/to/zls -j2 --summary all
```

The Zig tests exercise version selection, grants, JSON-RPC framing, and
the Arabic document and range. CI also validates positive and negative
fixtures against both schemas using the [schema job](../../.github/workflows/ci.yml).
Result examples include the originating method so the fixture checker can
enforce the correct result schema for each correlated request.
