# Plan: move ChatEngine off the MainActor

> **Archived 2026-09-13 (PR 8.4): historical, superseded, not maintained
> further.** A completed plan — the actor refactor it lays out shipped, and
> the client/server re-architecture that followed it (ADR 0001) is a
> separate, later decision. Its "Traps" section is folded into
> `docs/invariants/` as cards (see `docs/actor-refactor-spec.md`'s archived
> header for the ledger these came from) and into `docs/adr/` where a trap
> was really a decision with alternatives rather than a property to test.
>
> Successors: `docs/invariants/`, `docs/adr/`,
> `docs/design/2026-09-12-rearchitecture-plan.md`.

Decision made 2026-08-26 after waker v5 failed. This plan is written to be
executed by a fresh session without re-deriving anything.

## STATUS (2026-08-26, overnight)

**Steps 1–3 are DONE and committed** on branch `actor-refactor`:
`9024c8d` (EngineViewModel, engine still MainActor) → `19c79b1` (the actor
flip) → `867ab36` (AppModel async lifecycle + `.terminateLater`).
The package builds with zero new warnings; the decision logic is provably
byte-identical (see DEBUGGING-HANDOFF round 12); headless no-audio sessions
run the full loop with zero stalls and zero consumer lag.

**Step 4 (field verification) is the user's — it is the only thing that can
confirm the cure**, because it needs speech and an occluded window. **Step 5
(delete the EventLoopWaker) must wait for a clean step 4**; the waker is
still in place and still harmless.

