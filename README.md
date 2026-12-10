# Zigide

Zigide is an experimental, native IDE for Zig, written in Zig and built in the open with AI assistance.

![Full-screen Zigide tour showing Quick Open, the Midnight theme, Colorful file icons in Settings, and a successful build in the integrated terminal](docs/images/zigide-tour.gif)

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

## What you can do

- **Work in a Zig project.** Open a folder, jump to files with Command-P, and search across filenames and file contents. The editor includes syntax highlighting, a minimap, word wrap, and a symbol outline.
- **Use ZLS from the editor.** Get completions, hover documentation, inlay hints, definitions, references, and formatting with a compatible ZLS installed.
- **Build and fix errors.** Run Zig build tasks and jump from Problems to the relevant source line. Use the integrated terminal for commands in the workspace.
- **Open other languages.** Zigide can use clangd for C and C++, rust-analyzer for Rust, gopls for Go, and SQLLens for SQL when those servers are installed.

## Try the macOS preview

The graphical preview targets **Apple silicon Macs**. This repository is the source for the preview. Build it locally using **Zig 0.16.0**, Xcode, CMake, pkg-config, and librsvg. Use **ZLS 0.16.0** for Zig language features.

```sh
git clone https://github.com/mbougarne/Zigide.git
cd Zigide
zig build macos-release -j2
open zig-out/macos-release/Zigide.app
```

On the Welcome screen, choose **Set Up Zig and ZLS**, then **Open Folder…** to open a Zig project. Use **Command-P** to open a file, **Command-B** to build, and **Command-,** to open Settings.

See the [user guide](docs/user-guide.md) for the editor, terminal, and language servers. The [packaging guide](docs/macos-packaging.md) describes how to verify an archive and the signing and notarization process for distributed builds.

## Build and contribute

Run `zig build check` before submitting changes. It runs the repository tests and checks Zig formatting, Markdown links, and the public trace ledger. See the [contribution guide](CONTRIBUTING.md) for the development workflow and the [security policy](SECURITY.md) for private reporting.

| If you want to… | Start here |
| --- | --- |
| Get help with the preview | [Troubleshooting](docs/troubleshooting.md) |
| Develop a local extension | [Extension author guide](docs/extension-author-guide.md) |
| Explore the architecture or upcoming work | [Architecture](docs/architecture/README.md) and [backlog](tickets/backlog.md) |
| Follow the human and AI collaboration | [Development records](agents/README.md) |

AI agents should start with [AGENTS.md](AGENTS.md).

## License

[ISC](LICENSE)
