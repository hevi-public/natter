# Natter re-architecture plan

## Context

**What Natter is.** A voice-first macOS client for talking to an AI coding agent hands-free. Swift Package (`swift-tools-version 6.2`, macOS 26, toolchain Swift 6.2.3), four targets: `SpeechChatCore` (library), `SpeechChatApp` (SwiftUI), `speechtest` (CLI + test fixture), `LayoutLoopProbe` (GUI regression harness). ~8,250 lines of Swift, ~4,900 lines of docs, zero unit tests, zero external dependencies, no CI. It drives the Claude Code CLI (`claude -p --input-format stream-json ... --permission-prompt-tool stdio`), does STT with Apple `SpeechAnalyzer`, TTS via a Python/MLX Kokoro worker or `AVSpeechSynthesizer`, and on-device approval narration via `FoundationModels`. Repo: `hevi-public/natter`, clone at `/Users/hevi/Projects/claude_code/natter_refactor/natter` (main `f396a1a`, clean). Vault notes: `/Users/hevi/Projects/claude_code/natter_refactor/BrainDump/personal/projects/natter/`.

**The problem.** `Sources/SpeechChatCore/ChatEngine.swift` is a 2,829-line `public actor` with ~84 stored properties and at least nine responsibilities: audio graph, voice gating and calibration, utterance assembly and endpointing, claude subprocess turn lifecycle, TTS queueing and playback, two cue schedulers, tool-permission flow, UI snapshot publishing, and its own flight-recorder logging. `handle(_:)` (lines 1577–2278) is one ~700-line switch over 24 event cases; `stopInternal()` manually resets ~45 fields. One conversation and one audio device are assumed throughout (`claude: ClaudeStream?`, `inTurn: Bool`). Invariants are enforced by comments with hazard ids (H/G/L/R/F/P) and hand-rolled locks; every target is pinned to `.swiftLanguageMode(.v5)`, so Sendable/isolation is not compiler-checked. Verification is five shell scripts grepping a shared, self-deleting prose log whose line formats are an implicit API; only `swift build` + `verify-narration.sh` gate the dev loop. Docs (`ChatEngineAPI.md`, `ACTOR-REFACTOR-PLAN.md`, `actor-refactor-spec.md`) have drifted from the code. Known latent bugs: "always allow" answered by voice is session-only (`resolve` at ChatEngine.swift:2738 only inserts in memory; `ToolPermissionStore.record` is called only from AppModel.swift:428 and Chat.swift:77); `TTSWorker` has a single waiter slot; `ClaudeStream.shutdown()` never finishes its stream; `ConversationConfigSnapshot` silently drifts from `ChatConfig`; `isRunning` is re-derived in four places.