Three deliberate deviations from the plan text below, each evidence-driven
(do not "fix" them back): `restorePendingSpeech(_:)` became an **init
parameter**, not an Event (an Event before `start()` hits a nil continuation
and silently destroys the user's words); swap correctness reads
**`EngineFinalState` returned by `stop()`**, not the VM mirror (the mirror is
stale by design under coalescing); `noteExternal` became a `nonisolated`
yield of an `.appNote` event. Rationale and the full hazard ledger live in
[actor-refactor-spec.md](actor-refactor-spec.md).

## Why (one paragraph of evidence)

The app freezes 12–54s whenever macOS stops draining **MainActor jobs**.
Measured, not guessed: the tick instrumentation shows ticks produced every
250ms and handled seconds late in bursts (`tick consumer lag 26.5s`);
waker v3 stats proved the **event pump stays alive** through freezes
(synthetic NSEvents delivered 4×/s, received≈posted); v4 proved
WindowServer-routed CG input events don't drain it; v5 proved forcing
`needsDisplay` per probe doesn't either. Only real user presses drain it,
one job per press. Meanwhile the **cooperative pool demonstrably stays
alive** through every freeze (the ticker thread, STT pump, claude pump,
and waker thread all kept running). Conclusion: nothing hosted on the
MainActor can be trusted with realtime work in this app on this macOS;
the engine must live on its own actor. Full history:
[DEBUGGING-HANDOFF.md](DEBUGGING-HANDOFF.md) rounds 4–11.

## Target architecture

```
producers (unchanged)                 actor ChatEngine            MainActor
mic tap thread ──┐                 ┌──────────────────┐        ┌───────────────┐
stt pump task ───┤ AsyncStream     │ event loop +     │ UI     │ EngineViewModel│
claude pump ─────┼───<Event>──────▶│ ALL state +      │ snap-  │ @Published:    │──▶ SwiftUI /
ticker thread ───┤ (thread-safe    │ endpoint/gate/   │ shots─▶│ status,        │    CLI renderer
play worker ─────┤  yield)         │ calibration/     │        │ transcript,    │
UI controls ─────┘                 │ send logic       │        │ partialText,   │
                                   └──────────────────┘        │ micOpen,       │
                                                               │ sessionID,     │
                                                               │ pendingSpeech  │
                                                               └───────────────┘
```

- `ChatEngine` becomes `actor ChatEngine` (default executor → cooperative
  pool). The event loop is an actor method:
  `func run() { for await event in events { handle(event) } }`, started by
  `start()`.
- **EngineViewModel** (`@MainActor final class, ObservableObject`) is the
  only thing SwiftUI/CLI observe. The actor pushes immutable `UISnapshot`
  structs (status, transcript, partialText, micOpen, claudeSessionID,
  pendingSpeechText) through an
  `AsyncStream<UISnapshot>(bufferingPolicy: .bufferingNewest(1))` —
  **latest-wins coalescing** so a starved MainActor never builds a backlog
  and always applies the freshest state on recovery. UI lag during an OS
  freeze becomes cosmetic; the engine keeps hearing, deciding, and
  sending.
- Public control API stays **synchronous and callable from anywhere**:
  `sendNow()/interrupt()/micPress()/micRelease()/micToggle()/sendText(_:)/noteExternal(_:)`
  are `nonisolated` funcs that yield into the Event stream exactly as
  today (the continuation is already thread-safe; hold it in a locked box
  set at start). `restorePendingSpeech(_:)` becomes an Event too.
- `start()` and `stop()` become `async`. `pendingSpeechText` (read by
  AppModel during engine swaps) moves to the VM mirror — AppModel reads
  `viewModel.pendingSpeechText` instead of the engine.

## Execution steps (each compiles + is verifiable)

1. **Introduce EngineViewModel while the engine is still @MainActor.**
   Engine writes to the VM instead of its own @Published (keep the
   snapshot/coalescing plumbing from day one). ChatView/AppModel/CLI
   renderer observe the VM. AppModel exposes `(engine, viewModel)` pairs;
   `bindEngine` sinks move to `viewModel.$transcript` /
   `$claudeSessionID`. Behavior must be identical — verify with one
   headless CLI run (recipes in DEBUGGING-HANDOFF).
2. **Flip `@MainActor final class ChatEngine` → `actor ChatEngine`.** Let
   the compiler drive: `handle(_:)` and all helpers become actor-isolated
   (mostly no source change), `start/stop` async, control funcs
   `nonisolated`. Watch items:
   - the AsyncStream *consumer* Task must be created inside the actor;
   - `openDebugLog`/`log` are actor-isolated (fine — all logging happens
     in handlers);
   - AVFoundation setup (AVAudioEngine, taps, SpeechAnalyzer,
     `prepareToAnalyze`) runs on the actor — none of it is
     MainActor-bound; `ensureMicrophoneAuthorization` is thread-agnostic;
   - Earcons (NSSound) work off-main;
   - the AVAudioEngineConfigurationChange observer already just yields an
     Event;
   - `beginActivity`/`setpriority` calls: keep, location irrelevant.
3. **AppModel async flows.** `applyToSelectedChat`/`select`/`delete`/
   `stop` wrap engine teardown in Tasks, but **must await the old
   engine's `stop()` before `start()`ing the replacement** (two live mic
   taps otherwise). Pattern: capture pendingSpeech from VM → `Task {
   await old.stop(); let new = ChatEngine(...); … await new.start() }` —
   AppModel funcs stay sync for SwiftUI, ordering lives inside one Task.
   App termination: `applicationShouldTerminate` → `.terminateLater` +
   `Task { await engine?.stop(); store.saveNow(...);
   NSApp.reply(toApplicationShouldTerminate: true) }` (the current
   synchronous `prepareForTermination` can't await).
4. **Field verification.** One headless CLI run per mode (open + toggle;
   recipes in the handoff doc), then a bundled session with the window
   OCCLUDED while talking — the historical trigger. Success criteria:
   zero `tick consumer lag` lines (ticks now drain on the actor), sends
   fire on pauses hands-off, transcript view may lag while occluded but
   catches up on focus — that part is cosmetic and expected.
5. **Cleanup pass.** Keep EventLoopWaker initially (it costs nothing and
   still smooths UI drains); after a verified-good field session, gate it
   off and re-verify — if the engine stays perfect, delete it, its
   ChatView monitor hooks, and the CGEvent/needsDisplay code; update
   BUNDLING.md and DEBUGGING-HANDOFF.md. The waker's delivery-counter
   plumbing (`noteExternal`, stats) can go with it.

## Traps (learned tonight, do not rediscover)

- `open` does NOT relaunch a running app — `make-app.sh` quits the old
  instance; never test a "new build" without confirming process start
  time vs commit time (`ps -o lstart`).
- The engine's flight recorder is the ground truth:
  `~/Library/Application Support/SpeechChat/engine-debug.log`. The
  watchdog lines (`EVENT LOOP STALL`, `tick consumer lag`) are the
  regression metric for this refactor — they should simply vanish.
- claude keys sessions to cwd (bundle pins it to the project root via
  `AppModel.withDefaultWorkspace`); keep that in engine swaps.
- Don't touch the endpointing/calibration logic while refactoring — it is
  field-tuned (rounds 1–3) and unrelated to the freeze.
- SwiftPM SourceKit diagnostics lag badly after cross-target edits;
  `swift build` is the truth.

## Estimate

2–4 focused hours: step 1 ≈ 45min, step 2 ≈ 60–90min (mechanical but
wide), steps 3–5 ≈ 60min including field verification.
