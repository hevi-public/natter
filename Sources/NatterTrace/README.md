# NatterTrace

> Verified against source: 2026-09-26, commit da55fa4, by Claude (natter#191); natter#204 notes added 2026-09-28 over cf07dcc by Claude (`present`, ADR 0018 decisions 6–7); natter#211 note added and restamped 2026-10-03 over 99ca1f0 by Claude (`present.note`)

## Purpose

The typed flight recorder (ADR 0006). `RecordedEvent`/`EventKind` is the event
vocabulary — `.raw(String)` is the single migration-debt case, carrying a
legacy prose line verbatim; typed kinds (`.engineStart`, `.engineStop`) are
added one log family per PR, and the `.raw` count is reported by
`natter trace stats` and must only go down (CONVENTIONS.md §5). The speech
timing kinds (`.ttsSynth`, `.ttsPlay`, natter#191) are the first family that is
new rather than converted: they replace no prose line, and render a new
`tts  synth`/`tts  play` line of their own. `TraceSink`
is the fan-out point (`InMemorySink` for tests, `MultiSink`, `JSONLSink` for
the durable trace, `LegacyProseSink` for the human-readable prose a probe used
to grep, and since natter#191 `SpeechTimingSink`: the speech-timing history,
appended across every live session, keeping only `engine.start` and the
`tts.*` kinds and tagging each line with its run. The file is created by its
first line, and a failed write is dropped rather than raised. `natter trace
query`/`stats` read it; `validate` rejects it by design, because `t` restarts
every run). `FlightRecorder` stamps a kind with `t = at - epoch` and hands it to
every sink; it holds no clock of its own. Since PR 8.5 this module also holds
the pure logic behind `natter trace` (`Sources/natter/TraceCommand.swift`):
`TraceFile` (JSONL read/write), `TraceValidation` (schema/monotonic-t/header),
`TraceStats` (counts per kind), `TraceQuery` (kind-glob/grep filtering), and
`LegacyConverter` (prose → JSONL, typing the engine and tts lines back, the minimal counterpart to
`NatterTestSupport.LegacyTraceParser` that stays inside this module's own
dependency budget).

*Added 2026-09-28 (natter#204):* the `present.*` family, typed from the start
— `presentStart(steps:)`, `presentStep(step:of:file:lines:)`,
`presentPause(beforeStep:of:)`, `presentResume(step:of:)`,
`presentFinish(completed:result:)` — rendered as `present …` prose lines,
outside the golden decision vocabulary. `LegacyConverter` inverts only the
engine-lifecycle pair (and, since natter#191, the `tts` lines), so a prose log's `present …` lines convert to `.raw`
(losslessly, as `.raw` carries the line verbatim).

*Added 2026-10-03 (natter#211):* `presentNote(step:of:stepStarted:)`,
`present.note`, rendered as `present note sent with the next turn: step
2/4 (playing)` or `(not started)`. It records the position of a cut-off
presentation when natter's note about it goes out with a user turn, not
the note's text.

## Public surface

`RecordedEvent`, `EventKind` (+ `EventKind.allKindNames`), `TraceSink`,
`InMemorySink`, `MultiSink`, `JSONLSink`, `LegacyProseSink`, `SpeechTimingSink`, `FlightRecorder`,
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
`NatterComposition/VoiceSession.swift`, and the typed kinds are recorded
from the same file: `.engineStart`/`.engineStop`, and `.ttsSynth`/`.ttsPlay`
from `SpeechPipeline`'s timing hook.

## Tests that cover it

`Tests/NatterTraceTests`: `LegacyLineFormatTests`/`LegacyProseSinkFileTests`
(the `"%8.2f <text>"` formatter and rotation-by-deletion), `JSONLRoundTripTests`,
`InMemorySinkTests`/`MultiSinkTests`, `RecorderClockTests`,
`EngineLifecycleKindTests`/`EventKindNamesTests` (the one converted family),
`SpeechTimingKindTests` (the tts lines, JSONL and prose round-trips, and
that neither line is a replay-golden decision), `SpeechTimingSinkTests` (the
kinds it keeps, the run tag, a silent run leaving no file, an unopenable path
costing nothing, two runs appending at once),
`LegacyConverterTests` (round-trips both `docs/traces/*.log` files
byte-identically through `natter trace timeline`), `TraceValidationTests`,
`TraceStatsTests`, `TraceQueryTests`, `TraceFileTests`.

*Added 2026-09-28 (natter#204):* `PresentationKindTests` (each kind's prose,
none starting like a decision, the JSONL round trip) and the new kinds in
`EventKindNamesTests`' samples. *Extended 2026-10-03 (natter#211)* with
`present.note` in each.

## Open hazards

None carded yet. The nearest candidate — "every `EventKind` case is
reachable from `natter trace kinds`" — is pinned by `EventKindNamesTests`
directly rather than through an invariant card, since it is a same-module
consistency check, not a cross-cutting property.
