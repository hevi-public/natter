# NatterTrace

> Verified against source: 2026-09-13, commit cf544c7, by Claude (PR 8.4); natter#204 notes added 2026-09-28 over cf07dcc by Claude (`present`, ADR 0018 decisions 6–7)

## Purpose

The typed flight recorder (ADR 0006). `RecordedEvent`/`EventKind` is the event
vocabulary — `.raw(String)` is the single migration-debt case, carrying a
legacy prose line verbatim; typed kinds (`.engineStart`, `.engineStop`) are
added one log family per PR, and the `.raw` count is reported by
`natter trace stats` and must only go down (CONVENTIONS.md §5). `TraceSink`
is the fan-out point (`InMemorySink` for tests, `MultiSink`, `JSONLSink` for
the durable trace, `LegacyProseSink` for the human-readable prose a probe used
to grep). `FlightRecorder` stamps a kind with `t = at - epoch` and hands it to
every sink; it holds no clock of its own. Since PR 8.5 this module also holds
the pure logic behind `natter trace` (`Sources/natter/TraceCommand.swift`):
`TraceFile` (JSONL read/write), `TraceValidation` (schema/monotonic-t/header),
`TraceStats` (counts per kind), `TraceQuery` (kind-glob/grep filtering), and
`LegacyConverter` (prose → JSONL, the minimal counterpart to
`NatterTestSupport.LegacyTraceParser` that stays inside this module's own
dependency budget).

*Added 2026-09-28 (natter#204):* the `present.*` family, typed from the start
— `presentStart(steps:)`, `presentStep(step:of:file:lines:)`,
`presentPause(beforeStep:of:)`, `presentResume(step:of:)`,
`presentFinish(completed:result:)` — rendered as `present …` prose lines,
outside the golden decision vocabulary. `LegacyConverter` inverts only the
engine-lifecycle pair, so a prose log's `present …` lines convert to `.raw`
(losslessly, as `.raw` carries the line verbatim).

## Public surface

`RecordedEvent`, `EventKind` (+ `EventKind.allKindNames`), `TraceSink`,
`InMemorySink`, `MultiSink`, `JSONLSink`, `LegacyProseSink`, `FlightRecorder`,
`TraceFile`, `TraceValidation`, `TraceStats`, `TraceQuery`, `LegacyConverter`.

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
(the `"%8.2f <text>"` formatter and rotation-by-deletion), `JSONLRoundTripTests`,
`InMemorySinkTests`/`MultiSinkTests`, `RecorderClockTests`,
`EngineLifecycleKindTests`/`EventKindNamesTests` (the one converted family),
`LegacyConverterTests` (round-trips both `docs/traces/*.log` files
byte-identically through `natter trace timeline`), `TraceValidationTests`,
`TraceStatsTests`, `TraceQueryTests`, `TraceFileTests`.

*Added 2026-09-28 (natter#204):* `PresentationKindTests` (each kind's prose,
none starting like a decision, the JSONL round trip) and the new kinds in
`EventKindNamesTests`' samples.

## Open hazards

None carded yet. The nearest candidate — "every `EventKind` case is
reachable from `natter trace kinds`" — is pinned by `EventKindNamesTests`
directly rather than through an invariant card, since it is a same-module
consistency check, not a cross-cutting property.
