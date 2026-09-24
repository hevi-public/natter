---
status: accepted
date: 2026-09-13
deciders: Hevi, with Claude
---
# 0012. The event loop's host actor lives in the composition layer, not in NatterClient

## Context

PR 8.1 deletes the `ChatEngine` façade and the `SpeechChatCore` target. The question it has to answer is where the thing that is left goes: one actor holding the single merged event loop, the flight recorder, the startup/teardown sequence, the nonisolated control surface, and the appliers that carry out the effect lists the two halves return.

The plan and the design document both nominate NatterClient. Plan §1.6 and target-architecture §E.1 say `actor VoiceClient`, "same shape as today's engine: merged `AsyncStream<ClientEvent>`, `handle(_:)` with zero awaits, nonisolated control funcs, `viewStates` finished only in `deinit`, rescue box", and the 8.1 bullet says "executables import `Natter*`". Plan §1.2 forbids a client module importing a server module, so the nominated shape needs the host to reach the server only through `NatterProtocol` — which is why `InProcessLink` and the three transport protocols exist (ADR 0003).

What that nomination did not account for is the **effect vocabulary**. Since PRs 5.2, 5.3 and 6.1 the conversation is a pure reducer whose output is a list of effects the host carries out (ADR 0009), and the approval queue is a second one. The host therefore contains three exhaustive switches: over `NatterClient.ClientEffect`, over `NatterConversation.ConversationEffect`, and over `NatterApprovals.ApprovalEffect`. The order of those switches **is** the behaviour — `BARGE-IN` before `.stopSpeaking` before the deny-all responses before `.harnessInterrupt`, the granted cue ahead of `.respond`, `.finishOpeningMic` after the interrupt it asked for — and that ordering is what the replay goldens and the `verify-*.sh` probes pin. A host in a client module cannot name two of those three enums.

So the host is a both-halves component by construction, and §1.2 already names where both halves may be imported: the app layer.

## Decision

The host is **`actor VoiceSession` in a new library target `NatterComposition`**, which is what remains of `SpeechChatCore` after the façade, the four `*Reexports.swift` typealias files and `Support.swift` are deleted. `NatterClient.VoiceClient` keeps its name and stays the `final class` the host owns and calls synchronously; `ClientBackends` (the audio/recognizer/synthesizer factories) moves into NatterClient beside it, and only the agent factory stays in the composition layer. Only the executables and their test targets may depend on `NatterComposition`; the architecture check enforces it.

Both halves stay confined to this actor's executor — direct synchronous calls in both directions through a lock-guarded `InProcessLink` that still passes every envelope through the JSON codec. That is ADR 0003's rule for the pivot, unchanged, and it is what keeps `handle` (65 code lines) and `stop()` at zero `await`: G2 (no await in the event path), G3 (`stop()` returns post-stop truth synchronously), H1 (the CLI reads the actor, not the mirror), H2 (`viewStates` finished only in `deinit`) and R5 (`stop()`'s field-capture order) all hold exactly as they did before the target was renamed.

**What changes when a network transport arrives.** The seam does not move, because the only thing that is in the wrong place today is the effect application, and a remote server does not hand its effects to a client at all:

- The server side's effects become the server process's own business. `SessionServer` applies `ConversationEffect` and `ApprovalEffect` itself — it already owns the harness, the store and the recorder — and what crosses the wire is `ServerMessage`s, which the client already folds through `ClientProjection`. The two switches that force the host into the composition layer leave with them.
- What is then left in the host is the client's own loop plus `[ClientEffect]`, which is exactly plan §1.6's `actor VoiceClient`, and it can move into NatterClient with a `ClientTransport` in place of the link. `NatterComposition` shrinks to `InProcessComposition.make` plus `ChatConfig` — the in-process deployment's wiring — and a `natterd` target appears beside it with `NatterServer` plus a listener.
- `stop()` becomes `async` at that point and the lifecycle coordinator is adapted, as ADR 0003 already says and as its own decision. So does the narration re-entry, which is the one unstructured thing in the design.

Nothing about the modules below the host depends on which side of that change we are on: every client step returns effects and takes `now`, and both reducers are pure. That is what makes this a move of one type rather than a re-cut.

## Alternatives rejected

- **`actor VoiceClient` in NatterClient now, reaching the server through a `SynchronousServerPort` protocol in NatterProtocol.** This is the shape the plan asks for, and the protocol is the easy half. The hard half is that the host would still have to *apply* `ConversationEffect` and `ApprovalEffect`, so either those two enums move into NatterProtocol — 60-odd cases of server-internal vocabulary on the wire module, including `PermissionAsk`-carrying narration control, which is the opposite of what §1.3 means by "the wire" — or the effect application moves into `SessionServer`, which then needs to call back into the client (`speak`, `interruptPlayback`, the cues, the chunker) and so needs NatterClient, which is the same forbidden edge pointing the other way.
- **Split the host: the loop in NatterClient, an adapter in the composition layer that owns `SessionServer` and applies its effects.** Rejected on risk, in the PR whose whole obligation is that the flight-recorder lines stay byte-identical. The adapter would need the recorder and the client object, so the ordering guarantees that are currently one `for` loop over one array would become a conversation between two objects across a protocol; every golden would be re-earned rather than preserved. It also buys nothing the bullet above does not, since the adapter is still "the place both halves meet".
- **Keep the host in an unrenamed `SpeechChatCore` and stop at deleting the typealiases.** Rejected because the name is the problem: "core" invites new code, and the target could not be Swift 6 while it was the legacy dumping ground. `legacyV5` also has to shrink when a target vanishes, and a target that keeps its name keeps its entry.
- **Put the host in the two executables.** Rejected: there would be two copies of the event loop, and `NatterCompositionTests`/`NatterReplayTests` could not build one (a test target cannot depend on two executables, and `@testable` into an executable is what PR 0.1 already called the exception it wants exactly one of).

## Consequences

- `legacyV5` shrinks to four names (`speechtest`, `SpeechChatApp`, `LayoutLoopProbe`, `TranscriptViewKit`), all of which 8.2 renames rather than migrates: the last ~1,000 lines of the old monolith are now Swift 6 with warnings as errors. It compiled with no new `@unchecked`, no `nonisolated(unsafe)` and no silenced warnings, which is some evidence that 6.2/6.3 left it in the right shape.
- The executables name each type's declaring module, so what a file imports is now a readable statement about what it touches — and `check-architecture.py` checks it. The cost is that the app and the CLI gained five and four edges respectively, every one of them to a module whose types they already used through the façade.
- `ApprovalResolved` exists in both NatterApprovals and NatterProtocol (plan §5.4 recorded it), and the typealias was what hid the ambiguity. The few sites that see both now qualify with the module, which is what that note said they should do.
- The plan's §1.6 row and target-architecture §E.1's NatterClient row are superseded by this ADR for the question of *where* the actor is; everything they say about its *shape* (merged stream, zero-await `handle`, nonisolated control funcs, `viewStates` finished in `deinit`, rescue box) is true of `VoiceSession` today.
- *Amended 2026-09-24 by ADR 0016:* "only the executables and their test targets may depend on it" now also admits `NatterAppModel`, the app's state machine moved out of the `NatterApp` executable so `NatterHost` can host it. The rule moves up one level with it: only executables and `NatterAppModelTests` may depend on `NatterAppModel`.
