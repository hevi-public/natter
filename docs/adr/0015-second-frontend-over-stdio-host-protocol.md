---
status: proposed
date: 2026-09-24
deciders: Hevi (asked for the spike and chose the sidecar shape), with Claude
---
# 0015. A second frontend drives the engine through a device-local host protocol over anonymous pipes

## Context

On 2026-09-24 Hevi asked, out of curiosity, what it would take to give natter a Rust + GPUI (Zed's UI framework) frontend: what would have to change, what transfers, what does not. A read-only survey of the tree at `924c27d` found three places a frontend could attach:

- **The wire** (`NatterProtocol`, ADR 0001). It is a designed seam, but it is the wrong one for a same-device UI: it deliberately carries no audio-holder facts (mic open, partial transcript, speaking), it has no conversation list, no subscribe message and no transport (the async transport family was removed on 2026-09-17, ADR 0003's "As implemented" note). A frontend on it would be a text-and-touch second device, and building it means doing natter#36's network split and ADR 0012's effect relocation first.
- **In-process**, the Swift engine built as a library and linked into the Rust binary through a C ABI.
- **The view seam** the SwiftUI app already uses: `ClientViewState` frames out of `VoiceSession`, its nonisolated control calls in.

Everything below the view seam — `AVAudioEngine` with voice-processing echo cancellation, `SpeechAnalyzer`, `AVSpeechSynthesizer` and the MLX TTS worker, `NSSound` cues, the FoundationModels narrator, the approval path, the reducer, the agent harness — is Apple-framework-bound or security-bearing, and the field-tuned client code is pinned by replay goldens. None of it is worth porting to get a different UI toolkit.

Hevi chose the sidecar shape below over the other two in the planning session.

## Decision

A frontend in another process drives **`NatterHost`**, a Swift executable that hosts the engine headless, over **anonymous pipes** (the child's stdin and stdout), one JSON value per line. The messages are **`NatterHostProtocol`**: `HostMessage` out (`hello`, `view`, `exited`), `HostCommand` in (the controls the SwiftUI app has, plus `resync` and `shutdown`). The first version hosts one `VoiceSession` exactly as `natter chat` does. Hosting `AppModel` (the conversation list and settings) is a later step that needs `AppModel` out of the `NatterApp` executable first.

The rules that make it safe:

1. **The host protocol is device-local IPC and never the wire.** It carries the audio-holder facts ADR 0001 keeps off the wire, so it must not go on a network socket or be merged into `ServerMessage`/`ClientMessage`. `NatterHostProtocol` depends on `NatterProtocol` only to reuse its value types, so both protocols share one JSON dialect: synthesized Codable, `secondsSince1970`.
2. **Anonymous pipes only.** No named socket and no FIFO, because any process running as this user could open one. That includes the gated agent's own Bash tool, which could then answer its own approval asks. Whoever spawned the host is the only one holding the other end of its pipes.
3. **The protocol moves off fds 0 and 1 at startup.** Library code prints to stdout, and the TTS and venv helpers spawn subprocesses that inherit stdin. The host `dup`s both descriptors to close-on-exec copies, points fd 0 at `/dev/null` and fd 1 at stderr.
4. **Losing the frontend means stopping the engine.** Stdin EOF, a failed write, or `shutdown` all go through `VoiceSession.stop()`, bounded at 3 s like the app's quit. `stop()` refuses every parked ask before the harness goes (`NatterCompositionTests/StopRefusesParkedAskTests`). A host never outlives its frontend with a live mic or an ask left waiting.
5. **The host owns every approval string.** The card's title (`PermissionAsk.friendlyName`) is computed host-side. A `decide` command names the ask by `requestID` and enters through `VoiceSession.decidePermission(requestID:_:)`, the same touch path as the SwiftUI card's buttons.
6. **Views are newest-wins, and the transcript is a patch against what was last written.** The writer thread may drop frames when the frontend is slow, so each frame's transcript is diffed at write time against the last frame actually written (`ViewFrameComposer`). A frontend orders frames by `(engineGen, seq)`, because `seq` restarts for every engine.
7. **Separate data.** A frontend launches the host with its own `NATTER_*_FILE` and trace paths, so it never races `Natter.app` on `conversations.json` or the flight recorder.

## Alternatives rejected

- **In-process through FFI** (a Swift dynamic library with `@_cdecl` entry points). Rejected for isolation, not performance:
  - Two language runtimes and two toolchains would build into one binary, and a crash in either takes down both.
  - Swift's MainActor and GPUI's foreground executor would share one main thread.
  - The freeze family (MainActor jobs starving while the main thread waits in the AppKit event loop, `docs/archive/DEBUGGING-HANDOFF.md`) is **not** a reason either way: GPUI is also an AppKit application, so it may freeze the same way. That is a hypothesis the spike measures (apply lag from `emittedAt`) rather than assumes.
- **A second client on the wire.** Rejected as the first step: it forces natter#36's decisions (network transport, `stop()` becoming async, `SessionServer` applying its own effects per ADR 0012) and still gives a frontend without mic state, partial speech or conversation management. It remains the right shape for a frontend on *another device*.
- **Port the client half to Rust.** Rejected: `SpeechAnalyzer` is a Swift async API; echo cancellation, endpointing and dedup are field-tuned and pinned by 16 replay goldens; and the approval path is security-bearing. Porting any of it changes the toolkit's risk, not just the UI.
- **A `natter host` subcommand instead of a new executable.** Rejected because `natter` is still Swift 5 (CONVENTIONS §4), and new code goes into a Swift 6 target.

## Consequences

- There are now two frontends to keep in step with engine behaviour. The host protocol's fixtures (`Tests/NatterHostProtocolTests/Fixtures/host-protocol/`, one per case) are the contract: the Rust mirror decodes the same files, so a Swift change that alters a shape is a visible fixture diff. A breaking change bumps `HostProtocolVersion`.
- `decide` is a new decision-input channel. PRs that change it answer the security checklist; `docs/SECURITY-REVIEW-CHECKLIST.md`'s "when it applies" list names the host-protocol paths.
- `scripts/verify-host.sh` drives the host headless with a real `claude`: a typed turn, and an ask left unanswered when the command pipe closes.
- What natter#36 changes later stays inside `NatterHost`. When `VoiceSession` becomes a network client, the host is rewired and the frontend does not notice.
- Found while building this, not changed by it: `VoiceSession.stopInternal()` closes the flight recorder before `denyPendingApprovals`, so a teardown refusal (`perm deny-all (engine stop)`) never appears in any trace (verified 2026-09-24 against a real run).
- *As implemented 2026-09-24 (the follow-up PR after ADR 0016):* `NatterHost` hosts `AppModel`, not a bare `VoiceSession`, and the protocol is version 2 (`sidebar`, `newConversation`/`select`, `ViewFrame.conversationID`).
  - Rule 4's shutdown is now the app's own quit sequence: flush, race `shutdownForTermination` against 3 s, flush.
  - A data-directory `flock` stops a second host from overwriting the first's store.
  - `--resume` is gone, because each conversation carries its session id.
  - Device flags are applied to the host's preferences, as the settings sheet does (ADR 0011).
