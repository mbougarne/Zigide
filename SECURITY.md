# Zigide security policy

## Supported versions

The project triages security reports for the current preview, 0.1.0,
and for the main branch. Include the exact version, commit or build
provenance in a report. The current preview archive's signing state is
listed in the [packaging guide](docs/macos-packaging.md).

## Report a vulnerability privately

Use GitHub's [private vulnerability report form](https://github.com/mbougarne/Zigide/security/advisories/new).
The project maintainer monitors the repository's
[Security Advisories inbox](https://github.com/mbougarne/Zigide/security/advisories)
during the preview. Keep details and follow-ups in the private advisory.
Use a small disposable workspace to show what happened. Include the
affected version, platform, expected and observed behavior, and the impact.
Send only the information needed to investigate and redact confidential
paths, credentials, and document contents. See the
[GitHub reporting walkthrough](https://docs.github.com/en/code-security/how-tos/report-and-fix-vulnerabilities/report-privately)
if you need help finding the form.

## Preview trust boundaries

- **Workspaces and tools.** Approving a Zig task allows the selected tool to
  execute workspace build code as the signed-in user. Starting ZLS can also
  evaluate the workspace build configuration. Review the tool and project
  before running either.
- **Native extensions.** Manifest permissions describe requests for access
  through Zigide. The host validates each granted operation and its workspace
  scope. Supervised child processes and restricted inherited environments
  bound the IDE integration. Executables still have the operating-system
  permissions of your account, so use trusted local packages.
- **Local data and logs.** Settings, recovery snapshots, installed extensions
  and Output are local. Recovery can contain full document text. Raw compiler
  and extension output can contain paths or source excerpts. Review any
  material before attaching it to a report. [Data locations and redaction](docs/troubleshooting.md)

See the [extension trust model](docs/architecture/03-extension-model.md#version-1-trust-boundary)
for the distinction between declarations, IDE grants and process permissions.
