---
status: accepted
date: 2026-09-24
deciders: Hevi (issue natter#43), with Claude
---
# 0015. Stop is acknowledged at gesture time by a `StopPhase` the lifecycle coordinator owns; a repeated Stop is ignored; a stop unconfirmed after 3s is shown as stopped

*Accepted 2026-09-26 by Hevi,* after testing the Stop button live in a build combining #173 (this change), #170 and #180, reporting it working, and asking for the merge and for this ADR to be marked accepted. #173 merged the same day as 7ab8d14. The length of the "Stopping…" window in the field is still not measured.

## Context

natter#43 (filed 2026-08-29 from a live voice session): tapping Stop "appears to do nothing at first", and the natural reaction, tapping again, is the wrong one during teardown. The issue put forward a hypothesis, that the UI waits for the underlying process to be torn down, and asked for it to be confirmed before a fix.

What the code does, read on 2026-09-24 at commit 924c27d:

- The button's label, tint and action are all derived from `viewModel.status.isRunning` (`ControlsBar.swift`). Nothing on the tap path changes any state the button reads.
- `AppModel.stop()` → `EngineLifecycleCoordinator.stop` sets `desiredRunning = false` and enqueues an op on the FIFO chain. That op waits for every earlier op, then hops onto the `VoiceSession` actor for `stop()`.
- `VoiceSession.stop()` → `stopInternal()` is await-free (INV-G3). It records `engine.stop`, closes the recorder, then stops the audio graph and recognizer (`VoiceClient.stopDevices`: `AVAudioEngine` tap removal and `stop()`), denies parked approvals, and calls `process.terminate()` on the `claude` harness and the TTS worker. **It does not wait for either process to exit.** Only then is the `.idle` snapshot emitted, and it still has to drain to the MainActor through the snapshot pump (or the waker's rescue path).

So the hypothesis is right in shape but wrong in its detail. The UI does stay in the old state until teardown finishes. The wait is not for a process, though. It is the chain, the actor hop, the synchronous audio-graph teardown, and the snapshot drain back. `AppDelegate`'s own comment already treats "a wedged AVAudioEngine teardown" as real enough to put a 3s deadline on quit (G7). How long this window is in the field has not been measured; this machine has no audio devices.

The behaviour was not an accident. It was signed off as accepted delta **E.2.1** in `docs/archive/actor-refactor-spec.md` §E.2: "`isRunning` flips back only when the `.idle` frame drains — a fast Stop-then-click-again calls `stop()` twice instead of toggling". `EngineLifecycleAcceptedDeltaTests.stopButtonEdge` pinned it. natter#43 is the owner asking for it to change. That is why this is an ADR and not just a PR paragraph.

## Decision

A Stop gesture moves a `StopPhase` (`none` → `stopping`) **synchronously, inside `EngineLifecycleCoordinator.stop`**, before it returns. The app mirrors the phase into `AppModel.stopPhase`, a `@Published` display mirror written only by the coordinator's callback. The button shows "Stopping…", is disabled, and every control that needs a running session treats the session as not running.

- **Repeated Stop.** While a stop is `stopping` and no Start has come in since, another `stop` call is a no-op. This replaces E.2.1: the engine is stopped once, not twice. A Stop that follows a Start is a real gesture and goes through, so last-gesture intent (R4, E.2.9) is unchanged.
- **Confirmation.** The chain op that ran `engine.stop()` and `settle` clears the phase to `none`. From then on the view model's `status` is the whole truth again.
- **Hang.** A second, independent unstructured task sleeps `stopDeadline` (3s, the same budget as the quit path). If the phase is still `stopping` for the same stop, it moves to `timedOut` and calls `onStopTimedOut`. `timedOut` is shown as stopped (the Start button), because the user's intent is stopped. The stop op is **not** abandoned: it stays at the head of the chain, so a Start queues behind it and never starts over a wedged teardown. If the op ever returns it settles as usual and clears the phase. A Start gesture also clears `timedOut`.
- **Record.** The app writes the timeout to the unified log (`Logger` subsystem `local.natter.app`, category `lifecycle`). It does not go to the flight recorder. The recorder belongs to the engine that is wedged, and `stopInternal` closes it before it touches the audio graph, so the line would have nowhere to land. It is also not a `.raw` event, which `CONVENTIONS.md` §5 says may only go down.

## Alternatives rejected

- **A `.stopping` case on `ChatStatus`.** This is what "a real state in the session state machine" suggests at first. But `ChatStatus` is a wire type, composed by the engine on its actor. The engine can only publish `.stopping` after the same chain wait and actor hop the fix is meant to skip, so the acknowledgement would still be late. It would also add a case to an exhaustive enum that the CLI, the status capsule, the sidebar and the protocol tests all switch over. The lifecycle coordinator is already the app's engine-lifecycle state machine. It is the one place that knows synchronously that a stop was asked for and asynchronously when it returned.
- **Button-local `@State` in `ControlsBar`.** Cheapest, but not testable here (SwiftUI gestures cannot be synthesized headless). It would also be lost when `ChatView` is rebuilt across an engine swap, and it is exactly the "side effect of the view" the issue asks to avoid.
- **A timeout that cancels or abandons the stop op** (a task group or `withTimeout` around `engine.stop()`). A wedged `AVAudioEngine` teardown ignores cancellation (review P1, R2). Dropping the op out of the chain would also let a following Start run while the old engine still holds the mic tap, which is G6/H10's two-live-taps hazard. The two-racer shape keeps FIFO intact.
- **Falling back to the mirror after the deadline** (`timedOut` = `none`). The button would flip back to "Stop" on an engine the user already stopped, and the natural reaction is the second tap this issue is about.
- **Sound cue.** The issue suggests it as optional. Left out: there is no speaker on the machine this was built on to judge it by, and the `.sent`/cue path has its own freeze-era constraints (L2). It can be added later on top of `onStopPhaseChange`.

## Consequences

- E.2.1 is superseded. The test that pinned it now pins the new behaviour and says so in its display name. The archived spec keeps its text, with a dated pointer here.
- A phase that belongs to the chain, not to one engine: if the user switches conversation while a stop is still `stopping`, the new conversation's button also reads "Stopping…" until the old stop returns (or times out). That is honest, because FIFO means nothing can start before then. It may still look odd.
- After a `timedOut`, a Start clears the override while the hung stop is still queued. The mirror still shows the old running status, so the button reads "Stop" again until the stop returns. The edge is bounded and visible, and the unified-log line is there to find it.
- *Update 2026-09-26 (natter#181):* `stopInternal` now closes the recorder last, after the teardown's own lines, so the Record bullet's reason as written ("closes it before it touches the audio graph, so the line would have nowhere to land") no longer holds. The decision stands for the reason beside it. The recorder belongs to the engine whose actor is stuck in the teardown that timed out, so a line sent there from the coordinator would wait for that same teardown. The `.raw` debt rule also still applies.
- The talk key (`KeyMonitor`) and the sidebar's "running" test still read the mirror alone. During `stopping` they can send a gesture into the dying engine's cleared continuation, which is a no-op (E.2.8). They were left out of this change on purpose.