**Why now (vault: `natter-refactor.md`, `natter-architecture.md`).** Three roadmap items are blocked by the same property: background spokes (#16) need conversations to be plural; the client/server split (#36, decided: text and events on the wire, audio stays on the device, exactly one client holds a renewable audio lease, approvals visible everywhere and touch-answerable anywhere but spoken-answerable only by the audio holder) cuts exactly along the audio-vs-conversation seam; typed artifacts land in the UI-publishing seam. The vault concludes the refactor and the split are the same work and the protocol must be settled first so the seam is cut in the right place.

**Decisions taken with the owner (2026-09-12).**
1. Lay out the target module structure first (empty Swift 6 targets), then migrate code into it in stages.
2. Define the client/server protocol now and split into server-side and client-side modules connected in-process; network transport later, nothing re-cut.
3. Swift 6 language mode per new module; legacy targets stay in 5 until migrated.
4. New modules take `Natter*` names; legacy `SpeechChat*` targets, bundle ids and the Application Support folder are renamed in a final step with a data migration.

**Constraints carried from the vault and code.**
- Every PR keeps `swift build` and the `verify-*.sh` probes green; no single unreviewable PR. Work is shaped for the autonomous dev loop (one issue → worktree → PR → fresh-session review), with anything touching audio, the approval security rule or the gate marked for a human.
- Incident comments move with the code they explain, then become dated invariant cards (see §3.4).
- The endpointing / calibration / dedup / continuation / gated-flush block is field-tuned: move it verbatim under replay goldens, never rewrite.
- The `EventLoopWaker` + `drainLatest()` rescue path is load-bearing until the MainActor-starvation freeze is cured by the OS; it is preserved, not deleted.
- Harness-agnostic: Claude CLI is the first `AgentHarness`, not the product's core. Sound cues and audio belong to the client; the server signals state.
- "Nothing the phrase's author controls may switch off anything deterministic" (#46) and "no decision without a human input naming who and how" (#81) become executable properties.

---

## 1. Target architecture

### 1.1 Module map

Fourteen library modules, one test-support library, three executables, per-module test targets. All new targets `.swiftLanguageMode(.v6)` with `.treatAllWarnings(as: .error)`.

| Target | Side | Responsibility (what moves in) |
|---|---|---|
| **NatterSupport** | shared | Foundation-only leaf: `Mutex`/`Atomic` primitives replacing `LockedBox`/`GateFlag`/`Epoch` (Support.swift:11–64); `NatterClock`/`TickSource` (`ThreadTickSource` = the raw ticker thread, ChatEngine.swift:1291–1306, with its comment); `Paths`/`AppSupportLocator` (single owner of the Application Support folder name and all env overrides); `NatterError` (today `CLIError`); `TraceConfig.fromEnvironment` (the only `ProcessInfo` reader outside `main`). |
| **NatterProtocol** | shared | The wire, Foundation-only, `Codable & Sendable` value types: IDs, `ClientEnvelope`/`ServerEnvelope`, `ClientMessage`/`ServerMessage`, `ConversationConfig`, `TranscriptEntry`, `ApprovalRequest`/`ApprovalResolved`, `Artifact`, `LeaseGrant`, `ConversationSnapshot`; `ClientTransport`/`ServerConnection`/`ServerListener` protocols and `InProcessLink` (two `AsyncStream`s through the JSON codec, so a non-wire-safe type fails today). An iOS client imports only this plus client leaves. |
| **NatterTrace** | shared | Typed flight recorder: `NatterEvent` (kind enum with one case per current prose line, `Transcript` wrapper with sha for redaction), `TraceSink` with `JSONLFileSink` (per-session files), `LegacyProseSink` (renders today's exact lines so verify scripts stay green), `InMemorySink`, `RedactingSink`; `TraceInvariants` (session/approval/cue rules). Depends on Support, Protocol. |
| **NatterAgent** | server | `AgentHarness`/`HarnessSession` protocols, `HarnessEvent`, `HarnessCapabilities`, `HarnessLaunchSpec`, `SystemPrompt` composition (today's compiled constants ClaudeStream.swift:3–18 become overridable resources, #52/#53); `ClaudeCLIHarness` = all of `ClaudeStream.swift` (executable resolution 176–187, `restrictionArguments` 193–260, `parse(line:)` 262–326 made pure and internal, control writes 328–365), plus `pendingInterruptAcks` accounting (ChatEngine.swift:661–667, 2159–2163) because it is a Claude stream-json quirk; `ClaudePermissionRequest.parse` (ToolPermission.swift:449–527); `OneShotModel` with the `claude -p` one-shot behind `ChatTitler`. |
| **NatterApprovals** | server | Everything security-relevant about approvals, harness-neutral: `ApprovalPhrasing` (spokenAnnouncement / lead-in / anchor / `riskSuffix` from ToolPermission.swift:55–346, moved verbatim — the only producer of `spokenAnnouncement`), `ApprovalPolicy` (always-allow rules, deny-all on interrupt/teardown, `mayAnswer(via:holdsAudio:)`), `ApprovalQueue`, `ApprovalVoiceAnswer.parse` (ToolPermission.swift:554–600), `ArgumentParaphraser` protocol with `ApprovalNarrator` (FoundationModels, `#if canImport`) and the 0.8 s race (ChatEngine.swift:2669–2689), `ApprovalNarrationPreview` for `natter narrate`. Separate module because `verify-narration.sh`, #46 and #81 are about exactly this and it must be testable with no harness and no actor. |
| **NatterConversation** | server | `ConversationState` + pure `ConversationReducer.reduce(&state, event, now) -> [Effect]`: exchange queue (input → output pairs), turn state machine, `TranscriptLog` (UIBridge.swift:130–166), harness lifecycle and relaunch-with-resume, approval hosting, notices, tool activity, artifacts, auto-title. Hosted by `SessionServer` (no separate actor in v1, see §1.6). |
| **NatterPersistence** | server | `ConversationStore` (per-conversation JSON + index, debounced atomic writes, one-time migration from `conversations.json`), `PermissionRuleStore` (disk half of `ToolPermissionStore.swift`), `PreferencesStore`; `JSONFileStore<T>` shared helper; in-memory conformers. Records are built from NatterProtocol types, which deletes `ConversationConfigSnapshot` (ChatStore.swift:11–76). |
| **NatterServer** | server | `actor SessionServer`: owns `[ConversationID: ConversationState]` and runs the reducer, `AgentHarness` factory, subscriber table with per-subscriber cursors, bounded `ReplayBuffer` per conversation, snapshot generation, `LeaseTable` (audio lease; roles later), idempotency cache (`MessageID → Ack`), routing of `ClientMessage`s, rejection of `via: .voice` decisions from non-holders or `capturedWhileSpeaking`, persistence hookup. No UI, no audio, no AppKit — a future `natterd` is this plus a listener. |
| **NatterAudio** | client | `AudioGraph` (AVAudioEngine, AEC, 48 kHz mono playback, ChatEngine.swift:1119–1150), mic tap with channel-0 extraction, silence-when-gated and resampling (1338–1414), `MicGate` (audio-thread ground truth), level metering, configuration-change handling (1164–1170, 1419–1438), `PlaybackController` (`convertWavToBuffer` 2803–2829, the 100 ms epoch-polling loop 1239–1265); `NullAudioBackend` for headless runs. |
| **NatterVoiceGate** | client | Pure numeric `struct VoiceGate` with `mutating` steps taking `now`: noise-floor EMA, speech-sample harvesting, `recalibrateVoiceThreshold` (2392–2413), energy barge-in detection (1769–1793), two-signal `EndpointArbiter` (1976–2011) incl. `voiceTrustSeconds`, `requiredPauseSeconds` incl. the disabled smart-pause table (2529–2552, moved as-is until the owner deletes it), `MicGatePolicy` (2287–2346, the single gate writer). |
| **NatterUtterance** | client | Pure textual `struct UtteranceAssembler`: finals/volatile, `appendFinalDeduped` + filler stripping (876–925), backchannel set (2352–2361), own-announcement echo window (221, 2704, 2718–2722), 4-char/12-char gates, continuation bookkeeping (`lastSentFinals`, 2490–2519), gated close-flush (1949–1973), `takeUtterance`; preserves the interception order approval → backchannel → barge-in (1593–1598). |
| **NatterSpeech** | client | `SpeechRecognizer` protocol + `SpeechAnalyzerRecognizer` (STT.swift, pump 1267–1279); `SpeechSynthesizer` protocol + `LocalTTSWorker` (TTSWorker.swift as an actor, fixing the single-waiter slot) + `AppleSynthesizer` (AppleTTS.swift) + `NullSynthesizer`; `TTSEngine` enum replacing `"kokoro"|"qwen"|"apple"`; `SpeechType`/voice selection; `SentenceChunker` (`extractSentences`, `cleanForSpeech`, Support.swift:69–95); `SpeechPipeline` (synth + playback stages 1213–1265 with double epoch check); `LocalVoiceProvisioner` (VenvSetup.swift, LocalTTS.swift, ChatEngine.swift:1042–1087). |
| **NatterCues** | client | `Earcons` sound table behind `CuePlayer` (`NSSoundCuePlayer`, `RecordingCuePlayer`); `ThinkingCueScheduler` and `ApprovalHoldCueScheduler` as pure reducers over `(inputs, now) -> [CueAction]` with `CueTimings` replacing the eleven static tunables (ChatEngine.swift:236–365, 1834–1941, 2783–2792, 2434–2440) and the `SPEECHCHAT_THINK_CUE_SCALE` seam. |
| **NatterClient** | client | `actor VoiceClient`: holds the transport, subscribes, claims/renews the audio lease, runs the single merged event loop (today's `handle(_:)` minus server concerns), wires Audio → VoiceGate → Utterance → `ClientMessage.utterance`, receives deltas → chunker → synthesizer → playback with `SpeechEpoch`, drives cues, produces `ClientViewState` (today's `UISnapshot`) through the coalescing stream plus the `latestViewState` rescue box; `ConversationViewModel` (today's `EngineViewModel`, UIBridge.swift:175–407, same apply order and rescue path). |
| **NatterTestSupport** (library) | test | `ManualClock`/`ManualTickSource`, `ScriptedAgentHarness` (replays stream-json, parks on `can_use_tool`), `FakeAudioIO`, `FakeSTT`, `FakeTTS`, `RecordingCuePlayer` re-export, in-memory stores, `InProcessTransport` with `drop/delay/disconnect`, fixture loaders, `Capabilities` (ci / audioInput / windowServer / claudeAuth / foundationModels). No product target may depend on it. |
| **NatterApp** (exe; today `SpeechChatApp`) | app | SwiftUI. Composes one `SessionServer` + one `VoiceClient` over `InProcessLink`. AppModel shrinks to selection, prefs, window/menu glue; `EventLoopWaker`, `StemControl`, the NSEvent monitor and the #31 scroll rules stay. ChatView split into `TranscriptView`, `ApprovalCardView`, `StatusCapsule`, `ControlsBar`, `QuickConfigBar`, `KeyMonitor`, `ConversationSidebarView`. |
| **natter** (exe; today `speechtest`) | app | CLI and probe fixture: `chat` (same stdin grammar and `[approval]`/`claude:` stdout lines as today, plus `--headless` selecting Null audio/TTS and `--record`), `narrate`, `speak`, `voices`, `transcribe`, `listen`, and `trace validate|check|query|timeline|stats|kinds|convert-legacy`. |
| **LayoutLoopProbe** (exe) | app | Unchanged until Phase 7, when it composes the real `TranscriptView` instead of mirroring it. |
| Tests | — | One `<Module>Tests` per module (its dependency list is itself an architecture assertion), plus cross-cutting `NatterReplayTests` (server + client over `InProcessTransport`, golden replays). |

### 1.2 Dependency rules (enforced by `architecture/modules.json` + `scripts/check-architecture.py`, §3.3)

```
 shared:   NatterSupport ◄── NatterProtocol ◄── NatterTrace        (every module below may import these three)
 server:   NatterAgent, NatterApprovals ◄── NatterConversation ◄── NatterServer ; NatterPersistence ◄── NatterServer
 client:   NatterAudio, NatterVoiceGate, NatterUtterance, NatterSpeech, NatterCues ◄── NatterClient
 app:      NatterApp, natter  (the only places a server and a client object coexist)
```
- No client module imports a server module or vice versa. NatterProtocol imports nothing but Foundation.
- AppKit/AVFoundation/Speech/FoundationModels confined to NatterAudio, NatterSpeech, NatterCues (behind `CuePlayer`), NatterApprovals (behind `ArgumentParaphraser`), NatterApp. Server modules are Foundation-only.
- `ProcessInfo.processInfo.environment` read only in `NatterSupport/TraceConfig.swift` and executables' `main`.

### 1.3 The protocol (NatterProtocol)

**Identity.** `ConversationID`, `ExchangeID` (one input→output pair, client-generated; user turn and reply share it), `ClientID` (stable per install), `MessageID` (idempotency key per client envelope; server keeps a per-client LRU of acks), `ApprovalID`, `ArtifactID`, `LeaseToken`, `Seq` (per-conversation, replayable), `SessionSeq` (conversation list, leases).

**Client → server** (`ClientMessage`): `hello(protocolVersion, displayName, capabilities)`, `subscribe(conversationID, cursor: Seq?)`, `unsubscribe`, `subscribeList(cursor)`, `createConversation(ConversationConfig)`, `configureConversation(id, patch)`, `renameConversation`, `deleteConversation`, `utterance(Utterance{conversationID, exchangeID, text, source: .voice(segments)|.typed, capturedAt, queueIfBusy})`, `interrupt(Interrupt{conversationID, reason: .bargeIn(cause)|.continuation(reclaim: ExchangeID)})`, `approvalDecision({conversationID, approvalID, decision, via: .voice|.touch|.typed, heardAt, capturedWhileSpeaking})`, `leaseClaim({role, ttl, takeover})`, `leaseRenew(token)`, `leaseRelease(token)`, `audioState(report)` (informational: micOpen, speaking, bargeIn).

**Server → client** (`ServerMessage`): session-level `welcome`, `ack(messageID, .accepted|.duplicate|.rejected(notice))`, `conversationList/Created/Updated/Deleted`, `leaseGranted`, `leaseRevoked(.expired|.takenOver(by)|.released)`, `leaseHolderChanged`, `audioHolderState`, `bye`; conversation-level (sequenced) `snapshot(ConversationSnapshot)`, `exchangeAccepted`, `exchangeWithdrawn`, `turnState(exchangeID, .queued|.sent|.streaming|.awaitingApproval|.done(outcome))`, `replyDelta(exchangeID, blockIndex, text)`, `replyBlockDone`, `toolActivity`, `approvalRequested(ApprovalRequest incl. server-computed spokenAnnouncement, riskClauses, answerPolicy)`, `approvalPhrased(id, line)` (narrated upgrade, same deadline rule), `approvalCancelled`, `approvalResolved(decision, via, byClient, at)`, `artifact(ArtifactEnvelope)`, `notice`, `stateCore(phase: launching|idle|working|awaitingApproval|failed, queueDepth, pendingApprovals, harness{sessionID, resolvedModel})`, `conversationFailed`.

**Deliberately not on the wire:** listening, speaking, micOpen, partialText, bargeIn — facts about the device holding audio, relayed only as `audioHolderState`, never persisted or replayed.

**Cursors and replay.** Server stamps each conversation event with `Seq` and appends to a bounded `ReplayBuffer` (default 4,000 events / 10 min; consecutive `replyDelta`s may be coalesced when appended). `subscribe(cursor)` inside the ring → events `> cursor`; else `snapshot(seq)` then live. Deltas are append-only per exchange, completion monotone, withdrawal never followed by re-add — the same level-triggered property today's coalescing relies on (UIBridge.swift:10–15). Reconnect: `hello`, `subscribe` with last applied seq, re-send un-acked envelopes (same `MessageID`s), re-claim lease with old token.

**Transport.** `ClientTransport { inbound: AsyncStream<ServerEnvelope>; state; send(_:) async throws; close() }`, `ServerConnection`, `ServerListener`. `InProcessLink` is ~80 lines; a future `WebSocketClientTransport`/`WebSocketListener` implement the same three protocols. Codec: JSON lines, synthesized Codable enums, with `Artifact.unknown(type, spokenFallback)` as the forward-compatibility case.

**UISnapshot → ClientViewState.** `status` is composed client-side from `stateCore.phase` + local audio facts; `transcript`/revisions reduced client-side from sequenced events (revision counters kept, H7); `partialText`, `micOpen`, `bargeIn`, `pendingSpeechText` client-local; `claudeSessionID`/`activeModel` from `stateCore.harness`; `seq`/`emittedAt` kept for the monotonic apply guard and lag instrumentation; new: `conversationID`, `queue`, `artifacts`, `lease`, `audioHolder`. `EngineFinalState` disappears: the server holds the transcript, the client holds pending speech, nothing is harvested from a dying engine.

### 1.4 Where each ChatEngine responsibility goes

| Today (ChatEngine.swift) | New home | Side |
|---|---|---|
| `ChatConfig` 7–46 | split: `ConversationConfig` (model, capability, workspace, privateFolders, harnessKind, promptOverrides) in Protocol; `ClientAudioConfig` (ttsEngine, voice, locale, pauseSeconds, newThoughtSeconds, AEC, bargeIn, micMode, auditoryCues) in Client. `alwaysAllowedTools` and `resumeSessionID` leave config (server policy / server record). | S/C |
| `ChatStatus` 155–163 | `ConversationPhase` (wire) + `ClientPhase`; `.failed(String)`/`.installing(String)` become typed payloads | S/C |
| `ChatTurn` 165–177 | `TranscriptEntry` (.user/.assistant/.toolActivity/.approval/.notice/.artifactRef keyed by `ExchangeID`) | S |
| `pendingApprovals`, `alwaysAllowed`, announce/narrate/resolve/deny 211–238, 2101–2141, 2646–2777 | `ApprovalQueue` + `ApprovalPolicy` hosted by the reducer; resolve persists on every `.allowAlways` regardless of `via` (fixes the voice-only-session bug); cues for granted/denied are client reactions to `approvalResolved` | S |
| `announcementEcho`, `isOwnAnnouncementEcho` 221, 2704, 2718 | `UtteranceAssembler.spokenEchoWindow` (client knows what it spoke) + server rejects `capturedWhileSpeaking` (defence in depth) | C + S |
| approval hold cue, thinking ladder, end-of-speech cue 236–365, 1834–1941, 2434–2440, 2783–2792 | `NatterCues` schedulers driven by `phase == .working`, `speaking`, `pendingApprovals.count`, `lastVoiceAt` | C |
| snapshots / `latestSnapshot` / `uiDirty` 391–399, 1543–1573 | `VoiceClient.viewStates` + rescue box (H2, H8 retained) | C |
| `init(restoredTranscript:restoredPendingSpeech:)`, `make()`, `EngineFinalState`, AppModel `carriedSpeech`/lifecycle chain | deleted: transcript comes from `snapshot`; no engine swaps; selection = `subscribe`, config = `configureConversation`, harness relaunch is the conversation's business | — |
| `Event` enum 511–536 | `ClientEvent` (transcript, micLevel, tick, gestures, server envelope, spokenStart/End, audioConfigChanged, sttFailed) and `ConversationEvent` (harness, client command, timer) | S/C |
| `generation`/`checkStillStarting` 540–546, 1027–1036 | client `AudioSession.start()` and server `Conversation.launch()` each keep "re-check after every await during startup" | S/C |
| audio graph, player, AEC, tap, config change 547–563, 1119–1150, 1338–1438 | NatterAudio | C |
| `analyzer`, transcriber pump 549, 1267–1279 | NatterSpeech | C |
| `claude: ClaudeStream?`, pump 550, 1197–1211 | `HarnessSession` owned per conversation — the thing that becomes plural | S |
| `ttsWorker`, synth + playback tasks 551, 1213–1265, `speak` 2610–2621 | `SpeechPipeline` (NatterSpeech) used by VoiceClient | C |
| `eventBox`, nonisolated control funcs 555, 959–1023 | VoiceClient, same pattern with `Mutex<Continuation?>` | C |
| TTS `epoch` 560 | `SpeechEpoch` (`Atomic<Int>`), also bumped on `leaseRevoked`/`exchangeWithdrawn` | C |
| ticker thread 565, 1291–1306 | `ThreadTickSource` (NatterSupport) | C |
| `activityToken`/`setpriority` 568, 829–839 | NatterApp process setup | app |
| finals/volatile/continuation/gated flush 572–595, 673–675, 1584–1745, 1949–1973, 2490–2519 | `UtteranceAssembler` | C |
| `inTurn`/`turnEpoch` 576–577 | `phase == .active(exchangeID)`; cancelled-turn deltas dropped by `ExchangeID` | S (client learns via `turnState`) |
| `replyBuffer`, sentence extraction 578, 2086–2093, 2143–2151 | `SentenceChunker` on `replyDelta`/`replyBlockDone` | C |
| noise floor / calibration / `.micLevel` 598–630, 1747–1794, 2372–2422 | `VoiceGate` | C |
| `micGate`/`micArmed`/mute tail/`refreshMicGate` 640–660, 2287–2297 | `MicGate` (Audio) + `MicGatePolicy` single writer (VoiceGate) | C |
| `pendingInterruptAcks` 667, 2159–2163 | inside `ClaudeCLISession`; conversation sees one `turnDone(.interrupted)` | S |
| watchdog / heartbeat 679–681, 1798–1833 | VoiceClient, typed `eventLoopStall`/`tickConsumerLag`/`tickAlive` | C |
| debug log 693–786 | NatterTrace | shared |
| `stopInternal` 1440–1535 | gone as a list: each module's state is a value reset by `.initial`; deny-all-before-kill ordering (1476–1481) is the first effect of `shutdown()` | S/C |
| `.tick` 1796–2020 | `VoiceClient.tick(now)`: watchdog → `MicGatePolicy.refresh` → `VoiceGate.recalibrate` → heartbeat → `CueScheduler.tick` → `EndpointArbiter.evaluate` (order preserved) | C |
| `.userText` 2062–2084 | typed approval answer → `approvalDecision(via: .typed)`; else `utterance(source: .typed)` | C |
| claude cases 2086–2199 | reducer → `replyDelta`/`toolActivity`/`turnState`/`stateCore`; a harness death no longer tears down the mic | S |
| `bargeIn`/`continueUtterance`/`sendUtterance` 2442–2519, 2564–2587 | client half: interruptPlayback, restore finals, cue `.sent`, send; server half: deny-all → harness interrupt → `done(.interrupted)` / `withdraw(exchangeID)` / `exchangeAccepted` | S/C |
| `ClaudeStream.swift`, `voiceSystemPrompt` | `ClaudeCLIHarness`; `SystemPrompt` from `PromptLibrary` | S |
| `ToolPermission.swift`, `ToolPermissionStore`, `ApprovalNarrator` | NatterApprovals + `PermissionRuleStore` | S |
| `Earcons` | NatterCues | C |
| `ChatTitler` | `Conversation.autoTitle` via `OneShotModel` | S |
| `ChatStore`/`ConversationConfigSnapshot` | `ConversationStore` | S |
| `EventLoopWaker`, `StemControl`, ChatView monitor | NatterApp, unchanged | app |

### 1.5 Key type designs

**AgentHarness (NatterAgent).** `HarnessKind { claudeCLI, copilotCLI }`; `HarnessCapabilities { resumesSessions, interrupts, promptsForApproval, streamsDeltas, reportsToolUse, acceptsSystemPrompt, emitsArtifacts }`; `HarnessLaunchSpec { model, resumeSessionID, workspaceDirectory, capability, privateFolders, systemPrompt }`; `protocol AgentHarness { kind; capabilities; launch(_:) throws -> any HarnessSession }`; `protocol HarnessSession: AnyObject, Sendable { events: AsyncStream<HarnessEvent>; send(_:exchange:); respond(to:_:); interrupt(); shutdown() }` — control methods synchronous and non-throwing so the reducer host stays await-free. `HarnessEvent { ready(sessionID, resolvedModel), textDelta, blockDone, toolStarted, approvalRequested(ToolInvocation), approvalWithdrawn, artifact, turnDone(.ok|.error|.interrupted), died }`. `ToolInvocation { id, toolName, displayName, description, input: JSONValue }` is the harness-neutral "a tool wants to run". Missing capabilities degrade explicitly (no `promptsForApproval` → notice on launch, tool activity only; no `acceptsSystemPrompt` → conventions prepended to the first send).

**Conversation (NatterConversation).** `ConversationState { phase: .launching|.idle|.active(ExchangeID)|.failed, queue: [Exchange], transcript: TranscriptLog, approvals: ApprovalQueue, harness: HarnessInfo?, config }`; `Exchange { id, input, output, state: .queued|.sent|.streaming|.awaitingApproval|.done(outcome)|.withdrawn, acceptedAt, completedAt }`; `Effect { harnessSend, harnessRespond, harnessInterrupt, harnessRelaunch, emit(ServerMessage), record, persist, startNarration }`. `inTurn` is `phase == .active`; there is no boolean to forget. Queue v1 strictly FIFO, one active; `Utterance.queueIfBusy` defaults false so today's interrupt-first behaviour is preserved while the queue is real. Transition table is in the design doc (§D.2) and becomes `NatterConversationTests` rows.

**Audio lease (Protocol + Server).** `ClientRole { audio }` (roles later), `LeaseGrant { role, token, holder, grantedAt, expiresAt, renewEvery }`, `LeaseTable { claim, renew, release, expire(now), holder(of:), holds(_:_:) }`. Claims explicit, never inferred; a live lease is refused unless `takeover: true`; on expiry the role becomes free and is broadcast — the server never auto-assigns a microphone; the former holder closes its gate, stops playback and bumps its epoch on `leaseRevoked`; the new holder speaks a notice. A lone client claims on start and behaves as today.

**Approvals (Protocol + Approvals).** `ApprovalRequest { id, conversationID, exchangeID, toolName, friendlyName, summary, rawArgument, rawArgumentIsStructured, riskClauses, spokenAnnouncement (server-computed, spoken verbatim), askedAt, expiresAt?, answerPolicy }`; `DecisionVia { voice, touch, typed, policy, interrupt, teardown, timeout }`; `ApprovalResolved { id, decision, via, byClient?, at }`. `ApprovalPolicy.evaluate(ToolInvocation) -> .autoAllow|.ask`; `mayAnswer(decision, holdsAudio)` (voice requires holder and not `capturedWhileSpeaking`); `timeout` nil today. `ApprovalPhrasing.announcement(for:paraphrase:)` is the single producer of the spoken line, server-side; `deterministic:` dedup derives from `paraphrase == nil`; clients cannot compose announcements. A client that has started speaking an announcement ignores a later `approvalPhrased` for that id. Type-level guard: `DecisionInput { requestID, decision, via: DecisionVia(ClientID) }` is the only input `resolve` accepts, so no code path can produce a decision without identity and channel (#81).

**Clock and scheduling (Support).** `NatterClock { now; sleep(for:) }` with `SystemClock`/`ManualClock`; `TickSource { ticks: AsyncStream<Date>; stop() }` with `ThreadTickSource`/`ManualTickSource`. Every time-dependent reducer takes `now` and returns deadlines: `VoiceGate.ingest(level:now:)`, `EndpointArbiter.evaluate(now:) -> .hold(reason)|.fire(via)`, `UtteranceAssembler.gatedCloseVerdict(now:)`, `CueScheduler.tick(now:inputs:) -> [CueAction]`. `CueTimings` holds the eleven constants with `scaled(by:)`.

**Artifact (Protocol).** `enum Artifact { diff, fileExcerpt, chart, checklist, progress, unknown(type, spokenFallback) }` each with a declared `spokenFallback`; `ArtifactEnvelope { id, conversationID, exchangeID, createdAt, artifact, spokenFallback (denormalised), schemaVersion }`. Emitted through a harness-intercepted tool (`HarnessEvent.artifact`), persisted with the conversation, rendered natively.

**Trace (NatterTrace).** `NatterEvent { v, seq, t, wall?, session, src: .server|.client(ClientID)|.probe|.test, kind }` with `Kind` enumerating every current prose line (engineStart/Stop, stt*, endpoint*, utteranceSent, bargeIn, continue, backchannelIgnored, calibrate, agent*, ttsSay, playStart/End, cue*, perm*, mic*, tickAlive, loopStall, loopConsumerLag, ui*, audio*, lease*, exchange*, `note(String)` as migration debt, `legacy(raw)` from the converter). `Transcript { text?, sha, length }` keeps timing/echo analysis working on redacted traces. Per-session JSONL files under `…/Natter/traces/<date>/<session>.jsonl`, retention by count/size, a live file never deleted. `LegacyProseSink` reproduces today's `"%8.2f <line>"` bytes and is round-trip tested against `docs/traces/*.log`.

### 1.6 Concurrency model and invariants

| Module | Isolation |
|---|---|
| Protocol, VoiceGate, Utterance, Cues, Approvals (minus narrator) | pure `Sendable` value types, no actors, no time reads |
| Support | `Mutex`/`Atomic` (Synchronization framework); `ThreadTickSource` owns a `Thread` |
| Trace | `final class JSONLFileSink` with `Mutex<FileHandle?>` |
| Agent | `ClaudeCLISession: final class, @unchecked Sendable` isolating `Process`/`Pipe`; the captured `var buffer` (ClaudeStream.swift:155–166) becomes a `Mutex`-guarded `LineSplitter` |
| Approvals | `actor ApprovalNarrator` (non-Sendable `LanguageModelSession`) |
| Conversation + Server | `actor SessionServer` hosts all `ConversationState`s and runs `ConversationReducer` synchronously; effects are synchronous harness writes, stream yields, recorder calls, store calls. Narration is the one async effect, run as a child `Task` that re-enters with a message (today's `announce`/`speakAnnouncement` pair). No separate `Conversation` actor in v1: it would force awaits into the event path (G2/G3) and buys nothing until conversations live in separate processes. |
| Persistence | `actor ConversationStore` with the debounce from ChatStore.swift:211–218 |
| Audio | `AudioGraph` owns `AVAudioEngine`; the tap closure captures only `MicGate`, a continuation and its `AVAudioConverter` (the one documented unsafe capture, mirroring 1357/1401); `PlaybackController` polls `SpeechEpoch` every 100 ms as today |
| Speech | `actor LocalTTSWorker` (the NSLock/waiter pair maps onto actor isolation) |
| Client | `actor VoiceClient`, same shape as today's engine: merged `AsyncStream<ClientEvent>`, `handle(_:)` with zero awaits, nonisolated control funcs, `viewStates` finished only in `deinit`, rescue box. Transport inbound is pumped into the same stream so server messages are handled on the same serial loop as mic events. |
| App | `@MainActor` view model and AppModel; waker/stem unchanged |

Budgeted `@unchecked`/`nonisolated(unsafe)` sites: one in Audio (tap), one in Cues (`NSSound` box), one in Agent (process session). Anything beyond is a review finding.

Invariants preserved or replaced: no `await` in `handle` (both reducers are pure; a test asserts effect lists contain no awaiting kinds); snapshot stream finished only in `deinit` (client); `MicGate` ground truth with single writer; epoch double-check after wav conversion; deny-all before interrupt/kill as effect ordering; only finalised text sent; approval interception above backchannel above barge-in; VM apply order status → transcript → partialText (H4); generation re-check after every startup await; `latestSnapshot` rescue + waker kept. Replaced: `pendingInterruptAcks` (inside the Claude adapter), `stop()` field-capture order (nothing to capture), AppModel FIFO lifecycle chain (no engine swaps; only `shutdownForTermination` remains behind `.terminateLater`).

### 1.7 Extension points this makes cheap

Spokes (#16): a second `ConversationState` with `role = .spoke(parent:)` and no audio subscriber; its completion is injected into the hub as a system utterance or notice; approvals already route by `conversationID`. Second harness: implement `AgentHarness` + capabilities. iOS client: Protocol + Client + client leaves with iOS `AudioGraph`/synthesizer, one `WebSocketClientTransport`. Client roles: a `ClientRole` case plus a server rule. Delayed-reply back-reference: `Exchange` already pairs input/output with timestamps; a `requestReopener`/`reopener` message pair and the `OneShotModel`. Editable/per-chat prompts (#52/#53): `PromptLibrary` + `ConversationConfig.promptOverrides`, applied at next harness launch. Harness-neutral conventions: `SystemPrompt.conventions` injected for every harness. Proactive speech: server-originated `notice(spoken: true)` reaches the lease holder.

---

## 2. Verification and auditability infrastructure

**Test framework:** swift-testing only (`import Testing`, `swift test`). Parameterised tests are the natural form of the narration table; actor-friendly async tests avoid the sleep-races that shaped `permission_driver.py`; traits (`.enabled(if:)`, `.tags`, `.timeLimit`, `.serialized`) are the CI skip mechanism; macros are toolchain-bundled so the "no plugin macros" rule in `dev-loop-prompt.md` is not triggered. Verify once on the second Mac that `swift test` works with Command Line Tools only; fallback is XCTest with mechanical porting.

**Layout:** `Tests/<Module>Tests` per module + `Tests/NatterReplayTests` + `Tests/Fixtures/` (narration cases, protocol goldens, config defaults, converted traces, replay captures) + `Sources/NatterTestSupport`.

**Test families:**
- Characterization (Phase 0, against today's code via `@testable import`): `extractSentences`, `cleanForSpeech`, `dedupWords`/`dedupMerge`, `dedupNormalize`, `isBackchannel`, `PermissionAsk.spokenAnnouncement`/`riskSuffix`/`spokenAnchor` (all 17 template rows of `verify-narration.sh` as `@Test(arguments:)`), `PermissionVoiceAnswer.parse` (incl. `"allow it"`, 5-word nil, punctuation), `ClaudeStream.parse(line:)` (fixtures for every stream-json type), `restrictionArguments` per capability, `ModelCatalog.normalized`, `ConversationConfigSnapshot` round-trip + a `Mirror`-based drift guard over `ChatConfig`, `EngineViewModel.apply` order (H4), narrator rejection rules.
- State machines: `ConversationReducer` transition table; `LeaseTable` rows (one holder, expiry, takeover, reconnect).
- Protocol: Codable golden fixtures per case (a switch over every case keeps it exhaustive); idempotency (same `seq` twice; same `MessageID` twice → one harness respond); replay-from-cursor with `drop(every:)`; snapshot-fallback equivalence `Projection(from: snapshot) == Projection(replaying: history)`.
- Security (tag `.security`, gate-blocking): "a narrator phrase can never disarm a raised clause" (corpus × corpus); "anchor spoken whenever a phrase is spoken"; "no path/flag/redirection ever spoken"; "time alone never answers an ask" (#81); "a fragment of our own announcement is never an answer"; "spoken yes from a non-holder is ignored"; "spoken yes while speaking is not an answer"; "interrupt refuses every parked ask exactly once"; "unknown/resolved id is a no-op"; "always-allow by voice persists" (written red first); "capability never widens by phrase".
- Replay goldens (`NatterReplayTests`): recorded inputs (stt finals/partials, agent stream-json, tick schedule, client commands) replayed through server + client with fakes under `ManualClock`; emitted decision events (`SEND`, `CONTINUE`, `BARGE-IN`, `gated flush`, `endpoint fire/hold`, `CALIBRATE`, `think cue`, `perm hold cue`, `play start/end`) must match to the tick. A golden changes only in a PR that says so and links an ADR — the ratchet applied to field-tuned behaviour. `TraceInvariants` (every ask resolved exactly once, no think cue after turnDone, cues never under speech, play start/end alternate, no stalls) run in tests, in `natter trace check`, and over field traces.
- Verify-script disposition: `verify-narration.sh` subsumed (3-row CLI-surface probe remains); `verify-typed.sh`/`verify-session.sh`/`verify-permission.sh` subsumed by replay tests, and kept as `probe-*.sh` in `--headless` mode against the real `claude` for the third-party wire contract (hand-run / Air only); `verify-thinking.sh` fully subsumed and retired with the scale seam; `verify-layout-loop.sh` remains (window server, counts not verdicts) and the probe composes the real `TranscriptView`. Scripts stay byte-for-byte green until Phase 8 via `LegacyProseSink` and `scripts/check-log-vocabulary.sh` (every grep pattern in `scripts/verify-*.sh` must appear in a fixture the golden formatter test asserts against).

**Architecture enforcement (gate):** `architecture/modules.json` (allowed DAG, `swift6Required`, shrinking `legacyV5` allowlist, test-target rules, `unsafeFlagsAllowed`) read by `scripts/check-architecture.py` via `swift package dump-package`; fails on extra edges, a v5 target not on the list, a listed target that no longer exists, a product depending on `NatterTestSupport`, or `ProcessInfo.environment` outside Support/main. `scripts/check-invariant-refs.sh`: every `INV-*` id in code has a card, every card's `enforced_in`/`verified_by` exists, no `enforced` card without a test.

**Quality ratchet (review stage, report-only):** `scripts/quality-delta.sh base head` runs `lizard -l swift` on both worktrees and emits per-function NLOC/CCN before→after for touched files, file-length deltas, diff size vs issue, "code changed but no test changed", `.note(...)` count, Swift 5 targets remaining. WORSE rows are facts; a PR with a WORSE row and no `## Quality deltas` section gets reviewer verdict `QUESTION`. Trend appended to `docs/metrics/quality.jsonl` on merge. SwiftLint deferred; periphery weekly, report-only.

**Documentation:** `CONVENTIONS.md` (harness-neutral; `CLAUDE.md` becomes a 3-line pointer), `docs/adr/NNNN-*.md` (decisions with reasoning and dates; seeded with the split, in-process first, ratchet, three-sources, script-opens-PR, swift-testing, per-session traces), `docs/invariants/INV-*.md` cards (id, incident, `enforced_in`, `verified_by`, `last_verified`; seeded from the hazard ledger L1–L4/G1–G8/H1–H9/R1–R7 and the incident comments: #46 anchor/clause, #81 no-decision-without-input, own-announcement echo, App Nap clamp, TCC EPERM, gated-tail dedup, 4-char gate, layout loop), per-module `README.md` with a dated "verified against source" stamp, `docs/generated/` (module graph Mermaid from `dump-package`; constants table from named constants; protocol message table from `ProtocolSamples.all`; "what the probes exercise" map: test targets × `Kind` names, empty columns = gaps), `docs/archive/` for `actor-refactor-spec.md`, `ACTOR-REFACTOR-PLAN.md`, `DEBUGGING-HANDOFF.md`, `ChatEngineAPI.md` (after conversion). `scripts/check-doc-drift.sh` flags numeric behaviour claims in docs outside `generated/`/`archive/` and modules changed since their README stamp.

**CI (`.github/workflows/ci.yml`):** jobs `architecture` (checks + `gen-views.sh --check`), `build` (Natter* warnings-as-errors), `test` (`swift test --parallel` skipping tags `needsAudio`, `needsWindowServer`, `needsClaudeAuth`, `needsFoundationModels`; `NATTER_CI=1`), `quality-delta` (PR comment), `metrics` (main), `dead-code` (weekly). Runner: verify Xcode 26 availability on hosted images; otherwise a self-hosted runner on the Mac Mini (the vault's build machine, no mic, so it is the headless environment by construction). On failure upload JSONL traces, xunit, `quality-delta.md`.

**Security review checklist** (inserted into the reviewer prompt when the diff touches NatterApprovals, `restrictionArguments`, `LeaseTable`, `DecisionInput`, or any `.security` test): 13 yes/no questions with evidence — does any deterministic announcement part now depend on agent text; did a dedup/brevity rule gain a phrase-influenced key; can the anchor be omitted; any decision path without `DecisionInput`; are parked asks refused on timeout/disconnect/shutdown; can a non-holder transcript reach `parse`; can an announcement fragment parse as an answer; did word lists/4-word limit change; does the change widen restriction flags; is `allowAlways` persisted for every `via`; can a decision apply to a different ask; was any `.security` test deleted/weakened/disabled; any undated behaviour claim added. Unanswered → `QUESTION`.

---

## 3. Migration sequence

~44 PRs in nine phases. Every PR: `swift build` green, `swift test` green, no change to any `verify-*.sh` grep pattern unless stated, moved blocks reviewed with `git diff --color-moved`. "Loop" = safe for the autonomous loop; "Human" = touches audio, the approval security rule, the gate, or identity/data.

### Phase 0 — Foundations (nothing in ChatEngine moves)
- **0.1 Test target + characterization batch** (Human: edits the gate). Add `Tests/NatterCharacterizationTests` (swift-testing, `@testable import SpeechChatCore`/`SpeechChatApp`), `Sources/NatterTestSupport` stubs, `Tests/Fixtures/narration-cases.json`. Seams: `ClaudeStream.parse(line:) -> StreamEvent?` pure + yielding wrapper; `dedupWords` internal; extract `dedupMerge`; `isBackchannel` static internal. Write the red security test "always-allow by voice persists". Gate (`dev-loop.sh:1346–1354`) gains `swift test`.
- **0.2 Empty `Natter*` targets + architecture check** (Loop). All modules from §1.1 with one `Module.swift` each, `.v6`, warnings-as-errors; `architecture/modules.json`; `scripts/check-architecture.py` in gate and CI.
- **0.3 NatterTrace behind `log()`** (Loop). `NatterEvent` with initial `.raw(String)`, `JSONLFileSink`, `LegacyProseSink` (same path resolution and rotation as ChatEngine.swift:703–724, byte-identical `"%8.2f "` format), `InMemorySink`; `ChatEngine.log` → `recorder.record(.raw(line))`. Follow-ups 0.3b… convert `.raw` sites to typed kinds one log family per PR, each with a golden test asserting the rendered legacy line; `scripts/check-log-vocabulary.sh` added.
- **0.4 Clock and tick seams** (Loop). `NatterClock`/`TickSource` in Support; `Date()` → `clock.now` mechanically (~60 sites); ticker thread moved verbatim as `ThreadTickSource`.
- **0.5 CI** (Loop). Workflow per §2; note which probes cannot run and why.
- **0.6 Pipeline backend seams** (Human: audio). `SpeechSource`, `Synthesizer`, provisional `AgentHarness`, `AudioBackend` protocols; `AVAudioBackend` class inside SpeechChatCore for now (1119–1150, 1338–1414, 1465–1469, 2803–2829); `ChatEngine.init(..., backends: .live)`; Null/Scripted fakes in test support.
- **0.7 Baseline captures** (Human, no code). JSONL + prose recordings: open-mic with continuation and both barge-in kinds, push-to-talk with gated tail, toggle, approval by voice with 30 s hold, thinking ladder at scale 0.1, occluded window. Commit under `Tests/Fixtures/traces/` with machine/mic/date README.
- **0.8 Docs scaffold** (Loop). `CONVENTIONS.md`, `CLAUDE.md` pointer, `docs/adr/0001…000N` for the decisions above, copy the three design documents this plan condenses into `docs/design/` (see §7).

### Phase 1 — Leaves: Support, Cues, Audio
- **1.1 NatterSupport** (Loop): `CLIError`, `Epoch`, `GateFlag`, `LockedBox` → public, typealiases left behind.
- **1.2 NatterCues: Earcons + `CuePlayer`** (Loop): `Earcons.swift` verbatim with its measurement comments; engine gets `cues: any CuePlayer`; cue-table characterization test. L2 (no main hop) preserved.
- **1.3 NatterCues: schedulers as pure reducers** (Loop impl, Human runs `verify-thinking.sh` + `SPEECHCHAT_HOLD=30 verify-permission.sh y`): move 236–255, 257–365, 1834–1941, 2783–2792, 2211–2215, 2257–2259, 1501–1507 into `ThinkingCueScheduler`/`ApprovalHoldCueScheduler`; Swift twin of `verify-thinking.sh` under `ManualClock` (first ping 5.0, repeat ≥ 11.0, 6.0 rhythm, late at 45 once then 20 s, deferral bounds, hold cue 1.5/2.5/120 with "(last — window closed)"); log lines byte-identical; engine still reads `SPEECHCHAT_THINK_CUE_SCALE` and prints `thinkCueScale=`.
- **1.4 NatterAudio** (Human): `AVAudioBackend` → `AudioGraph` + `PlaybackPort`; split `handleAudioConfigChange` (audio half moves, calibration reset stays for 3.3); tests for `MicLevel.estimate` and `convertWavToBuffer`. `verify-typed/session` must still show `aec active=`, `play start/end`.

### Phase 2 — Agent harness
- **2.1 NatterProtocol wire types** (Loop): `ChatTurn`, `ChatStatus`, `MicMode`, `BargeInMode`, `CapabilityLevel`, `PermissionDecision`, stored half of `PermissionAsk` → Protocol, `Codable`; newtype IDs; placeholder `Artifact`/`AudioLease`; Codable golden tests.
- **2.2 NatterAgent: `AgentHarness` + `ClaudeCLIHarness`** (Human: `restrictionArguments` is the security surface): `StreamEvent` → `HarnessEvent`; `LineSplitter` replaces the captured `var buffer`; `pendingInterruptAcks` moves in; `shutdown()` finishes the stream via `terminationHandler` and a bounded detached wait; `ScriptedAgentHarness` replays `[HarnessEvent]`.
  - *As implemented (2026-09-13):* everything above except the interrupt-ack move. `pendingInterruptAcks` stayed in `ChatEngine` because the swallow is two flight-recorder lines the probes read — `clde turnDone err=true` (logged by `logEvent` when the event arrives) and then `interrupt ack consumed (N still pending)` — so a harness that swallowed the `turnDone` would have to hand the engine back both the event and its own counter to keep the trace byte-identical. It moves when `HarnessEvent.turnDone` carries `.interrupted` and the conversation owns that trace line (Phase 5). `shutdown()` finishes the stream from the termination handler alone; no detached wait was needed. Added beyond the plan: `NatterSupport.ProcessEnvironment` (the subprocess environment read, kept out of NatterAgent so the architecture check's one-reader rule holds) and `ClaudePermissionRequest.rawArgument`/`summarize`, moved out of `ToolPermission.swift` as §1.1 asks.
- **2.3 `ChatTitler` → `OneShotModel`** (Loop, deferrable).
  - *As implemented (2026-09-13):* `ChatTitler.swift` moved to NatterAgent; the `claude -p --output-format json` spawn became `ClaudeOneShot: OneShotModel` (same argv, same pinned model, `MAX_THINKING_TOKENS=0`, temp cwd, every tool denied, 20 s watchdog), and `ChatTitler` kept only policy — the model choice, the 600-character slice, the tag stripping, `clean`. `AppModel.regenerateTitle` still calls `ChatTitler.generateTitle(userText:assistantText:)` through a `public typealias` in `SpeechChatCore/AgentReexports.swift`. The titling *policy* still moves to `Conversation.autoTitle` in Phase 5; `ClaudeOneShot` stays. The watchdog's capture of `Process` needed a second `@unchecked Sendable` box in Agent (`TerminableProcess`, one `terminate()` call) — Swift 5 compiled the same capture silently. Nine new tests cover the titler against a fake one-shot, which had no tests before.

### Phase 3 — VoiceGate + Utterance, moved as-is under goldens
- **3.1 Replay harness + goldens** (Loop): `TraceReplayer` builds the engine with `ManualClock`, `ManualTickSource`, scripted backends, `RecordingCuePlayer`, `InMemorySink`; replays JSONL captures (0.7) and the two prose traces (text-idle leg only, via `convert-legacy`); golden = ordered decision events with stamps; CI compares exactly.
- **3.2 NatterUtterance** (Loop): 876–925, 2352–2361, 2557–2562, 1006–1011, 1724–1745, 2026–2029, 2340–2343, 1635–1641, 2504–2509 + `finals`/`volatileText`/`lastSentUtterance`/`lastSentFinals` → `UtteranceAssembler`; goldens unchanged.
- **3.3 NatterVoiceGate** (Loop impl, Human field run: occluded-window recipe): 598–631, 1747–1793 (returns `.energyTrip`), 2363–2422, 1714–1722, 1828–1833, 1976–2011 (`endpointDecision`), 1945–1975 (`gatedFlushDecision`), 2529–2552 as-is, 1428–1432 → `VoiceGate`; every `endpoint hold/fire` line unchanged.
- **3.4 Delete `smartPauseEnabled` table** (owner call, Loop once approved).
- **3.5 `MicGatePolicy`** (Loop): 2287–2346, 658–660, 2236–2246; `GateFlag` stays ground truth.

### Phase 4 — Speech backends → NatterSpeech
- **4.1 Move STT/AppleTTS/LocalTTS/TTSWorker/VenvSetup/SpeechType/chunking** (Loop, ~800 lines); `print` in STT.swift:37 becomes a trace event.
- **4.2 `SpeechPipeline`** (Human or Loop + human field run): stages 1213–1265 parameterised by `Synthesizer`, `PlaybackPort`, `SpeechEpoch`; `play start/end` order unchanged.
- **4.3 Fix `TTSWorker` single waiter slot** (Loop): actor or FIFO of continuations; `fail()` drains all.
- **4.4 `TTSEngine` enum** (Loop): ChatEngine.swift:8/1043/1191/2631, `LocalTTS.engines`, `SpeechType.voice`, SettingsSheet:47, Chat.swift:12; on-disk string kept, unknown → `.kokoro` with notice.
- **4.5 `LocalVoiceProvisioner`** (Loop): 1042–1093 → `AsyncThrowingStream<InstallProgress>`.

### Phase 5 — Conversation (singular)
- **5.1 Approval phrasing and policy out of the DTO** (Human: `deterministic:` rule at ToolPermission.swift:211–227 must stay byte-identical): ToolPermission.swift:55–527 (minus wire parsers), `PermissionVoiceAnswer`, `ApprovalNarrator`, `ApprovalNarrationPreview` → NatterApprovals; `natter narrate` output unchanged → `verify-narration.sh` green; characterization risk tests follow the code and become `.security`.
- **5.2 `ApprovalQueue` state machine** (Loop impl, Human runs `verify-permission.sh y/a/n/voice`): 2646–2777, 2101–2141, 1599–1621, 2065–2069; `via: String` → `DecisionVia`; effects `.respond/.speak/.cue/.notice/.record/.decided`; `FirstAnswer` race stays unstructured per its comment. **5.2b** persists every `.allowAlways` via `.decided` → the red test turns green; `verify-permission.sh voice` asserts the rules file.
- **5.3 `ConversationState` + reducer** (Human review): transcript and turn bookkeeping (`inTurn`, `turnEpoch`, `replyBuffer`, `turnStartedAt`, counts, `current*TurnID`, `pendingInterruptAcks` handoff), claude cases 2086–2199, server halves of 2442–2519, 2564–2587, `cueIfSpeechFinished`, `isContinuation`; hosted as a value inside the engine actor; effects applied by the engine; goldens (`SEND`/`CONTINUE`/`BARGE-IN`/`interrupt ack consumed`) unchanged.
- **5.4 `ConversationEvent`/`ClientMessage` subset in Protocol** (Loop): the engine folds events into `TranscriptLog` keeping H4/H7.

### Phase 6 — The pivot
- **6.1 `SessionServer`** (Loop): owns `[ConversationID: ConversationState]` (one), harness factory, `LeaseTable`, subscribers with cursors, `ReplayBuffer`; constructed inside `startPipeline`; behaviour identical.
- **6.2 `VoiceClient`** (Loop impl, Human field session): `AudioGraph`, `SpeechSource`, `VoiceGate`, `MicGatePolicy`, `UtteranceAssembler`, `SpeechPipeline`, `CuePlayer`, schedulers, watchdog, and UI publishing (`UISnapshot`→`ClientViewState`, `flushSnapshotIfDirty`, `latestSnapshot`, `EngineViewModel`→`ConversationViewModel` with `drainLatest`) move to NatterClient; talks to the server via `ClientTransport` with `InProcessLink`. Unit test: `drainLatest` applies newest frame, `seq` guard rejects stale.
- **6.3 The pivot** (Human: full probe sweep + occluded field session): `ChatEngine` becomes a façade that builds `SessionServer` + `VoiceClient` + `InProcessLink` with one shared `FlightRecorder` (one file, one epoch, monotone stamps — the compatibility shim). Public surface unchanged. ADR: for the in-process transport both sides are confined to the façade's executor (direct calls, no await) so G2/G3/H1/H2/R5 hold; separate executors arrive with the network transport, where `stop()` becomes async and the lifecycle coordinator is adapted then. `verify-typed/session/permission/thinking` stay meaningful because every grep pattern is rendered by `LegacyProseSink` from typed events, enforced by `check-log-vocabulary.sh`.
- **6.4 CLI and AppModel construct `VoiceClient.make(...)` directly** (Loop); façade kept one release as a deprecated typealias.

### Phase 7 — App side
- **7.1 `EngineLifecycleCoordinator`** (Loop impl, Human review): AppModel.swift:103–141, 194–284, 347–419, 536–672 → `@MainActor` coordinator with tests over a fake engine with controllable `stop()` latency (G6/H10, R3, R4, R6, R7, the nine accepted deltas in spec §E.2). Shrinks to `shutdownForTermination` once 6.x removes engine swaps.
- **7.2 `ChatStatus.isRunning`** in Protocol replaces four switch copies (ChatView.swift:670–676, 1137–1145, 257–260; SpeechChatApp placeholder) (Loop).
- **7.3 ChatView split** (Loop; Human runs `verify-layout-loop.sh --control --quick`): `TranscriptView` (287–484, 967–994, #31 rules; `LayoutLoopProbe` composes it), `ApprovalCardView` (485–530), `StatusCapsule` (564–667), `ControlsBar`+`TalkButton` (668–801), `QuickConfigBar` (802–958), `KeyMonitor` (194–286 incl. waker hook), sidebar to its own file; zero logic change.
- **7.4 NatterPersistence** (Loop): `JSONFileStore<T>` shared by the three stores; `AppSupportLocator` single folder owner; `ChatConfig` → `ConversationConfig` + `ClientAudioConfig`, both Codable, `ConversationConfigSnapshot` replaced with a decode-compatible shim; `ChatStore` gets an env override and tests.
- **7.5 Typed status payloads** (Loop): `.installing(InstallProgress)`, `.failed(EngineFailure)`.
- **7.6 Record approvals from every `DecisionSource`** (Human runs the probe): completes 5.2b end to end in app and CLI.

### Phase 8 — Final
- **8.1 Delete the façade and `SpeechChatCore`** (Loop); remove typealiases; executables import `Natter*`.
- **8.2 Rename** (Human): `SpeechChatApp` → `NatterApp` (product `Natter`), `speechtest` → `natter` (keep a `speechtest` shim script one release so probes and `permission_driver.py` do not all change at once), `Resources/AppBundle-Info.plist` bundle id/name/TCC strings, `make-app.sh` (`APP`, `BIN_PATTERN`, quit both `SpeechChat` and `Natter`, cert `Natter Dev` with fallback to `SpeechChat Dev`), env `SPEECHCHAT_*` → `NATTER_*` with both read one release. Release note: new bundle id = new TCC identity, mic prompt reappears once.
- **8.3 Application Support migration** (Human): `AppSupportLocator` copies `conversations.json`, `preferences.json`, `tool-permissions.json`, `engine-debug.log` from `…/SpeechChat/` to `…/Natter/`, moves `venv/` (verify once that the relocated venv still runs `tts_worker.py`), writes `migrated-from.json`, leaves the old directory one release; idempotent; `NATTER_NO_MIGRATE=1`; unit-tested against a temp dir. Separate PR from 8.2 so either reverts alone.
- **8.4 Docs** (Loop): README trimmed, BUNDLING/DEV-LOOP/PROJECT_LOG updated or split per §2; `ChatEngineAPI.md`, `actor-refactor-spec.md`, `ACTOR-REFACTOR-PLAN.md`, `DEBUGGING-HANDOFF.md` converted (cards/ADRs) then archived with superseded headers; hazard ids stay citeable via cards.
- **8.5 Scripts** (Human: gate edit): `verify-*` → `probe-*` reading JSONL via `scripts/lib/trace.sh`/`jq`; prose sink kept for humans, byte-identical obligation retired, `check-log-vocabulary.sh` deleted; `dev-loop-prompt.md`/`dev-loop.sh` pgrep patterns updated; `SPEECHCHAT_THINK_CUE_SCALE` removed.

### Rollback and regression detection
- Every move PR through 8.1 leaves a thin adapter and changes no on-disk format, so `git revert` is clean and the probes still apply. Only 8.2/8.3 touch identity/data; 8.3 copies rather than moves (except the regenerable venv) and keeps the old folder.
- Field-tuned behaviour is pinned three ways: replay goldens in `swift test` on every PR; `scripts/diff-decisions.sh a.jsonl b.jsonl` comparing user-side decisions and cue ladder between a committed capture and a fresh scripted run; a per-phase human field checklist (occluded window, PTT, toggle, energy and speech barge-in, approval by voice with hold, device switch) whose capture becomes the new baseline only with an ADR line.
- Expected Swift 6 compile errors when moving `ClaudeStream` (captured `var buffer`), `TTSWorker` (`Process`), `Earcons` (`NSSound` box) are real concurrency fixes, never silenced with `nonisolated(unsafe)` without a comment.
- `verify-typed/session` false-fail while the GUI app holds the mic (dev-loop.sh:1338–1341); Phase 3+ issues state which probes a human must run.

### Sizing
| Phase | PRs | Loop-safe | Human |
|---|---|---|---|
| 0 | 8 | 0.2, 0.3(+b…), 0.4, 0.5, 0.8 | 0.1, 0.6, 0.7 |
| 1 | 4 | 1.1, 1.2, 1.3 (probe by human) | 1.4 |
| 2 | 3 | 2.1, 2.3 | 2.2 |
| 3 | 5 | 3.1, 3.2, 3.4, 3.5 | 3.3 field run |
| 4 | 5 | 4.1, 4.3, 4.4, 4.5 | 4.2 |
| 5 | 5 | 5.4 | 5.1, 5.2, 5.3 review |
| 6 | 4 | 6.1, 6.4 | 6.2, 6.3 |
| 7 | 6 | 7.2, 7.3, 7.4, 7.5 | 7.1 review, 7.6 |
| 8 | 5 | 8.1, 8.4 | 8.2, 8.3, 8.5 |
| **Total** | **~45** | ~27 | ~18 |

---

## 4. Verification (end to end)

1. **Per PR:** `swift build`, `swift test` (characterization, module tests, security tag, replay goldens), `scripts/check-architecture.py`, `scripts/check-log-vocabulary.sh` (until 8.5), `scripts/verify-narration.sh`; `git diff --color-moved` review of moved blocks; `quality-delta.md` attached.
2. **Per phase (human, on the Air):** `verify-typed.sh`, `verify-session.sh`, `verify-permission.sh y/a/n/voice` (with `SPEECHCHAT_HOLD=30` after 1.3), `verify-thinking.sh` (until retired), `verify-layout-loop.sh --control --quick` after 7.3; one field session per checklist item with the window occluded; the JSONL capture is diffed against the baseline with `scripts/diff-decisions.sh` and committed as the new baseline only with an ADR.
3. **At the pivot (6.3):** full probe sweep; `natter chat --headless --record` replay equals the pre-pivot golden; `natter trace check` on the field session reports zero invariant violations; `EVENT LOOP STALL`/`tick consumer lag` absent.
4. **Security:** every `.security` test green; the red "always-allow by voice persists" test turns green at 5.2b and `verify-permission.sh voice` shows the tool in `tool-permissions.json` in the following session; reviewer answers the 13-question checklist on 2.2, 5.1, 5.2, 6.1, 6.3.
5. **Final (8.x):** fresh-machine `swift build && swift test` with Command Line Tools only; `make-app.sh` produces `dist/Natter.app`; first launch migrates Application Support and an existing chat resumes with its `claudeSessionID`; `docs/generated/` regenerates with no diff; `check-architecture.py` shows `legacyV5` empty.

---

## 5. Decisions taken in this plan (flag on review if you disagree)

- **Config split:** voice, TTS engine, mic mode, barge-in, cues, locale are per-device `ClientAudioConfig` (preferences); model, capability, workspace, private folders, prompt overrides are per-conversation `ConversationConfig`. The vault's "voices consistent across devices" becomes a later server-held `VoiceProfile`. Today's per-chat settings UI conflates these; SettingsSheet and QuickConfigBar split accordingly in 7.4.
- **Unsent speech on conversation switch:** an utterance belongs to the conversation selected when capture started; the client tags its assembler buffer with that `ConversationID` and sends there. Replaces the `[unsent speech: …]` notice (AppModel.swift:624–635).
- **Approval timeout:** types carry `expiresAt`/`DecisionVia.timeout`; `ApprovalPolicy.timeout` stays nil (today's behaviour) until multi-device lands; never proceed on timeout, only deny.
- **Conversation is a reducer hosted by `SessionServer`, not its own actor** (§1.6).
- **`NatterApprovals` is its own module; `NatterTrace` is separate from `NatterSupport`; `natter trace` is a CLI subcommand, not a fourth executable.**
- **Verify scripts stay byte-identical until Phase 8**, then convert to JSONL; `verify-thinking.sh` and the scale seam retire only once the Swift twin exists (1.3) and the pivot has landed.
- **`smartPauseEnabled` dead table:** moved as-is in 3.3, deleted in 3.4 only on your say-so.

## 6. Risks and open questions

1. Approval announcement latency across `approvalRequested`/`approvalPhrased` — rule: once speaking, ignore the phrased upgrade; confirm identical timing in-process with `verify-permission.sh` narrator on/off.
2. Replay ring size vs ~100 deltas/s — coalesce on append; measure before sizing.
3. Server-side continuation trust (a client can withdraw exchanges) — acceptable for a personal Tailscale server; record in the trust-boundary view.
4. Harness relaunch on reconfigure: Claude CLI keys sessions to cwd (AppModel.swift:729–749); a workspace change cannot `--resume` and must say so in a notice.
5. Persistence format change (per-conversation files + index) needs the one-time migration in 8.3; keep reading the legacy file one release.
6. CI runner availability for macOS 26 / Xcode 26; fallback self-hosted on the Mini.
7. The rescue path and waker are not fixed by this work; keep them until the OS does.
8. swift-testing on a Command-Line-Tools-only Mac — verify in 0.1.

## 7. Sources for implementation

- Full design documents produced for this plan (copy into `docs/design/` in PR 0.8): target architecture `/private/tmp/claude-501/-Users-hevi-Projects-claude-code-natter-refactor/c3b51f7b-a99e-4d2e-b237-93b7ef4fe882/scratchpad/arch.md`; verification/auditability `…/scratchpad/audit.md`; the migration sequence is reproduced in §3.
- Critical files: `Sources/SpeechChatCore/ChatEngine.swift` (every responsibility in §1.4), `ClaudeStream.swift` (→ `ClaudeCLIHarness`), `ToolPermission.swift` (→ `ApprovalPhrasing`, risk rule verbatim), `UIBridge.swift` (→ `ClientViewState`/`ConversationViewModel`, `TranscriptLog` → server), `Sources/SpeechChatApp/AppModel.swift` (lifecycle chain deleted by the pivot), `Package.swift`, `scripts/dev-loop.sh` (gate 1336–1399, review 919–1221), `docs/actor-refactor-spec.md` Part C (hazard ledger → invariant cards).
- Vault: `natter-refactor.md`, `natter-architecture.md`, `natter-design.md` (typed artifacts, system views), `natter-dev-loop.md` (ratchet, three sources, audits), `natter-bugs.md` (#81), `BrainDump/CLAUDE.md` (conventions).
