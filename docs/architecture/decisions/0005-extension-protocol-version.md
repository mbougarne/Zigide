# ADR-0005: Structured Extension Protocol Versions

* Status: Accepted
* Date: 2026-12-06
* Related: [ADR-0002](0002-out-of-process-extensions.md), [ADR-0003](0003-open-versioned-protocols.md), [ZIT-147](../../../tickets/extension-manifest-and-protocol-spec.md#zit-147-resolve-protocol-version-representation-in-an-adr)

## Context

Package format changes, extension releases, and RPC compatibility evolve at
different rates. Both sides need a version value they can validate and
compare before enabling extension operations.

## Decision

Use the same JSON object with integer `major` and `minor` fields in the
manifest and both halves of initialization. Major is in 1–65,535 and minor
in 0–65,535. The 1.0 wire contract starts with
`{"major":1,"minor":0}`. Package SemVer and the integer manifest generation
remain independent.

An advertised minor is the highest implemented minor in that major.
Implementations support the preceding minors of the major as well. Reject
different majors. Select the lower advertised minor for matching majors.
Later minors can add optional methods or capabilities. Changes to required
behavior or removal of supported features require a new major.

Known, approved, required capabilities must survive negotiation at the selected
version. Ignore unknown optional capability tokens and optional scalar
fields in the explicit `metadata` bag. Reject unknown fields in closed
objects. An extension built for a later minor may fall back to an older
host only when its required capabilities still hold.

## Alternatives

A string such as `"1.0"` needs a separate grammar and adapter parsing step.
One integer version loses the distinction between incompatible majors and
optional minor extensions. Package SemVer cannot define wire compatibility
because package releases and protocol changes have different lifecycles.

## Validation

The [v1 fixtures](../../../extensions/v1/README.md#framing-and-negotiation)
cover matching and incompatible majors, optional feature fallback, closed
objects, and rejection of missing required grants.
