# NatterSupport

> Verified against source: 2026-09-13, commit cf544c7, by Claude (PR 8.4); trace paths re-verified 2026-09-26 against da55fa4 by Claude (natter#191, and the fixes from its review)

## Purpose

The Foundation-only leaf every other module may import. It owns three things
no other module is allowed to: the one sanctioned read of the process
environment (`TraceConfig`, `ProcessEnvironment`), the clock/tick seams that
let a test drive time deterministically (`EngineClock`/`ManualClock`,
`TickSource`/`ManualTickSource`), and the small set of primitives (`CLIError`,
`Epoch`, `GateFlag`, `LockedBox`) moved verbatim out of the pre-refactor
`SpeechChatCore/Support.swift`. Since PR 5.2/6.3 it also holds the one piece
of the spoken-answer rule both the client and server side of the seam need
(`ApprovalVoiceAnswer`, `AnnouncementEcho`) — it can live only here, because
`NatterProtocol` needs the classifier's output type and a client module may
not import a server module. Since PR 7.4 it owns `AppSupportLocator`, the
single owner of the Application Support folder name, including the one-time
`SpeechChat` → `Natter` folder migration (PR 8.3). Since natter#191 that folder
also holds the speech-timing history (`speechTimingFile`,
`speech-timing.jsonl`), which `TraceConfig` resolves as on by default.
`NATTER_SPEECH_TIMING_LOG` moves it, or, set but empty, turns it off, which
the probes do (`scripts/lib/trace.sh`). Whether a session writes to it is the
composition's decision, not this module's.

## Public surface

`AppSupportLocator`, `AnnouncementEcho`, `ApprovalVoiceAnswer`, `CLIError`,
`EngineClock`/`SystemClock`/`ManualClock`, `Epoch`, `GateFlag`, `LockedBox`,
`ProcessEnvironment`, `SpokenText`, `TickSource`/`ThreadTickSource`/
`ManualTickSource`, `TickHandle`, `TraceConfig`.

## What it must never depend on

Nothing — `NatterSupport` has no dependencies (`architecture/modules.json`).
It is the bottom of the DAG; every other `Natter*` module (directly or
transitively) depends on it, so an import running the other way would be a
cycle the architecture check refuses.

## Events it emits

None. It defines the *paths* a recorder writes to (`TraceConfig`) but never
records an event itself — that stays with whoever holds the recorder
(`NatterTrace.FlightRecorder`, hosted by `NatterComposition`).

## Tests that cover it

`Tests/NatterSupportTests`: `AppSupportLocatorTests`, `AppSupportMigrationTests`
(the `SpeechChat` → `Natter` one-time move, 12 rows), `ApprovalVoiceAnswerTests`,
`ManualClockTests`, `ManualTickSourceTests`, `ProcessEnvironmentTests`,
`SystemClockTests`, `ThreadTickSourceTests`, `TraceConfigTests`.

## Open hazards

None carded yet against this module specifically; `TraceConfig`'s env-read
rule is enforced mechanically by `scripts/check-architecture.py` rather than
by an invariant card (a mechanical dependency check, not a behaviour a unit
test states as a property).
