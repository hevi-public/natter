# NatterSupport

> Verified against source: 2026-09-13, commit cf544c7, by Claude (PR 8.4); trace paths re-verified 2026-09-26 against da55fa4 by Claude (natter#191, and the fixes from its review); child-stdin notes added 2026-09-28 over 77750f8 by Claude (ADR 0020, child-stdin writes); `canvasArchiveDirectory` added 2026-10-06 over 3b4d506 by Claude (natter#233; `AppSupportLocatorCanvasArchiveTests` pass)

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

*As implemented 2026-09-28 (ADR 0020):* it also owns `ChildStdin`, the stdin
pipe of a child process. `ChildStdin` turns SIGPIPE off on its own write
descriptor (`F_SETNOSIGPIPE`) and writes with the throwing
`write(contentsOf:)`, so a write to a child that has exited is an error the
caller handles, not the end of the app. It lives here because `NatterAgent`
(`claude`) and `NatterSpeech` (the TTS worker) both spawn children, and
neither may import the other.

## Public surface

`AppSupportLocator`, `AnnouncementEcho`, `ApprovalVoiceAnswer`, `ChildStdin`,
`CLIError`, `EngineClock`/`SystemClock`/`ManualClock`, `Epoch`, `GateFlag`,
`LockedBox`, `NatterSupportModule`, `ProcessEnvironment`, `SpokenText`,
`TickSource`/`ThreadTickSource`/`ManualTickSource`, `TickHandle`,
`TraceConfig`.

## What it must never depend on

Nothing — `NatterSupport` has no dependencies (`architecture/modules.json`).
It is the bottom of the DAG; every other `Natter*` module (directly or
transitively) depends on it, so an import running the other way would be a
cycle the architecture check refuses.

## Events it emits

None. It defines the *paths* a recorder writes to (`TraceConfig`) but never
records an event itself — that stays with whoever holds the recorder
(`NatterTrace.FlightRecorder`, hosted by `NatterComposition`).

*Added 2026-10-06 (natter#233):* `AppSupportLocator.canvasArchiveDirectory`,
the folder of per-conversation archived Display panels
(`NatterPersistence.CanvasArchiveStore`). It is always a sibling of
`conversationsFile` (`<directory>/display-archive` unredirected), so a probe
that sets `NATTER_CONVERSATIONS_FILE` redirects the archives with it; it has no
override of its own and is not part of the `SpeechChat` migration, since the
folder did not exist before.

## Tests that cover it

`Tests/NatterSupportTests`: `AppSupportLocatorTests`, `AppSupportLocatorCanvasArchiveTests` (natter#233: the Display archive folder is `display-archive` beside the conversations file, and follows `NATTER_CONVERSATIONS_FILE`), `AppSupportMigrationTests`
(the `SpeechChat` → `Natter` one-time move, 12 rows), `ApprovalVoiceAnswerTests`,
`ChildStdinDeadReaderTests` (exit tests: a write to a child that has exited,
or after `close()`, throws and does not kill the process),
`ChildStdinDeliveryTests` (a live child still gets every byte), `ManualClockTests`, `ManualTickSourceTests`, `ProcessEnvironmentTests`,
`SystemClockTests`, `ThreadTickSourceTests`, `TraceConfigTests`.

## Open hazards

None carded yet against this module specifically; `TraceConfig`'s env-read
rule is enforced mechanically by `scripts/check-architecture.py` rather than
by an invariant card (a mechanical dependency check, not a behaviour a unit
test states as a property).
