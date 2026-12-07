# Extension Minimum exit suite

This is the acceptance contract for [ZIT-145](../../tickets/extension-minimum.md#zit-145-define-the-extension-minimum-exit-suite)
and [Milestone 3](../../docs/architecture/05-delivery-roadmap.md#milestone-3-extension-minimum).
The [version 1 trust boundary](../../docs/architecture/03-extension-model.md#version-1-trust-boundary)
governs installation, activation, grants, and failure reporting.

## Release gates

| Required outcome | Public contract | Required evidence and owning work |
| --- | --- | --- |
| Package validation and compatibility | Approved manifest schema, version negotiation, path and executable rules, and documented limits | Load standalone valid packages and reject incompatible, malformed, oversized, duplicate, or escaping packages with a visible reason. Prove that discovery starts zero children. [ZIT-147–154](../../tickets/extension-manifest-and-protocol-spec.md), [ZIT-155–160](../../tickets/extension-discovery-and-validation.md). |
| Activation and handshake | Supported activation events, identity, version, declared and granted capabilities, and startup results | Launch a locally approved package on its documented activation event. Validate both sides of the handshake. Exercise denied grants, malformed identity, and a missing startup acknowledgement before enabling contributions. [ZIT-161–164](../../tickets/extension-supervisor.md). |
| Contributions and permissions | Commands, default keybindings, language metadata, task providers, read-only document access, diagnostics, notifications, and Output | With two independently owned packages, run an extension command and a task, publish diagnostics and Output, and inspect their accessible labels. Verify denied and unsupported operations, stale document revisions, selective cleanup, and the existing task approval flow. [ZIT-169–176](../../tickets/extension-contribution-points.md). |
| Request and shutdown deadlines | Cancellation and timeout results, bounded retries, shutdown, and per-producer limits | Exercise slow startup, a hung request, ignored cancellation, late replies, and a child that refuses shutdown. Verify continued editor input, no late effects, cleared pending work, and reaped owned children. [ZIT-165–168](../../tickets/extension-supervisor.md), [ZIT-185](../../tickets/extension-compatibility-and-failure-tests.md#zit-185-test-extension-timeouts-and-crashes). |
| Crash containment and cleanup | Visible extension failure and documented retry policy | Kill the real extension during a request. Continue editing and saving the same workspace. Check that the failed owner's registrations, diagnostics, and pending work are removed and no owned process remains after shutdown. Exercise one healthy extension concurrently. [ZIT-167–168](../../tickets/extension-supervisor.md), [ZIT-176](../../tickets/extension-contribution-points.md#zit-176-verify-contribution-cleanup-and-denials), [ZIT-185](../../tickets/extension-compatibility-and-failure-tests.md#zit-185-test-extension-timeouts-and-crashes). |
| SDK and standalone examples | Public Zig SDK and language-neutral RPC behavior | Build the examples outside the Zigide source tree from the distributed SDK. Run the command and diagnostic examples through normal package discovery and the supervisor. Exercise the SDK test transport independently. [ZIT-177–182](../../tickets/zig-extension-sdk-and-examples.md). |
| Compatibility, malformed peers, and resource ceilings | Published conformance fixtures and supported version combinations | Run a representative flow for each supported version pair and the rejection cases for incompatible peers. Run malformed framing, JSON, paths, and contribution payloads, floods, retained fuzz regressions, and process and ownership checks in CI. [ZIT-183–188](../../tickets/extension-compatibility-and-failure-tests.md). |
| Arabic on the candidate Mac | Document text and diagnostic ranges preserve the agreed encoding and document revision | In a disposable copy of the [Arabic work-loop sample](../fixtures/zig-work-loop/README.md), invoke the approved example by keyboard and confirm its Arabic document read, diagnostic label and navigation, and Output. Change the file while the request is pending and check that an old range cannot open. Recover from a failed extension and build the sample again. [ZIT-173–176](../../tickets/extension-contribution-points.md), [ZIT-182](../../tickets/zig-extension-sdk-and-examples.md#zit-182-build-command-and-diagnostics-example-extensions). |

The approved schema, wire messages, version and capability rules, observable
error semantics, and SDK surface define compatibility. Internal state
representation, native process APIs, module paths, queue implementation, and
widget identities may change. The [v1 protocol](../../extensions/v1/README.md)
defines the version representation and numeric limits.

A missing or failed release gate blocks milestone exit. In particular, a crash
that reaches the editor, a deadline that fails to complete, any surviving owned
process, or a late reply that mutates state blocks exit. Record the exact commit,
app bundle, macOS and toolchain versions, fixture, observed outcomes, and CI
run. A green prerequisite run only qualifies the checks listed below.

## Runnable preflight

Run on macOS arm64 with Zig 0.16.0 and the pinned ZLS 0.16.0 binary.

```sh
zig build extension-preflight -Dzls=/absolute/path/to/zls -j2 --summary all
zig build extension-compatibility-test -j2 --summary all
zig build extension-fuzz-test -Doptimize=ReleaseFast --fuzz=10000 -j2
```

The preflight runs the private integration fixtures for framing, RPC, and
child-process behavior. It checks byte-exact Arabic transport, an explicitly
empty child environment, concurrent pipe draining, and direct-child reaping
after a deadline. It also builds and runs the Arabic Zig sample, asserts its
exact greeting, and runs it through the production ZLS client for document
sync, language features, diagnostics, cancellation, shutdown, and restart.
The [CI workflow](../../.github/workflows/ci.yml) runs the same preflight.

The compatibility suite runs the public version cases, standalone SDK examples,
and real macOS workers. It requires successful Arabic contributions from 1.0
and forward-minor packages, isolates fatal framing failures from a healthy
sibling, checks the published resource ceilings, and verifies worker reaping.
The fuzz target replays the retained manifest, framing, and supervisor dispatch
corpora during ordinary tests. The last command runs a bounded coverage-guided
campaign in ReleaseFast because the pinned Zig 0.16.0 Debug fuzz runner fails
to compile its error-trace formatter. CI caps the preflight step at five
minutes. A native interactive candidate run remains part of the release gate
above.
