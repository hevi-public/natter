# NatterSupport

> Verified against source: 2026-09-18, by Claude (natter#49, commit 4 of the
> AirPods route-change fix — branch
> `claude/issue-49-audio-dies-on-airpods-route-change`)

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
`SpeechChat` → `Natter` folder migration (PR 8.3).

## Public surface

`AppSupportLocator`, `AnnouncementEcho`, `ApprovalVoiceAnswer`, `CLIError`,
`EngineClock`/`SystemClock`/`ManualClock`, `Epoch`, `GateFlag`, `LockedBox`,
`PlaybackOutcome`, `ProcessEnvironment`, `SpokenText`,
`TickSource`/`ThreadTickSource`/`ManualTickSource`, `TickHandle`,
`TraceConfig`.

`PlaybackOutcome` (natter#49, 2026-09-18) is here for the same reason `Epoch`
is: it is the vocabulary of the playback closure `NatterAudio` supplies and
`NatterSpeech.SpeechPipeline` consumes, and those two modules are siblings that
may not import each other, so the only place both can name it is this leaf.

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
