# Contributing to Zigide

## Set up the checkout

Install Git and the Zig version pinned in [build.zig.zon](build.zig.zon).
The preview and its live checks target macOS arm64. Use an Apple silicon
Mac with an active local session for native verification. The basic
repository checks use Zig and the macOS system facilities.

```sh
git clone https://github.com/mbougarne/Zigide.git
cd Zigide
zig build
zig build check -j2
```

For the application bundle, follow the [release build guide](docs/macos-packaging.md#build-from-a-clean-checkout)
for Xcode and the native build tools. For Zig and ZLS changes, run the
[extension preflight](tests/extension_minimum/README.md#runnable-preflight)
with the pinned ZLS executable and the Arabic sample.

## Choose a change

Start at the [flat backlog](tickets/backlog.md). The linked work packages
hold full dependencies and acceptance criteria. Use the relevant ticket IDs
in the PR and keep its scope on the agreed work package. Check the
[architecture](docs/architecture/README.md) and
[accepted decisions](docs/architecture/decisions/README.md) before changing
an architectural boundary.

Follow [AGENTIC_RULES.md](AGENTIC_RULES.md) and use the
[public trace format](agents/README.md) for human–AI collaboration. Review
anything you plan to publish for private paths, credentials, personal data
and third-party material. Keep existing trace entries append-only.

Run the relevant checks before opening a PR. Include the exact commands,
environment and observed results. List outstanding verification explicitly.
For preview work, map any release claim to the
[release-candidate checklist](docs/preview-release-candidate-checklist.md).
Wait for CI before merging.

Zigide is distributed under the [ISC license](LICENSE). Keep third-party
source and asset provenance and notices with the change that introduces them.
Use the [security policy](SECURITY.md) for vulnerability reports.
