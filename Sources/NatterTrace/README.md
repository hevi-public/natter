# NatterTrace

> Verified against source: 2026-09-18, by Claude (natter#49, commit 4 of the
> AirPods route-change fix — branch
> `claude/issue-49-audio-dies-on-airpods-route-change`)

## Purpose

The typed flight recorder (ADR 0006). `RecordedEvent`/`EventKind` is the event
vocabulary — `.raw(String)` is the single migration-debt case, carrying a
legacy prose line verbatim; typed kinds are added one log family per PR, and
the `.raw` count is reported by `natter trace stats` and must only go down
(CONVENTIONS.md §5). Two families exist: **lifecycle** (`engine.start`,
`engine.stop`, PR 0.3b) and, since natter#49, **audio recovery**
(`audio.configChanged`, `audio.recoveryAttempt`,
`audio.recoveryAttemptFailed`, `audio.recovered`, `audio.recoveryFailed`,
`audio.playbackDropped`, `audio.replayDisabled` — ADR 0014). The last two
joined the family in commit 4: `audio.playbackDropped` says a sentence was
scheduled, nobody cancelled it, and no frame of it rendered, and its `replay`
field distinguishes the first drop (a replay is coming) from the replay's own
drop (the sentence is lost); `audio.replayDisabled` is the replay circuit
breaker opening after `afterDrops` sentences lost in a row, recorded once per
session because a breaker that disables itself silently is the failure mode
this whole family exists to remove. The
recovery family carries the strategy
that was tried as a plain `String` rather than a `NatterAudio` enum, because
this module is a shared leaf and importing NatterAudio would make it one no
longer. `TraceSink`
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
`NatterComposition/VoiceSession.swift`, and the lifecycle kinds
(`.engineStart`/`.engineStop`) are recorded from the same file. Since
natter#49 the seven `audio.*` kinds are DECIDED in
`NatterClient/VoiceClient.swift` and reach the recorder as
`ClientEffect.record(_:)`, which the host applies — the first typed kinds
produced anywhere but the host itself.

## Tests that cover it

`Tests/NatterTraceTests`: `LegacyLineFormatTests`/`LegacyProseSinkFileTests`
(the `"%8.2f <text>"` formatter and rotation-by-deletion), `JSONLRoundTripTests`,
`InMemorySinkTests`/`MultiSinkTests`, `RecorderClockTests`,
`EngineLifecycleKindTests`/`EventKindNamesTests` (the converted families —
`EventKindNamesTests` pins `allKindNames` against every case's own `.name`,
so a kind the CLI cannot list is a build-time-visible failure),
`LegacyConverterTests` (round-trips both `docs/traces/*.log` files
byte-identically through `natter trace timeline`), `TraceValidationTests`,
`TraceStatsTests`, `TraceQueryTests`, `TraceFileTests`.

## Open hazards

None carded yet. The nearest candidate — "every `EventKind` case is
reachable from `natter trace kinds`" — is pinned by `EventKindNamesTests`
directly rather than through an invariant card, since it is a same-module
consistency check, not a cross-cutting property.
