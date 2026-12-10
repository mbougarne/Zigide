# Zigide

An experimental IDE for Zig, written in Zig, built in the open with AI assistance.

## What This Project Really Is

Zigide is an experiment, and it is honest about that. The question it tries to answer:

> Can a developer with almost no Zig experience, working with AI agents, build something as complex as an IDE in a low-level language with manual memory management — and genuinely learn the language and the architecture along the way?

Some context on where this starts from:

* The maintainer's Zig experience is roughly two weeks of exploration in 2025 — enough to see that Zig sits between C and C++ in complexity (simpler than C++, more explicit than C), not enough to call it experience.
* Zig has no garbage collector. Memory ownership, allocator lifetimes, and failure paths are the developer's problem. That is precisely what makes it a demanding test for AI-assisted development.
* An IDE is one of the harder application categories: text models, concurrency, process supervision, protocols, and UI all interact.

As Zigide prepares for public beta, its three goals carry equal weight.

1. **Prove:** show whether AI-assisted development can produce a real, working product in this setting.
2. **Build:** end up with an IDE the maintainer and others actually use for Zig work.
3. **Learn:** use the repository itself — its architecture docs, decisions, and public AI interaction records — as teaching material for Zig, IDE internals, and AI concepts.

The outcome is genuinely unknown. It may succeed, partially succeed, or fail in instructive ways. All three results are worth publishing.

![The Zigide workbench on macOS with a Zig source file and the Arabic sample workspace open](docs/images/zigide-macos.png)

## Current Status

The macOS arm64 preview build includes the native editor, Zig build integration,
ZLS and trusted local extensions. See the [user guide](docs/user-guide.md)
and [packaging guide](docs/macos-packaging.md) for installation and current
distribution status.

## Working with the Repository

Requires the Zig version pinned in `build.zig.zon` (`minimum_zig_version`).

```sh
zig build         # build and install the Zigide executable
zig build run     # run the headless executable
zig build test    # repository, product unit, integration, and module-boundary tests
zig build check   # all tests plus hygiene, Markdown links, trace ledger, and zig fmt
zig build hooks   # once per clone: points git at .githooks so pre-commit runs the checks
```

The [protocol spike](src/adapters/protocol/README.md) adds bounded framing and a real-server fixture: `zig build zls-spike -Dzls=/absolute/path/to/zls` requires ZLS 0.16.0.

The [Safe File I/O review guide](docs/safe-file-io.md) maps ZIT-064–070 to
`zig build safe-file-io-test` failure and recovery evidence.

Product test targets can also be run separately with `zig build unit-test` and `zig build integration-test`.

The [Dependable Editor exit contract and journey procedure](tests/dependable_editor/README.md)
add `zig build dependable-editor-test` for suite/tooling checks and
`zig build dependable-editor-preflight` for a readiness report. Preflight exits
nonzero while journey acceptance is blocked or unrun; it does not qualify the milestone.

CI runs the same `zig build check` on macOS arm64 plus a JSON Schema validation of the trace ledger. The checks are implemented in Zig so one implementation runs identically in your terminal, the pre-commit hook, and CI.

## Where to Look

| You want | Go to |
| --- | --- |
| Edit, build, and recover a Zig project | [Preview user guide](docs/user-guide.md) |
| Diagnose a problem or find local data | [Troubleshooting](docs/troubleshooting.md) |
| Build a local extension | [Extension author guide](docs/extension-author-guide.md) |
| Contribute or report a security issue | [Contribution guide](CONTRIBUTING.md) and [security policy](SECURITY.md) |
| The vision and first-release scope | [docs/architecture/01-vision-and-scope.md](docs/architecture/01-vision-and-scope.md) |
| The system design | [docs/architecture/](docs/architecture/README.md) |
| Accepted and proposed decisions | [docs/architecture/decisions/](docs/architecture/decisions/README.md) |
| The implementation backlog | [tickets/backlog.md](tickets/backlog.md) |
| The rules every contributor (human or AI) follows | [AGENTIC_RULES.md](AGENTIC_RULES.md) |
| The public human-AI interaction ledger | [agents/](agents/README.md) |

AI agents should start at [AGENTS.md](AGENTS.md).

## License

[ISC](LICENSE)
