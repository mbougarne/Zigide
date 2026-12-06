# Extension Model

## Goals

The extension system broadens Zigide without making internal modules public API. It must be understandable, versioned, lazily activated, locally testable, and resilient to extension crashes.

VS Code extensions are not compatible. Zigide uses its own smaller protocol.

## Package

An unpacked extension directory contains a declarative `zigide-extension.json` manifest and an executable entry point when code is required.

Version 1 example

```json
{
  "manifestVersion": 1,
  "id": "example.word-count",
  "version": "0.1.0",
  "displayName": "Word Count",
  "protocol": {"major": 1, "minor": 0},
  "entrypoints": {"macos-arm64": "bin/word-count"},
  "activationEvents": ["onCommand:example.word-count.inspect"],
  "contributes": {
    "commands": [
      {
        "id": "example.word-count.inspect",
        "title": "Count Words"
      }
    ]
  },
  "permissions": ["commands:execute", "documents:read"],
  "requiredPermissions": ["commands:execute", "documents:read"]
}
```

The [version 1 contract](../../extensions/v1/README.md) defines manifest and
RPC schemas, filesystem rules, grants, limits, and compatibility fixtures.

## Runtime Boundary

Extension code runs outside the main IDE process. The supervisor launches an extension executable and communicates over framed standard input/output. Standard error is reserved for extension logs.

```mermaid
sequenceDiagram
    participant I as Zigide
    participant S as Extension supervisor
    participant E as Extension process
    I->>S: activate extension for command
    S->>E: launch with restricted environment
    S->>E: initialize(protocol, offered grants, roots, limits)
    E-->>S: result(selected protocol, accepted grants)
    S->>E: initialized
    I->>E: command/execute
    E-->>I: command result
    S->>E: shutdown then exit
```

## Version 1 trust boundary

Install and launch native extensions only as trusted local software. The
extension process runs with the signed-in user's operating-system permissions.
It can access whatever files, network endpoints, and programs that account is
allowed to access through the operating system.

| Control | Version 1 responsibility |
| --- | --- |
| Local approval | Show the package identity, executable, and requested permissions before enabling code. Discovery and manifest indexing read data only. Opening a project cannot grant launch approval. |
| Process isolation | Use a supervised child process and framed communication. Bound startup, requests, cancellation, shutdown, output, and automatic restart. Remove that owner's contributions and close and reap its owned processes on exit. |
| Environment restriction | Launch with an explicit, minimal set of environment entries and direct arguments. Keep inherited environment values, secrets, credentials, and application internals outside the launch configuration. Document and test the exact entries when implementing the supervisor. |
| Permission declarations | The manifest describes the IDE capabilities the package requests. Display those capabilities as requests for access through Zigide. |
| Runtime grants | Validate the extension identity, message, resource, and active grant at each host-mediated operation. Reject undeclared, ungranted, unsupported, stale, or out-of-workspace requests before they affect the editor. These grants govern Zigide RPC. Operating-system permissions still govern direct system operations by the executable. |
| Logs and diagnostics | Bound and attribute records to their owner. Keep document contents, credentials, environment dumps, and raw protocol payloads out of default logs. Inspect extension-provided content as data. |

Use wording such as **Run trusted local extension** at activation. Explain
that the executable runs with the user's account permissions, then list the
IDE capabilities that will be granted. A manifest, a clean handshake, or a
restricted environment supplies no approval to trust unknown code.

The [exit suite](../../tests/extension_minimum/README.md#release-gates)
requires denial, crash, deadline, and cleanup evidence. The detailed
[permissions specification](../../tickets/extension-manifest-and-protocol-spec.md#zit-152-specify-permissions-and-grants),
[supervisor launch policy](../../tickets/extension-supervisor.md#zit-162-launch-extension-processes-with-a-restricted-environment),
and [public security policy](../../tickets/user-extension-security-and-contribution-docs.md#zit-199-publish-the-security-policy)
must use the same trust boundary.

## Protocol

The wire protocol follows JSON-RPC 2.0 request, response, notification, cancellation, and error concepts. Messages use `Content-Length` framing so payloads can contain newlines and the framing code can be shared with LSP.

Every session begins with initialization that negotiates:

* protocol major and minor version;
* IDE and extension identity;
* declared and granted capabilities;
* workspace roots exposed to the extension;
* message-size and timeout limits.

Major versions may break compatibility. Minor versions add optional
capabilities. [ADR-0005](decisions/0005-extension-protocol-version.md) defines
the shared version representation, minor selection, and optional fields.

## Initial Contribution Points

Version 1 should remain deliberately small:

* commands;
* keybinding defaults;
* language metadata;
* task providers;
* read-only document access;
* diagnostics;
* notifications and output channels.

Menus, themes, custom views, webviews, debuggers, and arbitrary UI injection are deferred until a real use case and stable UI model exist.

## Activation and Lifecycle

Supported activation events begin with `onCommand`, `onLanguage`, and explicit startup for a small set of essential extensions. Contributions are indexed from manifests without starting extension processes.

The supervisor owns state transitions:

`discovered -> validated -> inactive -> starting -> active -> stopping -> stopped/failed`

Startup and requests have deadlines. Crashes are reported and isolated. Automatic restart is bounded and disabled for deterministic startup failures.

## SDK and Compatibility

The official SDK is written in Zig and provides framing, JSON-RPC types, initialization, cancellation, and test helpers. Because the transport is language-neutral, other languages can implement the protocol without linking Zigide internals.

Compatibility tests run an extension fixture against each supported protocol version. The manifest schema and protocol fixtures are public artifacts and are reviewed like source APIs.
