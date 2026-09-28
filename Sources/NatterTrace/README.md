# NatterTrace

> Verified against source: 2026-09-28, commit 7cb4443, by Claude (natter#200 review, F2)

## Purpose

The typed flight recorder (ADR 0006). `RecordedEvent`/`EventKind` is the event
vocabulary — `.raw(String)` is the single migration-debt case, carrying a
legacy prose line verbatim; typed kinds (`.engineStart`, `.engineStop`) are
added one log family per PR, and the `.raw` count is reported by
`natter trace stats` and must only go down (CONVENTIONS.md §5). `TraceSink`
is the fan-out point (`InMemorySink` for tests, `MultiSink`, `JSONLSink` for
the durable trace, `LegacyProseSink` for the human-readable prose a probe used
to grep). `JSONLSink` and `LegacyProseSink` swallow their own failures: a
path that will not open leaves the sink silent, and since natter#200's review
(F2) a failed write (a full disk) is dropped rather than raised, so the trace
gets a gap instead of the app crashing (`FileHandle.write(_:)` raises an
Objective-C exception Swift cannot catch). `FlightRecorder` stamps a kind with
`t = at - epoch` and hands it to every sink; it holds no clock of its own.
Since PR 8.5 this module also holds the pure logic behind `natter trace` (`Sources/natter/TraceCommand.swift`):
`TraceFile` (JSONL read/write), `TraceValidation` (schema/monotonic-t/header),
`TraceStats` (counts per kind), `TraceQuery` (kind-glob/grep filtering), and
`LegacyConverter` (prose → JSONL, the minimal counterpart to
`NatterTestSupport.LegacyTraceParser` that stays inside this module's own
dependency budget).

## Public surface

`RecordedEvent`, `EventKind` (+ `EventKind.allKindNames`), `TraceSink`,
`InMemorySink`, `MultiSink`, `JSONLSink`, `LegacyProseSink`, `FlightRecorder`,
`TraceFile`, `TraceValidation`, `TraceStats`, `TraceQuery`, `LegacyConverter`,
and `NatterTraceModule` (a version marker, nothing else).

## What it must never depend on

Only `NatterSupport` and `NatterProtocol` (`architecture/modules.json`). It
must not depend on `NatterAgent` or any module above it in the DAG — this is
what keeps `natter trace`'s own code path (Sources/natter/TraceCommand.swift)
usable without pulling in the engine, and it is why PR 8.5's `convert-legacy`
is a from-scratch minimal parser rather than a reuse of
`NatterTestSupport.LegacyTraceParser` (which needs `NatterAgent` for
`HarnessEvent`/`PermissionAsk`/`BargeInMode`).

## Events it emits

This module defines the event vocabulary rather than deciding when to record
one; the one production call site that turns a prose line into a
`RecordedEvent` is `record(.raw(line))` in
`NatterComposition/VoiceSession.swift`, and the two typed kinds
(`.engineStart`/`.engineStop`) are recorded from the same file.

## Tests that cover it

`Tests/NatterTraceTests`: `LegacyLineFormatTests`/`LegacyProseSinkFileTests`
(the `"%8.2f <text>"` formatter, rotation-by-deletion, and the two failure
cases below), `JSONLRoundTripTests`, `JSONLSinkFileTests` (the two failure
cases for `JSONLSink`: an unopenable path costs nothing, and a write that fails
after a good open is dropped. The second is an exit test on a broken pipe,
`BrokenPipe.swift`, whose EPIPE stands in for a full disk),
`InMemorySinkTests`/`MultiSinkTests`, `RecorderClockTests`,
`EngineLifecycleKindTests`/`EventKindNamesTests` (the one converted family),
`LegacyConverterTests` (round-trips both `docs/traces/*.log` files
byte-identically through `natter trace timeline`), `TraceValidationTests`,
`TraceStatsTests`, `TraceQueryTests`, `TraceFileTests`.

## Open hazards

None carded yet. The nearest candidate — "every `EventKind` case is
reachable from `natter trace kinds`" — is pinned by `EventKindNamesTests`
directly rather than through an invariant card, since it is a same-module
consistency check, not a cross-cutting property.
