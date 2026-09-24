I have what I need. Below is the target architecture document.

---

# Natter target architecture

Scope: the re-architecture of `Sources/SpeechChatCore/ChatEngine.swift` and its app layer into server-side and client-side SPM modules connected in-process through a wire protocol. Line references are to the tree at `/Users/hevi/Projects/claude_code/natter_refactor/natter` as read on 2026-09-12 (HEAD `f396a1a`). Where this document says "move verbatim" it means the code and its incident comments move together, per the vault's caution in `natter-refactor.md` ("a refactor that loses those comments loses the reasons").

Owner decisions taken as given: module layout first then staged migration; protocol carries text and events, never audio; client-generated IDs with an idempotent server; server owns the turn; cursor + bounded replay + snapshot fallback; one renewable audio lease; approvals visible everywhere, touch-answerable anywhere, spoken answer only from the lease holder; Swift 6 per new module; `Natter*` names; `AgentHarness` abstraction with Claude CLI first.

---

## A. Module map

### A.1 Targets

Thirteen library modules, three executables, eight test targets. Every new module is `.swiftLanguageMode(.v6)`; `SpeechChatCore`, `SpeechChatApp`, `speechtest`, `LayoutLoopProbe` stay `.v5` until their contents have migrated, then are deleted/renamed.

*As implemented at PR 8.1 (2026-09-13): fifteen library modules and sixteen test targets, and `SpeechChatCore` is gone. A fourteenth library, `NatterComposition`, holds what was left of it — `actor VoiceSession` (the host of the event loop), `ChatConfig`, the agent-backend factory, `InProcessComposition.make` — and is Swift 6 like the rest; `TranscriptViewKit` (PR 7.3) is the fifteenth and stays `.v5` with the three executables. The §E.1/row-13 expectation that the host actor would be NatterClient's is superseded by ADR 0012; everything those rows say about its SHAPE holds.*

| # | Target | Side | Responsibility |
|---|---|---|---|
| 1 | **NatterSupport** | shared | Leaf utilities with no opinions about conversations: `Mutex`-based primitives replacing `LockedBox`/`GateFlag`/`Epoch` (`Support.swift:11–64`), the `NatterClock`/`TickSource` abstractions, `EventRecorder` (typed flight recorder, JSONL, plus the legacy prose formatter), `Paths` (Application Support dir, `SPEECHCHAT_*`/`NATTER_*` env overrides currently scattered across `ChatEngine.swift:704`, `ToolPermissionStore.swift`, `AppPreferences.swift`), `NatterError` (today `CLIError`). Depends on Foundation only. Justification: the recorder and the clock are needed on both sides and must not drag either side's types in. |
| 2 | **NatterProtocol** | shared | The wire. `Codable & Sendable` value types only: IDs, envelopes, `ClientMessage`/`ServerMessage`, `ConversationConfig`, `TranscriptEntry`, `ApprovalRequest`, `Artifact`, `LeaseGrant`, `ConversationSnapshot`, and the `ClientTransport`/`ServerConnection` protocols with the `InProcessLink` implementation (two `AsyncStream`s through a JSON codec). Depends on nothing but Foundation — an iOS client must be able to import just this. |
| 3 | **NatterAgent** | server | `AgentHarness`/`HarnessSession` protocols and `HarnessEvent`; `ClaudeCLIHarness` (all of `ClaudeStream.swift` moved: executable resolution 176–187, restriction args 193–260, stream-json parsing 262–326, control writes 328–365, stderr tail 24–42); `HarnessLaunchSpec` (model, resume id, workspace, capability, private folders, composed system prompt); `OneShotModel` protocol with the `claude -p` one-shot used by `ChatTitler.swift`. Interrupt-ack accounting (`pendingInterruptAcks`, `ChatEngine.swift:661–667`, `2159–2163`) moves *into* the Claude adapter because it is a Claude stream-json quirk, not a conversation concept. Depends on NatterProtocol, NatterSupport. |
| 4 | **NatterApprovals** | server | Everything security-relevant about tool approvals, harness-neutral: `ApprovalPhrasing` (the deterministic announcement, anchor and `riskSuffix` from `ToolPermission.swift:72–346`, moved verbatim), `ArgumentParaphraser` protocol with the FoundationModels `ApprovalNarrator` behind it and the 0.8 s deadline race (`ChatEngine.swift:2669–2689`), `ApprovalPolicy` (always-allow rules, deny-all on interrupt/teardown, who may answer via voice), `ApprovalQueue`, `ApprovalVoiceAnswer.parse` (`ToolPermission.swift:554–600`), `ApprovalNarrationPreview` for the `narrate` CLI command. Separate from NatterConversation because it is the part `verify-narration.sh` and issue #46/#81 are about, it must be unit-testable without a harness or an actor, and its shape must outlive Claude's control protocol. Depends on NatterProtocol, NatterSupport. |
| 5 | **NatterConversation** | server | `actor Conversation` and its pure `ConversationReducer`: exchange queue (input → output pairs), turn state machine, `TranscriptLog` (`UIBridge.swift:130–166`), harness lifecycle and relaunch-with-resume, approval hosting (uses NatterApprovals), notices, tool activity, artifacts, the per-conversation event stream the server stamps with sequence numbers. Depends on NatterAgent, NatterApprovals, NatterProtocol, NatterSupport. |
| 6 | **NatterPersistence** | server | `ConversationStore` (per-conversation JSON files + index, debounced atomic writes, migration from `conversations.json`), `PermissionRuleStore` (the on-disk half of `ToolPermissionStore.swift`), `PreferencesStore`. Records are built from NatterProtocol types, which deletes `ConversationConfigSnapshot` (`ChatStore.swift:11–76`) — `ConversationConfig` is Codable on the wire, so the hand-copied mirror has no reason to exist. Depends on NatterProtocol, NatterSupport. |
| 7 | **NatterServer** | server | `actor SessionServer`: owns N `Conversation`s, the subscriber table with per-subscriber cursors, the bounded replay ring per conversation, snapshot generation, the `LeaseTable` (audio lease, later roles), the idempotency cache, routing of `ClientMessage`s, enforcement of "spoken answer only from the audio holder", and persistence hookup. Exposes `accept(_ connection: any ServerConnection)`. No UI, no audio, no AppKit — so a future `natterd` daemon is this module plus a listener. Depends on NatterConversation, NatterPersistence, NatterApprovals, NatterProtocol, NatterSupport. |
| 8 | **NatterAudio** | client | The hardware: `AudioGraph` (AVAudioEngine, AEC via `setVoiceProcessingEnabled`, fixed 48 kHz mono playback format, `ChatEngine.swift:1119–1150`), mic tap with channel-0 extraction and resampling (`1338–1414`), `MicGate` (audio-thread ground truth), level metering, `AVAudioEngineConfigurationChange` handling (`1164–1170`, `1419–1438`), `PlaybackController` (player node, `convertWavToBuffer` `2803–2829`, the 100 ms epoch-polling playback loop `1239–1265`). No conversation knowledge. Depends on NatterSupport. |
| 9 | **NatterVoiceGate** | client | Pure numeric state machine over mic levels and recognizer activity: noise-floor EMA, speech-sample harvesting, `recalibrateVoiceThreshold` (`2392–2413`), energy barge-in detection (`1769–1793`), the two-signal endpoint arbiter (`1976–2011`) and `voiceTrustSeconds`. A `struct` with `mutating` steps taking `now`, so it is testable with a fake clock and a level trace. Depends on NatterSupport. |
| 10 | **NatterUtterance** | client | Pure textual state machine: finals/volatile, `appendFinalDeduped` and filler stripping (`876–925`), backchannel set (`2352–2361`), own-announcement echo window (`221`, `2718–2722`), the 4-char/12-char gates and continuation bookkeeping (`lastSentFinals` restore, `2490–2519`), gated close-flush decision (`1949–1973`), `takeUtterance`. Depends on NatterSupport. Split from NatterVoiceGate because one reasons about floats and the other about words, and each carries its own field-tuned incident comments. |
| 11 | **NatterSpeech** | client | `SpeechRecognizer` protocol with the `SpeechAnalyzer` implementation (`STT.swift`, transcriber pump `1267–1279`); `SpeechSynthesizer` protocol with `LocalTTSWorker` (`TTSWorker.swift`, as an actor), `AppleSynthesizer` (`AppleTTS.swift`); `TTSEngine` enum replacing the `"kokoro"|"qwen"|"apple"` strings; `SpeechType` and voice selection (`SpeechType.swift`); sentence chunking and `cleanForSpeech` (`Support.swift:69–95`); `VenvSetup`/`LocalTTS`. Depends on NatterSupport. |
| 12 | **NatterCues** | client | `Earcons` (sound table, `Earcons.swift`) behind a `CuePlayer` protocol, and `CueScheduler`: the thinking-cue ladder (`272–365`, `1853–1941`), the approval hold cue (`236–255`, `1834–1852`, `2783–2792`), end-of-speech cue (`2434–2440`), all as a pure reducer over `(CueInputs, now) -> [CueAction]` with `CueTimings` replacing the eleven static tunables and the `SPEECHCHAT_THINK_CUE_SCALE` env seam. Depends on NatterSupport. |
| 13 | **NatterClient** | client | `actor VoiceClient`, the client-side coordinator: holds the transport, subscribes, claims/renews the audio lease, runs the single merged event loop (today's `handle(_:)` minus server concerns), wires Audio → VoiceGate → Utterance → `ClientMessage.utterance`, receives deltas → chunker → synthesizer → playback with epoch invalidation, drives cues, produces `ClientViewState` (today's `UISnapshot`) with the coalescing stream and the rescue box. Depends on NatterProtocol, NatterAudio, NatterVoiceGate, NatterUtterance, NatterSpeech, NatterCues, NatterSupport. **As implemented at PR 8.1: everything but the event loop.** `VoiceClient` is a `final class` here (plus `ClientProjection`, `ClientViewState`, `ConversationViewModel`, `ViewStatePublisher`, `ClientBackends`, `ClientAudioConfig`, `EngineLifecycleCoordinator`); the loop is `NatterComposition.VoiceSession`'s, because the host applies `ConversationEffect` and `ApprovalEffect` as well as `ClientEffect` and a client module may not import either server module (ADR 0012). |
| — | **NatterApp** (exe; today `SpeechChatApp`) | app | SwiftUI. Constructs one `SessionServer` and one `VoiceClient` joined by `InProcessLink`. `ConversationViewModel` (today `EngineViewModel`) fed by `ClientViewState`. AppModel shrinks to selection, prefs, window/menu glue. Depends on NatterServer, NatterClient, NatterProtocol, NatterPersistence, NatterSupport. |
| — | **natter** (exe; today `speechtest`) | app | CLI and test fixture. `chat` builds the same server+client pair headless; `narrate`, `speak`, `voices`, `transcribe`, `listen` as today. Depends on NatterServer, NatterClient, NatterApprovals, NatterSpeech, NatterSupport. |
| — | **LayoutLoopProbe** (exe) | app | Unchanged. |
| — | Tests: `NatterProtocolTests`, `NatterVoiceGateTests`, `NatterUtteranceTests`, `NatterCuesTests`, `NatterApprovalsTests`, `NatterConversationTests`, `NatterServerTests`, `NatterClientTests` | — | First test targets in the package. Pure reducers make most of them trivial; the actor-level ones use `FakeHarness`, `FakeTransport`, `TestClock`. |

Not proposed as separate modules, and why: a `NatterTransportWS` module is deferred until there is a second process (the `Transport` protocols live in NatterProtocol and `InProcessLink` is ~80 lines); `NatterUI` (shared SwiftUI views for macOS/iOS) is deferred until the iOS client exists — ChatView stays in the app target.

### A.2 Allowed dependency graph

```
                          shared (no dependencies)
                 ┌──────────────────┐   ┌──────────────────┐
                 │  NatterSupport   │   │  NatterProtocol  │
                 └────────▲─────────┘   └────────▲─────────┘
                          │   (every module below may import both)
 ─────────── server side ─┼───────────────────────┼─────── client side ───────────
                          │                       │
   NatterAgent ───────────┤                       ├───────────── NatterAudio
        ▲                 │                       │              NatterVoiceGate
   NatterApprovals ───────┤                       │              NatterUtterance
        ▲      ▲          │                       │              NatterSpeech
   NatterConversation ────┤                       │              NatterCues
        ▲                 │                       │                  ▲  ▲  ▲  ▲  ▲
   NatterPersistence ─────┤                       │                  │  │  │  │  │
        ▲                 │                       │              NatterClient
   NatterServer           │                       │                  ▲
        ▲                 │                       │                  │
 ───────┼─────────────────┴───────────────────────┴──────────────────┼─────────────
        │                        app layer                           │
   NatterApp ──── imports Server + Client + Persistence(prefs) ───────┘
   natter CLI ─── imports Server + Client + Approvals + Speech
   LayoutLoopProbe (no Natter deps)
```

Rules, enforced by `Package.swift` (SPM will not compile a violating import):

- No client module imports a server module; no server module imports a client module. The only shared vocabulary is NatterProtocol and NatterSupport.
- NatterProtocol imports nothing. If a type is needed on both sides and is not pure data, it goes in NatterSupport, not NatterProtocol.
- Executables are the only place a server and a client object exist in the same process.
- AppKit/AVFoundation/Speech/FoundationModels imports are confined to: NatterAudio (AVFoundation), NatterSpeech (AVFoundation, Speech), NatterCues (AppKit for NSSound, behind `CuePlayer`), NatterApprovals (FoundationModels, behind `ArgumentParaphraser`, `#if canImport`), NatterApp. NatterServer, NatterConversation, NatterAgent, NatterPersistence, NatterProtocol, NatterSupport are Foundation-only, which is what keeps the server runnable as a daemon.

---

## B. The protocol (NatterProtocol)

### B.1 Identity and ordering

```swift
public struct ConversationID: Hashable, Codable, Sendable { let rawValue: UUID }
public struct ExchangeID:     Hashable, Codable, Sendable { let rawValue: UUID }   // one (input → output) pair; client-generated
public struct ClientID:       Hashable, Codable, Sendable { let rawValue: UUID }   // stable per install (persisted by the client)
public struct MessageID:      Hashable, Codable, Sendable { let rawValue: UUID }   // idempotency key, one per client envelope
public struct ApprovalID:     Hashable, Codable, Sendable { let rawValue: String } // server-scoped; wraps the harness request id
public struct ArtifactID:     Hashable, Codable, Sendable { let rawValue: UUID }
public struct LeaseToken:     Hashable, Codable, Sendable { let rawValue: UUID }
public struct Seq:            Comparable, Codable, Sendable { let rawValue: UInt64 } // per-conversation, strictly increasing
public struct SessionSeq:     Comparable, Codable, Sendable { let rawValue: UInt64 } // session-level (list, leases)
```

- `ExchangeID` is the identity of an input and its output; the transcript, approvals, artifacts and tool activity all hang off it. A user turn and its assistant reply share it (today they are two unrelated `UUID`s, `ChatEngine.swift:2582`, `2595`).
- Two sequence spaces: `Seq` per conversation (replayable transcript events) and `SessionSeq` for session-level events (conversation list, lease changes). Acks, welcome and bye are unsequenced.
- `MessageID` is the idempotency key. The server keeps a per-client LRU of `MessageID → Ack` (say 512 entries or 10 minutes) and answers a repeat with the cached ack without re-executing. Utterances have a second, structural guard: an `ExchangeID` that already exists in the conversation is a duplicate regardless of cache state.

### B.2 Envelopes

```swift
public struct ClientEnvelope: Codable, Sendable {
    public let messageID: MessageID
    public let clientID: ClientID
    public let sentAt: Date
    public let body: ClientMessage
}

public struct ServerEnvelope: Codable, Sendable {
    public let seq: Seq?                    // set on conversation-scoped, replayable events
    public let sessionSeq: SessionSeq?      // set on session-scoped events
    public let conversationID: ConversationID?
    public let at: Date
    public let body: ServerMessage
}
```

### B.3 Client → server

```swift
public enum ClientMessage: Codable, Sendable {
    // session
    case hello(Hello)                                  // protocolVersion, clientID, displayName, capabilities
    case subscribe(Subscribe)                          // conversationID, cursor: Seq?   (nil → snapshot)
    case unsubscribe(ConversationID)
    case subscribeList(cursor: SessionSeq?)            // conversation summaries + lease state
    // conversations
    case createConversation(ConversationConfig)        // server assigns ConversationID, replies conversationCreated
    case configureConversation(ConversationID, ConversationConfigPatch)
    case renameConversation(ConversationID, title: String)
    case deleteConversation(ConversationID)
    // the turn
    case utterance(Utterance)
    case interrupt(Interrupt)
    case approvalDecision(ApprovalDecisionMessage)
    // audio ownership
    case leaseClaim(LeaseClaim)                        // role, ttl, takeover: Bool
    case leaseRenew(LeaseToken)
    case leaseRelease(LeaseToken)
    // presence of the audio holder, informational, for the other displays
    case audioState(AudioStateReport)                  // micOpen, speaking, bargeIn, exchangeID being spoken
}

public struct Hello: Codable, Sendable {
    public var protocolVersion: Int
    public var displayName: String                     // "MacBook Air", "iPhone"
    public var capabilities: ClientCapabilities        // canListen, canSpeak, canRenderArtifacts, canTouch
}

public struct Utterance: Codable, Sendable {
    public var conversationID: ConversationID
    public var exchangeID: ExchangeID                  // client-generated
    public var text: String
    public var source: UtteranceSource                 // .voice(segments: [String]) | .typed | .clipboard(later)
    public var capturedAt: Date
}

public struct Interrupt: Codable, Sendable {
    public var conversationID: ConversationID
    public var reason: InterruptReason
}
public enum InterruptReason: Codable, Sendable {
    case bargeIn(BargeInCause)                         // .energy(level, floor) | .speech(tail) | .micPress | .manual | .typed
    case continuation(reclaim: ExchangeID)             // "I wasn't done": withdraw that exchange, a merged utterance follows
}

public struct ApprovalDecisionMessage: Codable, Sendable {
    public var conversationID: ConversationID
    public var approvalID: ApprovalID
    public var decision: ApprovalDecision              // allowOnce | allowAlways | deny  (ToolPermission.swift:530–547)
    public var via: DecisionVia                        // .voice | .touch | .typed
    public var heardAt: Date?                          // voice only
    public var capturedWhileSpeaking: Bool             // voice only; server rejects true (today ChatEngine.swift:1613 `!speaking`)
}

public struct LeaseClaim: Codable, Sendable {
    public var role: ClientRole                        // .audio today; .artifactSurface, .ambientView later
    public var ttl: Duration
    public var takeover: Bool                          // explicit "take the mic here"; false → refused if held
}
```

Design notes:

- Typed text is `.utterance(source: .typed)`, not a separate message: today `userText` and a voice final share one send path (`ChatEngine.swift:2062–2084`), and the vault says typing is not exclusive — any client may send one.
- Barge-in *detection* is client-side (it needs mic energy and recognizer timing). The server only ever sees `interrupt`. "The client went away" is not an interrupt; only this message is.
- Continuation is the client's decision too (`isContinuation`, `ChatEngine.swift:2484–2488`, needs `turnAudioFinishedCount`). It becomes two messages: `interrupt(.continuation(reclaim:))` then a fresh `utterance` with the merged text. The server withdraws the reclaimed exchange — transcript entries removed, approvals denied, harness interrupted — exactly today's `continueUtterance` minus the client-local bits.

### B.4 Server → client

```swift
public enum ServerMessage: Codable, Sendable {
    // session-level (sessionSeq)
    case welcome(Welcome)                              // serverID, protocolVersion, summaries, lease holders, your clientID echo
    case ack(Ack)                                      // messageID, .accepted | .duplicate | .rejected(Notice)
    case conversationList([ConversationSummary])
    case conversationCreated(ConversationSummary)
    case conversationUpdated(ConversationSummary)      // title, config, updatedAt, harness info
    case conversationDeleted(ConversationID)
    case leaseGranted(LeaseGrant)                      // to the claimant
    case leaseRevoked(LeaseRevoked)                    // to the former holder: .expired | .takenOver(by) | .released
    case leaseHolderChanged(role: ClientRole, holder: LeaseHolder?)   // broadcast
    case audioHolderState(AudioStateReport, holder: ClientID)         // relayed presence
    case bye(reason: String)

    // conversation-level (seq, replayable)
    case snapshot(ConversationSnapshot)                // full state at seq; replaces everything before it
    case exchangeAccepted(ExchangeAccepted)            // exchangeID, input, queuePosition
    case exchangeWithdrawn(ExchangeID, reason: WithdrawReason)
    case turnState(TurnStateChange)                    // exchangeID, .queued | .sent | .streaming | .awaitingApproval | .done(TurnOutcome)
    case replyDelta(ReplyDelta)                        // exchangeID, blockIndex, text
    case replyBlockDone(ExchangeID, blockIndex: Int)   // the client flushes its sentence buffer here (today claudeBlockDone)
    case toolActivity(ToolActivity)                    // exchangeID, toolName, friendlyName, .started | .finished(ok)
    case approvalRequested(ApprovalRequest)            // deterministic spokenAnnouncement included
    case approvalPhrased(ApprovalID, spokenAnnouncement: String)   // optional narrated upgrade, same deadline rules
    case approvalCancelled(ApprovalID, reason: String)
    case approvalResolved(ApprovalResolved)            // decision, via, byClient, at
    case artifact(ArtifactEnvelope)
    case notice(Notice)                                // exchangeID?, kind .info/.warning/.error, text, spoken: Bool
    case stateCore(StateCore)                          // phase, queueDepth, pendingApprovals, harness {sessionID, resolvedModel}
    case conversationFailed(reason: FailureReason)
}

public enum ConversationPhase: String, Codable, Sendable {
    case launching, idle, working, awaitingApproval, failed
}
```

*As implemented at natter#167 (2026-09-24): `ToolActivity` also carries `summary`, the approval describer's own words for the call (`PermissionAsk.writtenDescription`, NatterApprovals), computed once by the reducer. The transcript row is `[<summary>…]`, spelled by `ToolActivity.transcriptText` for both the server and the fold; the fold cannot import the describer, so it copies rather than derives. `.finished(ok)` is still absent (no harness event reports it).*

What is deliberately *not* on the wire: `listening`, `speaking`, `micOpen`, `partialText`, `bargeIn`. Those are facts about the device holding audio. The audio holder reports them via `audioState` and the server relays them as `audioHolderState` so a phone can show "the Mac is speaking", but they are not conversation state and are never persisted or replayed.

### B.5 Cursors, replay, snapshots

- The server stamps every conversation-scoped event with the next `Seq` and appends it to a bounded ring (`ReplayBuffer`, default 4 000 events or 10 minutes, whichever is smaller; deltas dominate and are small).
- `subscribe(conversationID, cursor: c)`: if `c` is within the ring, the server sends events with `seq > c` then continues live; if `c` is nil or older than the ring's head, it sends `snapshot(seq: S)` and continues live from `S+1`. Clients apply a snapshot by replacing state wholesale; deltas are otherwise append-only (assistant text append-only per exchange, completion monotone, withdrawal never followed by re-add), which is the same level-triggered property the current coalescing relies on (`UIBridge.swift:10–15`). *As implemented at natter#103 (2026-09-22): assistant text is append-only per exchange AND per row — a `replyBlockDone` seals the row it closes and the next non-empty `replyDelta` opens a new one, so one reply is one row per content block (ADR 0014); completion stays monotone, and `Projection(from:)` adopts a snapshot's trailing open assistant row so the deltas after a mid-reply snapshot continue it.*
- `ConversationSnapshot` = `{ seq, summary, config, transcript: [TranscriptEntry], exchanges: [ExchangeState], pendingApprovals: [ApprovalRequest], artifacts: [ArtifactEnvelope], stateCore }`.
- Reconnect: on `connected`, a client sends `hello`, then `subscribe` per conversation with its last applied `seq`, re-sends any client envelopes it never received an `ack` for (same `messageID`s), and re-claims the lease with its old token (honoured if unexpired, otherwise refused and the client announces the loss aloud if it can speak).
- Server restart: the ring is in memory only; persisted transcript is reloaded, clients get snapshots. An exchange that was active when the server died is marked `.done(.interrupted("server restarted"))` on load; queued-but-unsent exchanges are dropped with a notice.

### B.6 Transport

```swift
public enum ConnectionState: Sendable { case connecting, connected, disconnected(reason: String) }

public protocol ClientTransport: Sendable {
    var inbound: AsyncStream<ServerEnvelope> { get }
    var state: AsyncStream<ConnectionState> { get }
    func send(_ envelope: ClientEnvelope) async throws
    func close() async
}

public protocol ServerConnection: AnyObject, Sendable {
    var id: ConnectionID { get }
    var inbound: AsyncStream<ClientEnvelope> { get }
    func send(_ envelope: ServerEnvelope) async throws
    func close() async
}

public protocol ServerListener: Sendable {
    var connections: AsyncStream<any ServerConnection> { get }
}

/// Both ends in one process. Envelopes still pass through the JSON codec, so a
/// type that would not survive the wire fails here, today, not when the socket
/// transport arrives. Two AsyncStreams; the server side is an `InProcessListener`
/// that yields one connection per `connect()`.
public enum InProcessLink {
    public static func connect(to listener: InProcessListener, codec: WireCodec = .json) -> some ClientTransport
}
```

A future `WebSocketClientTransport` (URLSessionWebSocketTask, Tailscale) and `WebSocketListener` (Network.framework or NIO) implement the same three protocols; NatterClient and NatterServer never name a concrete transport. The codec is JSON lines with `ServerEnvelope`/`ClientEnvelope` as the frame; the enum payloads use Swift's synthesized Codable (`{"replyDelta":{...}}`), plus a decoding fallback case for forward compatibility (see Artifact, D.6).

*As implemented 2026-09-17 (owner review of PR #130, issue #132, natter#TBD):* `ClientTransport`, `ServerConnection`, `ServerListener` and the async `InProcessLink` conformer of them (`.pair()`/`.connect(to:)`, `InProcessListener`, `InProcessClientTransport`, `InProcessServerConnection`) were removed from `NatterProtocol` as unreachable with today's single in-process client — nothing outside their own tests ever called them. What runs is `SynchronousInProcessLink` (`InProcessLink.synchronous()`, PR 6.3), the hand-off `Sources/NatterComposition/VoiceSession.swift` actually uses; it is not one of these three protocols, deliberately (see its own doc comment). This section's shapes are still the ones a socket transport reintroduces — `WebSocketClientTransport`/`WebSocketListener` implementing `ClientTransport`/`ServerConnection`/`ServerListener` — the removal only deleted the single-conformer version that had no second implementation to justify the abstraction yet. The `Artifact` decoding fallback case this paragraph also mentions is unaffected by that removal, but see D.6 below: the placeholder `Artifact`/`ArtifactID` types themselves were removed the same day, for the same "no reader" reason.

### B.7 How today's UISnapshot/EngineViewModel map onto this

The app keeps a `@MainActor` view model fed by a coalesced stream — the shape that cured the freeze family (`docs/ACTOR-REFACTOR-PLAN.md`) is retained; only the producer changes.

| `UISnapshot` field (`UIBridge.swift:20–102`) | Source in the new design |
|---|---|
| `status` *(composed since PR 6.3: `NatterClient.ClientStatus.compose`, pinned row by row by `ClientStatusCompositionTests`; `.awaitingApproval` maps to `.thinking` because that is the value a parked ask left standing before, and `.failed` stays a `String` until 7.5)* | composed by NatterClient from `stateCore.phase` (server) and its own audio state: `launching→starting`, local venv install → `installing`, `idle` + mic live → `listening`, `working` → `thinking`, local playback → `speaking`, `awaitingApproval`, `failed(FailureReason)` (typed, no longer `String`) |
| `transcript`, `transcriptRevision`, `structureRevision` | `TranscriptLog` reduced client-side from `exchangeAccepted`/`replyDelta`/`toolActivity`/`notice`/`approvalResolved`/`exchangeWithdrawn`, revision counters kept exactly (H7) — *as implemented at PR 6.3 in `ClientProjection` over `NatterProtocol.Projection`, with row identity minted client-side (`Projection.rowIDs`) because the wire carries none and the app's list, store record and `Equatable` comparison are all built on `ChatTurn.id`* — *as implemented at natter#103 (2026-09-22): the fold's row inputs also include `replyBlockDone` (seals the open assistant row) and `turnState(.done)` (seals it and forgets the exchange's rows); `turnState(.streaming)` opens nothing, an assistant row opening on the first non-empty `replyDelta` of each content block (ADR 0014)* |
| `partialText` | client-local, from `UtteranceAssembler.preview` |
| `micOpen`, `bargeIn` | client-local (`MicGate` mirror, live barge-in policy) |
| `claudeSessionID`, `activeModel` | `stateCore.harness.sessionID` / `.resolvedModel` |
| `pendingApprovals` | `[ApprovalRequest]` from `approvalRequested`/`approvalPhrased`/`approvalCancelled`/`approvalResolved` — *at PR 6.3 still mapped back to `[PermissionAsk]` for the frame, because that is what the card and the CLI read; the type changes with the view (7.3)* |
| `pendingSpeechText` | client-local assembler contents |
| `seq`, `emittedAt` | kept as-is on `ClientViewState` for the monotonic apply guard and the lag instrumentation |
| new | `conversationID`, `queue: [ExchangeSummary]`, `artifacts`, `lease: LeaseStatus`, `audioHolder: LeaseHolder?`, `otherConversations: [ConversationSummary]` |

`EngineViewModel.apply` (`UIBridge.swift:287–351`) becomes `ConversationViewModel.apply(_ s: ClientViewState)`, same field order rule (H4), same per-field equality guards, same `drainLatest` rescue reading a `Mutex<ClientViewState?>` box. `EngineFinalState` (`UIBridge.swift:110–117`) disappears: the server is the authority on the transcript and session id, so nothing needs to be harvested from a dying engine — there is no dying engine. *(As implemented at PR 6.3: it is still here. There is still a dying engine, because `AppModel` swaps one per conversation; 7.1's lifecycle coordinator is what removes the swaps and with them this type.)* *(As implemented at PR 7.1, 2026-09-13: still here, and 7.1 was never what deletes it — it extracts the swap machine without removing the swaps. The coordinator reads it through `LifecycleFinalState` (`diedOnItsOwn`, `unsentSpeech`) and hands the concrete value back to the app for the transcript and session id, so the type is now behind a two-property seam and dies with the swaps.)*

---

## C. Where each ChatEngine responsibility goes

Legend: **S** server-side, **C** client-side, **S/C** straddles (resolution in the last column).

| Current state / handler (`ChatEngine.swift`) | New home | Side | Notes / straddle resolution |
|---|---|---|---|
| `ChatConfig` 7–46 | split: `ConversationConfig` (NatterProtocol: model, capability, workspace, privateFolders, promptOverrides) and `ClientAudioConfig` (NatterClient: ttsEngine, ttsVoice, locale, pauseSeconds, newThoughtSeconds, echoCancellation, bargeIn, micMode, auditoryCues) | S/C | The config straddles today; the split is the fix. Per-device settings stop being persisted per conversation. `alwaysAllowedTools` leaves config entirely (server policy). `resumeSessionID` leaves config (server record). **Done in PR 7.4b** (ADR 0011, implemented reversibly; status still `proposed`). Two corrections to this row, 2026-09-13: `harnessKind` is NOT in `ConversationConfig` — `HarnessKind` is NatterAgent's and NatterProtocol may not import NatterAgent, so it joins with the second harness as a wire-safe spelling of its own; and `title` is not config at all, it is `Conversation.title` with its `TitleSource`. `alwaysAllowedTools` and `resumeSessionID` are still seed-only fields ON `ChatConfig`, because the façade that takes them is still there (8.1); neither was ever persisted with the conversation. |
| `MicMode`, `BargeInMode` 49–130 | NatterClient (`ClientAudioConfig`) | C | unchanged types |
| `CapabilityLevel` 135–153 | NatterProtocol | S | harness-neutral; each harness maps it (`ClaudeCLIHarness.restrictionArguments`) |
| `ChatStatus` 155–163 | `ConversationPhase` (protocol) + `ClientPhase` (client) | S/C | see B.7 |
| `ChatTurn` 165–177 | `TranscriptEntry` (protocol): `.user(exchangeID,text)`, `.assistant(exchangeID,text,isComplete)`, `.toolActivity`, `.approval(resolved)`, `.notice`, `.artifactRef` | S | notices become typed; legacy `.notice` strings decode into `.notice` |
| `status`/`partialText`/`micOpen` didSet → `uiDirty` 194–199 | `ClientViewState` dirty flag in NatterClient | C | |
| `claudeSessionID`, `activeModel` 203–207 | `Conversation.harnessInfo` → `stateCore` | S | |
| `pendingApprovals` 211, `alwaysAllowed` 214 | `ApprovalQueue`, `ApprovalPolicy` (NatterApprovals, hosted by Conversation) | S | always-allow persisted server-side on *every* `.allowAlways`, fixing the voice-only-session bug |
| `announcementEcho` 221, `isOwnAnnouncementEcho` 2718–2722 | `UtteranceAssembler.spokenEchoWindow` (NatterUtterance) | C | the client knows what it just spoke; server adds `capturedWhileSpeaking` rejection as defense in depth |
| approval hold cue 236–255, 1834–1852, 2783–2792 | `CueScheduler.approvalHold` (NatterCues) driven by `pendingApprovals.count` and `speaking` | C | cues follow audio focus (vault) |
| thinking cue ladder 272–365, 1853–1941, `Earcons.stopWorking` at 2211–2215 | `CueScheduler.thinking` (NatterCues) | C | inputs: `phase == .working`, `!speaking`, `pendingApprovals.isEmpty`, `lastVoiceAt`, `speechImminent` — all client-known |
| `announcementVoice` 368–369, `voice(for:)` 2626–2635 | NatterSpeech `VoicePolicy` | C | |
| `narrator`, `narration`, `narrationDeadline` 373–388, 2646–2716 | NatterApprovals `ArgumentParaphraser` + race; Conversation emits `approvalRequested` then `approvalPhrased` | S | phrasing computed once, server-side; clients speak what they are given |
| snapshots/`latestSnapshot`/`uiDirty`/`snapshotSeq` 391–399, 1543–1573 | NatterClient `viewStates` + `latestViewState` box | C | H2 (finish in deinit) and the rescue box retained |
| `init`/`restoredTranscript`/`restoredPendingSpeech` 408–423 | gone: transcript comes from `snapshot`; pending speech never leaves the client | — | deletes `carriedSpeech`/`EngineFinalState` machinery in AppModel |
| `make(config:)` 483–507 | `NatterApp.Composition.makeInProcess()` | app | |
| `Event` enum 511–536 | split: `ClientEvent` (transcript, micLevel, tick, gestures, server envelope, spokenStart/End, audioConfigChanged, sttFailed) and `ConversationEvent` (harness events, client messages, policy timers) | S/C | |
| `running`/`generation`/`StartAborted`/`checkStillStarting` 540–546, 1027–1036 | NatterClient `AudioSession` start generation (client pipeline); Conversation has its own `harnessGeneration` | S/C | both sides keep the "re-check after every await during startup" rule |
| `audio`/`player`/`aecActive`/`analyzerFormat`/`configChangeObserver` 547–563 | NatterAudio `AudioGraph` | C | |
| `analyzer` 549, transcriber pump 1267–1279 | NatterSpeech `SpeechAnalyzerRecognizer` | C | |
| `claude: ClaudeStream?` 550, claude pump 1197–1211 | `Conversation.session: any HarnessSession` | S | the thing that becomes plural |
| `ttsWorker` 551, synth+play tasks 1213–1265 | NatterClient `SpeechPipeline` using NatterSpeech + NatterAudio | C | moved verbatim incl. the double epoch check at 1247–1248 |
| `eventBox` 555, nonisolated control funcs 959–1023 | NatterClient: same pattern, `Mutex<Continuation?>` | C | |
| `epoch` 560 (TTS epoch) | NatterClient `SpeechEpoch` (`Atomic<Int>`) | C | |
| `tickerAlive`/ticker thread 565, 1291–1306 | NatterSupport `ThreadTickSource` (prod) / `ManualTickSource` (tests) | C | server has its own coarse timer for lease expiry |
| `activityToken`/`setpriority` 568, 829–839 | NatterApp process setup (`ProcessPriority.declareLatencyCritical()`) | app | |
| `finals`/`volatileText`/`lastActivity` 572–574 | `UtteranceAssembler` | C | |
| `speaking` 575 | NatterClient `speaking` (from playback) | C | |
| `inTurn`/`turnEpoch` 576–577 | `Conversation.activeExchange != nil` (S); `turnEpoch` → client `SpeechEpoch` captured per exchange | S/C | the client learns "in turn" from `turnState`; local `speaking` and remote `working` compose |
| `replyBuffer`, sentence extraction 578, 2143–2151, 2086–2093 | NatterClient `SentenceChunker` on `replyDelta`/`replyBlockDone` | C | the server ships raw deltas; the chunker is TTS-specific |
| `lastSentUtterance`/`lastSentFinals`/`turnStartedAt`/`turnAudioFinishedCount`/`turnSentenceCount` 579–585 | `UtteranceAssembler.continuationState` + NatterClient turn accounting | C | `isContinuation` stays client-side |
| `endOfSpeechCuePending`, `cueIfSpeechFinished` 589, 2434–2440 | `CueScheduler.replyDone` | C | |
| `turnsAppended`/`currentAssistantTurnID`/`currentUserTurnID` 593–594, 2592–2603 | `Conversation` transcript bookkeeping keyed by `ExchangeID` | S | the "append assistant entry only on first output" rule moves with it — *as implemented at natter#103 (2026-09-22): the rule became "open an assistant entry only on non-empty text, and seal it at every content-block end and before any other append", so one reply is one entry per block; `turnsAppended` is now `replyStarted` (the `.streaming` flag, no row) and `replyTurnIDs` lists the reply's entries for a continuation (ADR 0014)* |
| `echoCooldownUntil` 598, 1587–1592, 2270–2272 | `UtteranceAssembler` (no-AEC echo cooldown) | C | |
| `noiseFloor`/`loudBufferCount`/`lastVoiceAt`/calibration 600–630, 1747–1794, 2372–2422 | `VoiceGate` (NatterVoiceGate) | C | |
| `micGate`/`micArmed`/`speechMuteUntil`/`speechMuted`/`refreshMicGate` 640–660, 2287–2297 | NatterAudio `MicGate` + NatterClient `MicPolicy.refresh()` single writer | C | the two-owner rule (8b in `ChatEngineAPI.md`) preserved |
| `pendingInterruptAcks` 667, 2159–2163, 2466, 2498 | `ClaudeCLISession` (NatterAgent) | S | harness quirk encapsulated; Conversation sees one `turnDone(.interrupted)` per interrupted turn |
| `micClosePendingAt`/`lastTranscriptEventAt`/`lastFinalAt`, gated flush 673–675, 1949–1973, 2324–2346 | `UtteranceAssembler.gatedClose` + `EndpointArbiter` | C | |
| watchdog `lastTickAt`/`lastLagLogAt` 679–681, 1798–1817 | NatterClient, recorded as typed `eventLoopStall`/`tickConsumerLag` | C | `verify-session.sh` keys on these |
| debug log 693–786 | NatterSupport `EventRecorder` + `LegacyLineFormatter` | shared | see D.7 |
| `start`/`beginStart`/`commitStart`/`runStartPipeline` 793–872 | NatterClient `AudioSession.start()` (client pipeline) + `Conversation.launch()` (server) | S/C | two independent lifecycles; the app no longer restarts audio to change a model |
| `ensureLocalVoicesInstalled` 1042–1087 | NatterSpeech `LocalVoiceProvisioner` | C | `installing(String)` becomes `installing(InstallProgress)` |
| `installMicTap`/`handleAudioConfigChange` 1338–1438 | NatterAudio | C | calibration reset on device change becomes a `VoiceGate.resetCalibration()` call triggered by an `AudioGraphEvent.inputDeviceChanged` |
| `stopInternal` 1440–1535 (45 resets) | gone as a list: each module's state is a value type reset by assigning `.initial`; deny-all-before-kill ordering (1476–1481) lives in `Conversation.shutdown()` | S/C | the reset list is the clearest symptom of the god actor; the cure is ownership, not a shorter list |
| `.transcript` 1584–1745 | `UtteranceAssembler.ingest(...) -> [AssemblerAction]` (C); approval voice interception → `approvalDecision(via: .voice)` message only if lease held (C→S) | S/C | the interception order (approval above backchannel above barge-in, comments at 1593–1598) is preserved inside the assembler |
| `.micLevel` 1747–1794 | `VoiceGate.ingest(level:now:)` | C | |
| `.tick` 1796–2020 | `VoiceClient.tick(now)`: watchdog, `MicPolicy.refresh`, `VoiceGate.recalibrate`, heartbeat record, `CueScheduler.tick`, `EndpointArbiter.evaluate` → maybe `utterance` | C | order preserved |
| `.forceSend`/`.micPress`/`.micRelease`/`.micToggle`/`.setBargeIn`/`.manualInterrupt` 2022–2060 | NatterClient gestures | C | `manualInterrupt` → `interrupt(.bargeIn(.manual))` |
| `.userText` 2062–2084 | NatterClient: typed approval answer → `approvalDecision(via: .typed)`; else `utterance(source: .typed)` | C | any client may type |
| `.claudeToolUse` 2095–2099 | `Conversation` → `toolActivity` | S | renders as "[Bash…]" in the CLI renderer, as an activity line in the app (#59). *Since natter#167 (2026-09-24) the line is the approval describer's (`[run git status…]`), and the harness reports the call from the CLI's per-block `assistant` line, the first that carries its input.* |
| `.permissionAsk` 2101–2121 | `Conversation` + `ApprovalPolicy.evaluate` → auto-allow (`approvalResolved(via: .policy)` + notice) or enqueue → `approvalRequested` | S | the `.approval(.requested)` cue and "announce only the first" rule are client-side reactions to the queue |
| `.permissionCancelled`/`.permissionDecision` 2123–2141 | `Conversation` | S | stale ids ignored, as today |
| `.claudeDelta`/`.claudeBlockDone` 2143–2151, 2086–2093 | `Conversation` appends to transcript and emits `replyDelta`/`replyBlockDone` | S | |
| `.claudeTurnDone` 2153–2187 | `Conversation` → `turnState(.done(outcome))`, next queued exchange starts | S | |
| `.claudeReady`/`.claudeFailed` 2189–2197 | `Conversation` → `stateCore`/`conversationFailed` | S | a harness death no longer tears down the mic |
| `.sttFailed`/`.audioConfigChanged` 2198–2202 | NatterClient | C | |
| `.spokenStart`/`.spokenEnd` 2204–2273 | NatterClient: `speaking`, `MicPolicy.refresh`, `CueScheduler.noteSpoken*`, `audioState` report | C | the `answerExpected` no-tail rule (2236–2245) stays; it needs `pendingApprovals` which the client has |
| `bargeIn(cause:)` 2455–2474 | client: `interruptPlayback` + send `interrupt`; server: deny-all then harness interrupt then `exchange.done(.interrupted)` + notice | S/C | deny-before-interrupt ordering (2459–2463) preserved server-side |
| `continueUtterance` 2490–2519 | client: restore finals, preview; server: `withdraw(exchangeID)` | S/C | |
| `requiredPauseSeconds`/`smartPauseEnabled` 2529–2552 | `EndpointArbiter` | C | stays disabled |
| `sendUtterance` 2564–2587 | client: cue `.sent`, reset turn accounting, send `utterance`; server: `exchangeAccepted`, transcript append, harness send, `turnState(.sent)` | S/C | |
| `resolve`/`denyPendingApprovals` 2727–2777 | `Conversation` + `ApprovalPolicy`; granted/denied cues are client reactions to `approvalResolved` | S | one resolve path for voice/touch/typed/policy/teardown, now also persisting |
| `failAndStop` 2794–2798 | split: client `AudioSession.fail` and server `Conversation.fail` | S/C | |
| `ClaudeStream` (whole file) | `ClaudeCLIHarness` | S | |
| `voiceSystemPrompt`/`voiceCodingAddendum` `ClaudeStream.swift:3–18` | `SystemPrompt` composed by Conversation from `PromptLibrary` (defaults shipped as resources, overridable on disk) | S | #52/#53 |
| `PermissionAsk` phrasing `ToolPermission.swift:55–346` | `ApprovalPhrasing` | S | |
| `PermissionVoiceAnswer` 554–600 | NatterApprovals (used by client to parse, by server nowhere — the client sends a decision, not text) | C uses, S owns type | parse stays ≤4 words exact match |
| `ToolPermissionStore` | `ApprovalPolicy` (rules) + `PermissionRuleStore` (disk) | S | |
| `Earcons` | NatterCues | C | |
| `ChatTitler` | `Conversation.autoTitle` via `OneShotModel` | S | titling moves server-side; `AppModel.regenerateTitle` guards (`AppModel.swift:494–527`) move with it |
| AppModel lifecycle chain 61–113, swap/settle 119–135, 347–419, 536–618 | deleted; selection = subscribe, config = `configureConversation`, harness relaunch is the conversation's own business | app | the largest net deletion in the plan. *(As implemented at PR 7.1, 2026-09-13: the machine is EXTRACTED, not yet deleted — `NatterClient/EngineLifecycleCoordinator.swift`, reached from `AppModel` through `reconfigure`/`switchSelection`/`discard`/`start`/`stop`/`shutdownForTermination`. The line citations above are stale from that commit on; what is left in AppModel at those sites is the app-shaped half — which record settles, how an engine is built.)* |
| `ToolPermissionStore` use in `AppModel.decide` 426–429 | gone; server persists | app | |
| `ChatStore`/`ConversationConfigSnapshot` | NatterPersistence `ConversationStore` | S | PR 7.4b moved `Conversation`, `TitleSource`, the record (`ConversationConfigRecord`, replacing the snapshot) and the single-file `ChatStore`. The `ConversationStore` NAME waits for what it actually means — per-conversation files plus an index, with the one-time migration — at 8.3. |
| `EventLoopWaker`, `StemControl`, `ChatView` monitor | NatterApp, unchanged; the waker feeds `drainLatest` on the new view model | app | |
| `speechtest chat` | `natter chat`: builds server+client in-process, same renderer, same probe seams | app | |

The three straddles the vault names, resolved:

1. **Utterance assembly** is client-side entirely. The server receives finished utterances with an `ExchangeID`. The one part that looked server-ish — restoring the sent utterance on continuation — stays client-side because the client still has `lastSentFinals`; the server only needs to withdraw the exchange.
2. **UI publishing** is client-side: the server publishes *conversation* events; the client reduces them plus its own audio facts into `ClientViewState`. Non-audio clients run the same reducer minus the audio inputs.
3. **Approvals with voice**: the *request*, *phrasing*, *policy* and *resolution* are server-side; the *interception of a spoken yes* and the *echo suppression* are client-side, gated on holding the audio lease; the server *rejects* any `via: .voice` decision from a non-holder or one flagged `capturedWhileSpeaking`, records a security event, and answers with `ack(.rejected)`. That is the two-sided enforcement of the #81 rule.

---

## D. Key type designs

### D.1 AgentHarness (NatterAgent)

```swift
public enum HarnessKind: String, Codable, Sendable { case claudeCLI, copilotCLI }

public struct HarnessCapabilities: Sendable {
    public var resumesSessions: Bool           // claude --resume
    public var interrupts: Bool                // control_request interrupt
    public var promptsForApproval: Bool        // --permission-prompt-tool stdio or equivalent
    public var streamsDeltas: Bool
    public var reportsToolUse: Bool
    public var acceptsSystemPrompt: Bool       // --append-system-prompt; false → Natter prepends conventions to the first input
    public var emitsArtifacts: Bool            // harness has a Natter-artifact tool it can call
}

public struct HarnessLaunchSpec: Sendable {
    public var model: ModelChoice?             // .alias("sonnet") | .exact("claude-…"); nil = harness default
    public var resumeSessionID: String?
    public var workspaceDirectory: String?
    public var capability: CapabilityLevel
    public var privateFolders: [String]
    public var systemPrompt: SystemPrompt      // composed: base voice prompt + capability addendum + conventions + per-chat
}

public protocol AgentHarness: Sendable {
    var kind: HarnessKind { get }
    var capabilities: HarnessCapabilities { get }
    func launch(_ spec: HarnessLaunchSpec) throws -> any HarnessSession
}

/// One live agent process. Every control method is synchronous and non-throwing
/// on purpose: Conversation.handle() must stay await-free (E.3), so writes are
/// fire-and-forget and failures come back as `.died`/`.turnDone(.error)` events.
public protocol HarnessSession: AnyObject, Sendable {
    var events: AsyncStream<HarnessEvent> { get }
    func send(_ text: String, exchange: ExchangeID)
    func respond(to invocation: ToolInvocationID, _ verdict: ApprovalVerdict)   // .allow | .deny(message)
    func interrupt()
    func shutdown()
}

public enum HarnessEvent: Sendable {
    case ready(sessionID: String, resolvedModel: String?)
    case textDelta(String)
    case blockDone
    case toolStarted(ToolActivityRef)                 // name, id?
    case approvalRequested(ToolInvocation)
    case approvalWithdrawn(ToolInvocationID)
    case artifact(Artifact)                           // only when capabilities.emitsArtifacts
    case turnDone(TurnOutcome)                        // .ok | .error(String) | .interrupted
    case died(reason: String)
}

/// Harness-neutral description of "a tool wants to run". Everything the approval
/// layer needs and nothing Claude-shaped: the raw input travels as JSONValue so
/// ApprovalPhrasing.rawArgument (ToolPermission.swift:449–465) keeps working.
public struct ToolInvocation: Sendable, Codable {
    public var id: ToolInvocationID
    public var toolName: String
    public var displayName: String
    public var description: String?
    public var input: JSONValue
}
```

`ClaudeCLIHarness` is `ClaudeStream.swift` re-homed: `parse(line:into:)` emits `HarnessEvent` instead of `StreamEvent`; `interrupt()` increments a private `pendingAcks` counter and the parser swallows the next `result is_error=true` per pending ack, emitting `turnDone(.interrupted)` exactly once per interrupted turn (today's logic at `ChatEngine.swift:2159–2163`, with the field-trace comment). *Status 2026-09-13 (PR 2.2):* the re-homing is done and `parse(line:)` returns `HarnessEvent?`, but the ack counter is still `ChatEngine.pendingInterruptAcks`. It cannot move before `turnDone` carries a `TurnOutcome`: the engine logs `clde turnDone err=true` for the swallowed event and then `interrupt ack consumed (N still pending)`, and both lines are in the verify probes' vocabulary, so swallowing inside the harness would change the trace. The two move together in Phase 5. `turnDone(.ok)` after a denial stays `.ok` (rule 9 in `ChatEngineAPI.md`). A `FakeHarness` in the test support target scripts events from a fixture file and records `send`/`respond`/`interrupt` calls.

### D.2 Conversation actor and state machine (NatterConversation)

```swift
public actor Conversation {
    public let id: ConversationID
    public nonisolated let events: AsyncStream<ServerMessage>       // unsequenced; SessionServer stamps seq
    public init(record: ConversationRecord, harness: any AgentHarness, policy: ApprovalPolicy,
                paraphraser: any ArgumentParaphraser, clock: any NatterClock, recorder: EventRecorder)

    // control surface — synchronous, await-free on the actor (E.3)
    public func launch()
    public func accept(_ utterance: Utterance, from client: ClientID) -> ExchangeAcceptance   // .accepted | .duplicate | .rejected
    public func interrupt(_ reason: InterruptReason, from client: ClientID)
    public func decide(_ decision: ApprovalDecisionMessage, from client: ClientID, holdsAudio: Bool) -> DecisionOutcome
    public func reconfigure(_ patch: ConversationConfigPatch)     // may relaunch the harness with --resume
    public func snapshot() -> ConversationSnapshot
    public func shutdown()                                        // deny-all first, then harness.shutdown()
}
```

The body is a pure reducer so the state machine is testable without the actor:

```swift
struct ConversationState: Sendable {
    var phase: Phase                       // .launching | .idle | .active(ExchangeID) | .failed(FailureReason)
    var queue: [Exchange]                  // FIFO; at most one .active
    var transcript: TranscriptLog
    var approvals: ApprovalQueue
    var harness: HarnessInfo?              // sessionID, resolvedModel
    var config: ConversationConfig
}
struct Exchange: Sendable {
    let id: ExchangeID; let input: ExchangeInput; var output: ExchangeOutput
    var state: ExchangeState               // .queued | .sent | .streaming | .awaitingApproval | .done(TurnOutcome) | .withdrawn
    let acceptedAt: Date; var completedAt: Date?
}
enum ConversationEvent { case harness(HarnessEvent), client(ClientCommand), timer(TimerFired) }
enum Effect { case harnessSend(String, ExchangeID), harnessRespond(ToolInvocationID, ApprovalVerdict),
              harnessInterrupt, harnessRelaunch(HarnessLaunchSpec), emit(ServerMessage),
              record(RecordedEvent), persist(ConversationRecord), startNarration(ApprovalRequest) }
enum ConversationReducer {
    static func reduce(_ s: inout ConversationState, _ e: ConversationEvent, now: Date) -> [Effect]
}
```

Transitions (exchange-level; conversation `phase` follows the active exchange):

```
                 accept(utterance)            harness ready & queue head
  (none) ───────────────────────► queued ───────────────────────────► sent
                                    │ interrupt(.continuation)          │ first textDelta / toolStarted
                                    ▼                                   ▼
                                 withdrawn                          streaming ◄─────────────┐
                                                                        │ approvalRequested  │ approvalResolved
                                                                        ▼                    │ (all resolved)
                                                                 awaitingApproval ───────────┘
      sent/streaming/awaitingApproval ── turnDone(.ok) ──► done(.ok)
      sent/streaming/awaitingApproval ── interrupt(.bargeIn) ──► [deny-all → harnessInterrupt] ──► done(.interrupted)
      any active ── harness died ──► done(.error) ; conversation phase .failed ; relaunch on next accept
      done(any) ── next queued exchange exists ──► that exchange: queued → sent
```

Ownership answers:
- `inTurn` is `phase == .active(_)`; there is no boolean to forget.
- The TTS epoch is *not* a conversation concept; the client bumps its `SpeechEpoch` on `interrupt`/`exchangeWithdrawn`/`leaseRevoked`.
- `turnEpoch`'s one server-ish job (ignore deltas of a cancelled turn) is subsumed by `ExchangeID`: deltas carry it, and the client drops deltas for an exchange it knows is withdrawn or done(.interrupted).
- Queue policy v1: strictly FIFO, one active; a new utterance while one is active is *queued* only if the client asked for it (`Utterance.queueIfBusy: Bool`, default false → the client sends an `interrupt` first exactly as today). This keeps today's behaviour while making the queue real. Reordering and cancel-before-run are open (G).

### D.3 Audio lease (NatterProtocol + NatterServer)

```swift
public enum ClientRole: String, Codable, Sendable, CaseIterable { case audio }   // roles later: artifactSurface, ambientView

public struct LeaseGrant: Codable, Sendable {
    public var role: ClientRole; public var token: LeaseToken; public var holder: ClientID
    public var grantedAt: Date; public var expiresAt: Date; public var renewEvery: Duration   // e.g. ttl 15 s, renew 5 s
}
public struct LeaseHolder: Codable, Sendable { public var clientID: ClientID; public var displayName: String; public var since: Date }
public enum LeaseRevoked: Codable, Sendable { case expired, takenOver(by: LeaseHolder), released }

// server-side, value type owned by SessionServer
struct LeaseTable {
    mutating func claim(_ c: LeaseClaim, from: ClientID, name: String, now: Date) -> ClaimResult   // .granted(LeaseGrant) | .held(by:)
    mutating func renew(_ t: LeaseToken, now: Date) -> LeaseGrant?
    mutating func release(_ t: LeaseToken) -> ClientID?
    mutating func expire(now: Date) -> [(ClientRole, ClientID)]         // called from the server's coarse tick
    func holder(of role: ClientRole) -> LeaseHolder?
    func holds(_ client: ClientID, _ role: ClientRole) -> Bool
}
```

Rules (from the vault): claims are explicit, never inferred; a claim against a live lease is refused unless `takeover == true` (a user gesture on the claiming device); on expiry the role becomes *free* and `leaseHolderChanged(holder: nil)` is broadcast — the server never auto-assigns a microphone; the former holder gets `leaseRevoked(.expired)` and must close its mic gate, stop playback and bump its speech epoch synchronously on receipt; the new holder speaks a notice ("Audio moved to iPhone") so the silent device does not read as broken. A lone client claims on start and behaves exactly as today.

### D.4 Approval model (NatterProtocol + NatterApprovals)

```swift
public struct ApprovalRequest: Codable, Sendable, Identifiable {
    public var id: ApprovalID
    public var conversationID: ConversationID
    public var exchangeID: ExchangeID
    public var toolName: String                       // the key always-allow remembers
    public var friendlyName: String                   // ToolPermission.swift:467–472
    public var summary: String                        // for the eye; ToolPermission.swift:503–518
    public var rawArgument: String
    public var rawArgumentIsStructured: Bool
    public var riskClauses: [String]                  // structured copy of what riskSuffix appended, for UI badges
    public var spokenAnnouncement: String             // SERVER-computed; clients speak this verbatim and never recompute
    public var askedAt: Date
    public var expiresAt: Date?                       // nil = no timeout (today's behaviour); see G
    public var answerPolicy: AnswerPolicy             // spokenAnswer: .audioHolderOnly, touch: .anySubscriber
}

public enum DecisionVia: String, Codable, Sendable { case voice, touch, typed, policy, interrupt, teardown, timeout }
public struct ApprovalResolved: Codable, Sendable {
    public var id: ApprovalID; public var decision: ApprovalDecision; public var via: DecisionVia
    public var byClient: ClientID?; public var at: Date
}
```

Server-side policy (NatterApprovals):

```swift
public struct ApprovalPolicy: Sendable {
    public var alwaysAllowed: Set<String>             // global per tool name (ToolPermissionStore.swift rationale); persisted on every .allowAlways
    public var timeout: Duration?                     // nil today
    public func evaluate(_ inv: ToolInvocation) -> PolicyVerdict          // .autoAllow | .ask
    public func mayAnswer(_ d: ApprovalDecisionMessage, holdsAudio: Bool) -> AnswerCheck
        // via .voice: requires holdsAudio && !capturedWhileSpeaking; via .touch/.typed: always
    public static func denyAllMessage(for reason: DenyAllReason) -> String  // "Interrupted by the user." / "The conversation ended before the user answered."
}

public enum ApprovalPhrasing {
    /// Deterministic line. Moved verbatim from PermissionAsk.spokenAnnouncement(object:) with
    /// spokenLeadIn, spokenObjectFallback, spokenAnchor, commandProgram, riskSuffix(spoken:deterministic:).
    public static func announcement(for inv: ToolInvocation, paraphrase: String?) -> (line: String, risks: [String])
}

public protocol ArgumentParaphraser: Sendable {
    func phrase(for inv: ToolInvocation) async -> String?   // nil = none in time / unavailable
    func prewarm() async
}
```

The deterministic risk-clause rule is preserved by construction: `announcement(for:paraphrase:)` is the *only* producer of `spokenAnnouncement`, it is server-side, and the `deterministic: Bool` dedup switch (`ToolPermission.swift:211–227`) is derived from `paraphrase == nil` inside it. A client cannot compose its own announcement because it has no paraphraser and the wire carries the finished line. The narrated upgrade follows the same path: `Conversation` emits `approvalRequested` with the template immediately, races the paraphraser against the 0.8 s deadline (`ChatEngine.swift:2669–2689`, moved), and emits `approvalPhrased` only if the race is won and the ask is still at the head of the queue (the `speakAnnouncement` guard at `2698–2701`). The audio client waits for the phrased line up to the same deadline measured from `approvalRequested.at`, then speaks whichever it has.

Deny-on-teardown and deny-on-interrupt (`ChatEngine.swift:2759–2777`) live in the reducer as the first effect of `shutdown()` and `interrupt(.bargeIn)`, ahead of `harnessInterrupt`/`harness.shutdown()`, with `via: .teardown`/`.interrupt` so the resolution is visible and recorded.

### D.5 Clock and scheduler (NatterSupport)

```swift
public protocol NatterClock: Sendable {
    var now: Date { get }
    func sleep(for: Duration) async throws
}
public struct SystemClock: NatterClock {}
public final class TestClock: NatterClock, @unchecked Sendable { public func advance(by: Duration) }

/// The 250 ms spine (ChatEngine.swift:1281–1306 and its reasons). Production uses the raw
/// thread; tests call `fire(now:)` by hand.
public protocol TickSource: Sendable { var ticks: AsyncStream<Date> { get }; func stop() }
public final class ThreadTickSource: TickSource   // Thread, .userInteractive, 0.25 s
public final class ManualTickSource: TickSource   // fire(at:)
```

Every time-dependent reducer takes `now: Date` and returns deadlines instead of reading `Date()`: `VoiceGate.ingest(level:now:)`, `EndpointArbiter.evaluate(now:) -> .hold(reason) | .fire(via)`, `UtteranceAssembler.gatedCloseVerdict(now:)`, `CueScheduler.tick(now:inputs:) -> [CueAction]` where `CueAction = .play(Cue) | .stopWorking | .record(...)`. `CueTimings` is a struct with the eleven constants from `ChatEngine.swift:253–365` and `static func scaled(by:)`, so `verify-thinking.sh`'s `SPEECHCHAT_THINK_CUE_SCALE` maps to one value read at composition time, and the unit tests pass compressed timings directly.

### D.6 Typed Artifact (NatterProtocol)

```swift
public enum Artifact: Codable, Sendable {
    case diff(DiffArtifact)               // path, hunks [{oldStart, newStart, lines [{kind: .context/.added/.removed, text}]}], summary
    case fileExcerpt(FileExcerptArtifact) // path, language?, startLine, lines, highlightedRange?
    case chart(ChartArtifact)             // title, kind (.bar/.line/.sparkline), series [{label, points}]
    case checklist(ChecklistArtifact)     // title, items [{text, state: .todo/.done/.blocked}]
    case progress(ProgressArtifact)       // task, steps [{label, state}], current
    case unknown(type: String, spokenFallback: String)   // decoding fallback: an older client still speaks it

    /// Declared per type, never free text from the agent: the sofa-mode rendering.
    public var spokenFallback: String     // diff: "Changed N lines in <basename>: <summary>"; unknown: its own field
}

public struct ArtifactEnvelope: Codable, Sendable, Identifiable {
    public var id: ArtifactID; public var conversationID: ConversationID; public var exchangeID: ExchangeID
    public var createdAt: Date; public var artifact: Artifact
    public var spokenFallback: String     // denormalized copy, so the fallback survives a version skew
    public var schemaVersion: Int
}
```

Production path (server): a harness that can emit artifacts does so through a tool call the harness adapter intercepts (`HarnessEvent.artifact`); for Claude CLI this would be an MCP tool Natter registers, which also rides the existing approval plumbing. Artifacts are persisted with the conversation (`ConversationRecord.artifacts`) and have identity (`ArtifactID`) so "that diff from an hour ago" is addressable. Rendering is native (NatterApp), per the vault.

### D.7 Log / event recorder (NatterSupport)

```swift
public struct RecordedEvent: Codable, Sendable {
    public var t: Double                      // seconds since recorder start (today's %8.2f stamp)
    public var at: Date
    public var source: RecordSource           // .client, .server, .conversation, .audio, .harness, .app
    public var conversationID: ConversationID?; public var exchangeID: ExchangeID?; public var clientID: ClientID?
    public var kind: RecordKind
    public var fields: [String: JSONValue]    // kind-specific, documented per case
}

public enum RecordKind: String, Codable, Sendable {
    case sessionStart, sessionStop, tickAlive, eventLoopStall, tickConsumerLag
    case sttFinal, sttVolatile, endpointHold, endpointFire, promoteVolatile, send, bargeIn, `continue`, backchannelIgnored, gatedTailDropped, gatedFlush
    case micOpen, micClosed, micMuted, micUnmuted, bargeInChanged, calibrate, audioConfigChanged, audioRestarted, aecState
    case playStart, playEnd, say
    case harnessReady, harnessTool, harnessBlockDone, harnessTurnDone, harnessFailed, interruptAckConsumed
    case permAsk, permAutoAllow, permDecide, permDenyAll, permCancelled, permHoldCue, permNarrate, permEchoDropped, permVoiceRejected, permUnknownID
    case thinkCue, thinkCueLate, thinkCueDeferred, thinkCueCut, thinkCueClear
    case leaseGranted, leaseRenewed, leaseReleased, leaseExpired, leaseRefused
    case exchangeAccepted, exchangeDuplicate, exchangeWithdrawn, snapshotSent, replayed, subscriberDropped
    case appNote, uiLag, uiRescueLeading, uiPumpRevived, uiRenderStale, uiRenderObserved
}

public protocol EventRecorder: Sendable { func record(_ e: RecordedEvent) }

/// JSONL, one object per line, rotation at ~2 MB on session start (ChatEngine.swift:696–728 rules),
/// path from NATTER_EVENT_LOG (legacy SPEECHCHAT_DEBUG_LOG honoured) or Application Support.
public final class JSONLRecorder: EventRecorder

/// Renders each RecordedEvent as the exact prose line the current verify-*.sh greps for
/// ("perm ASK Bash [abcd1234] …", "think cue 2", "SEND …", "=== engine start …", "tick alive [...]").
/// Installed as a second sink during migration so the scripts stay green unchanged; removed once
/// they read the JSONL with jq. The formatter is the migration safety net and is itself unit-tested
/// against a fixture of today's log lines.
public struct LegacyLineFormatter { public func line(for e: RecordedEvent) -> String? }
public final class MultiRecorder: EventRecorder      // fan-out to [JSONLRecorder, LegacyTextRecorder]
```

Both server and client record into the same file when in-process (one timeline, as today's `noteExternal` intended); a remote client records locally and its events carry `clientID`. The typed kinds make the #81 class of incident traceable: every approval resolution carries `via`, `byClient`, `capturedWhileSpeaking`, the announcement's `playEnd` timestamp and the `heardAt` of the answer.

---

## E. Concurrency model

### E.1 Per module

| Module | Isolation | Sendable story |
|---|---|---|
| NatterProtocol | none; all `struct`/`enum` `Sendable & Codable`. `InProcessLink` uses `AsyncStream` continuations (Sendable). | strict |
| NatterSupport | `Mutex<Value>` (Synchronization framework, macOS 15+) replaces `LockedBox`; `Atomic<Int>` replaces `Epoch`; `Mutex<Bool>` replaces `GateFlag`. `JSONLRecorder` is a `final class` with a `Mutex<FileHandle?>`. `ThreadTickSource` owns a `Thread` and a `Mutex<Bool>` alive flag. | strict |
| NatterAgent | `ClaudeCLISession: final class, @unchecked Sendable` isolating `Process`/`Pipe`; readability handlers run on GCD and only touch a `Mutex`-guarded line buffer and a continuation. Control methods are nonisolated synchronous writes to the stdin pipe. One `@unchecked` per harness, documented. | one unchecked |
| NatterApprovals | value types + `actor ApprovalNarrator` (holds the non-Sendable `LanguageModelSession`, as today). | strict |
| NatterConversation | `actor Conversation`; state is one `ConversationState` value; `handle(_:)` is `reduce` + effect application with **zero awaits** (effects are synchronous harness writes, stream yields, recorder calls). Narration is the one async effect and runs in a child `Task` that re-enters the actor with a message, exactly today's `announce`/`speakAnnouncement` pair. | strict |
| NatterPersistence | `actor ConversationStore` with debounced writes (the `Task.sleep` debounce from `ChatStore.swift:211–218`). Records are Sendable values. | strict |
| NatterServer | `actor SessionServer`; per-subscriber outbound `AsyncStream<ServerEnvelope>` unbounded with a cap (a subscriber more than N behind is closed and reconnects via snapshot — dropping is never silent). Conversation streams are consumed by server-owned tasks that stamp `seq` and fan out. | strict |
| NatterAudio | `actor AudioGraph` owns `AVAudioEngine`; the tap closure captures only `MicGate` (Mutex), a continuation, and the `AVAudioConverter` it created (`nonisolated(unsafe) let`, owned by the audio thread for the tap's lifetime — the one documented unchecked capture, mirroring `ChatEngine.swift:1357`, `1401`). `PlaybackController` polls `SpeechEpoch` every 100 ms as today. | one unsafe capture |
| NatterVoiceGate / NatterUtterance / NatterCues | pure `struct`s with `mutating func`; no actors, no time reads. `NSSoundCuePlayer` keeps the `LockedBox<NSSound?>` idea as `Mutex<NSSound?>` plus its serial queue (`Earcons.swift:67–106`). | strict (+ NSSound box) |
| NatterSpeech | `actor LocalTTSWorker` (the NSLock/waiter pair at `TTSWorker.swift:13–14` maps directly onto actor isolation: one in-flight request); `SpeechAnalyzerRecognizer` returns an `AsyncThrowingStream<RecognitionResult>`. | strict |
| NatterClient | `actor VoiceClient`; same shape as today's engine: merged `AsyncStream<ClientEvent>`, `handle(_:)` with zero awaits, nonisolated control funcs yielding through `Mutex<Continuation?>`, `viewStates: AsyncStream<ClientViewState>(.bufferingNewest(1))` finished in `deinit`, `latestViewState: Mutex<ClientViewState?>` for the rescue. Transport inbound is pumped into the same event stream so server messages are handled on the same serial loop as mic events — no second place to race. | strict | **As implemented at PR 8.1:** every word of this is true of the actor, but the actor is `NatterComposition.VoiceSession`, not NatterClient's. The host applies `ConversationEffect` and `ApprovalEffect` beside `ClientEffect`, which a client module may not name (§1.2); `NatterClient.VoiceClient` is the `final class` it owns and calls synchronously, and the transport inbound is drained into the same `handle` rather than pumped, the link being synchronous since 6.3. ADR 0012. |
| NatterApp | `@MainActor` view model and AppModel; `EventLoopWaker`/`StemControl` unchanged. | strict |

### E.2 The audio thread boundary

Unchanged in principle, relocated into NatterAudio: the only code on the audio render thread is the tap closure (`ChatEngine.swift:1362–1413`). It reads `MicGate` (ground truth; `ClientViewState.micOpen` is a lagging mirror, `UIBridge.swift:40–43`), feeds silence not nothing when gated (the audited gated-mode fix at `1363–1369`), emits `MicLevel` events and resampled buffers via continuations, and never touches an actor. `MicPolicy.refresh()` in NatterClient is the single writer of the gate, combining `micArmed` and the barge-in-off mute as today (`2287–2297`).

### E.3 Invariants: preserved or replaced

| Invariant today | Fate |
|---|---|
| No `await` in `handle(_:)` (`ChatEngine.swift:1328–1333`, G5) | Preserved on both actors and made checkable: `ConversationReducer.reduce` and `ClientReducer.reduce` are synchronous pure functions; the actors only apply effects. A test asserts the effect list contains no "awaiting" effect kinds. **As implemented at PR 6.3: preserved, with one actor rather than three** — `SessionServer` and `VoiceClient` are `final class`es on the façade's executor (ADR 0003) and the in-process link is a synchronous hand-off, so `handle` is 65 code lines with zero `await` and so is `stopInternal`. **At PR 8.1 the one actor is `NatterComposition/VoiceSession.swift:handle(_:)`** (65 code lines, zero `await`; `stopInternal()` 44, zero), and the three effect appliers beside it are why it is in the composition layer (ADR 0012). |
| Snapshot stream finished only in `deinit` (H2) | Preserved for `VoiceClient.viewStates`. Server→subscriber streams are finished explicitly on unsubscribe/disconnect, which is fine because the server owns their lifetime. *At 6.3 it became `NatterClient/ViewStatePublisher.swift:deinit`; unchanged by 8.1.* |
| `micGate` is audio-thread ground truth; single writer `refreshMicGate` (8b) | Preserved as `MicGate` + `MicPolicy.refresh()`. *As implemented: `NatterSupport.GateFlag` read by the tap, single writer `NatterClient/VoiceClient.swift:refreshMicGate()` over `NatterVoiceGate.MicGatePolicy`; unchanged by 8.1.* |
| Epoch invalidation of TTS with the double check after conversion (`1242–1248`) | Preserved verbatim in `SpeechPipeline`; the epoch becomes `Atomic<Int>`. Additionally bumped on `leaseRevoked` and `exchangeWithdrawn`. *As implemented: `NatterSpeech/SpeechPipeline.swift` over `NatterSupport.Epoch`, held by `NatterClient/VoiceClient.swift:epoch`; unchanged by 8.1.* |
| `pendingInterruptAcks` (`661–667`) | Replaced by accounting inside `ClaudeCLISession`; the conversation sees clean `turnDone(.interrupted)`. **As implemented at PR 5.3 and unchanged at 6.3: still in `ConversationState`**, because the swallow is two flight-recorder lines the probes read (`clde turnDone err=true`, then `interrupt ack consumed`); it moves when `HarnessEvent.turnDone` carries `.interrupted` and those lines change with it. |
| `stop()` atomic on the actor with load-bearing field-capture order (`932–942`, G3) | Replaced: there is nothing to capture; the server holds the transcript and session id, the client holds pending speech which never leaves it. **As implemented at PR 6.3 (2026-09-13): PRESERVED, not replaced.** There is still something to capture, because `AppModel` still swaps engines and still consumes `EngineFinalState`: `status`/`pendingSpeechText` before teardown, `transcript` after it (teardown's `closeTurnAtStop` is the last transcript mutation). The transcript comes from the CLIENT's view and the session id from the server — row identity is client-local, so the app's mirror and this read have to agree about it. The row disappears with `EngineFinalState` at 7.1, when there are no engine swaps left. **Still here after 8.1**, because 7.1 moved the swaps into `EngineLifecycleCoordinator` rather than removing them: the capture order is `NatterComposition/VoiceSession.swift:stop()` and the type is `NatterComposition/EngineFinalState.swift`. |
| Generation check after every await in startup (`1034–1036`) | Preserved in `AudioSession.start()` (client) and `Conversation.launch()` (server). *As implemented: one `NatterComposition/VoiceSession.swift:checkStillStarting(_:)`, called after every await in `startPipeline` and `ensureLocalVoicesInstalled`, because there is one startup sequence and not two; unchanged by 8.1.* |
| VM apply order `status` → `transcript` → `partialText` (H4) | Preserved in `ConversationViewModel.apply`. *As implemented: `NatterClient/ConversationViewModel.swift:apply(_:via:)`; unchanged by 8.1.* |
| `latestSnapshot` rescue + waker (`UIBridge.swift:375–386`) | Preserved; it addresses MainActor starvation, which the split does not change. *As implemented: `NatterClient/ViewStatePublisher.swift:latest` drained by `NatterClient/ConversationViewModel.swift:drainLatest()`, waker still `SpeechChatApp/EventLoopWaker.swift`; unchanged by 8.1.* |
| Deny pending approvals before interrupt/kill (`1476–1481`, `2459–2463`) | Preserved as effect ordering in the reducer; tested. *As implemented: `NatterConversation/ConversationReducer.swift` for barge-in and continuation; teardown keeps its own call, `NatterComposition/VoiceSession.swift:stopInternal()` → `denyPendingApprovals(...)` before `server.shutdownHarness()`. Unchanged by 8.1.* |
| Only finalized text is sent (`2554–2556`) | Preserved in `UtteranceAssembler.take()`. *As implemented: `NatterUtterance/UtteranceAssembler.swift`, driven by `NatterClient/VoiceClient.swift`; unchanged by 8.1.* |
| Announcement interception above backchannel above barge-in (`1593–1598`) | Preserved in `UtteranceAssembler.ingest`, tested with the three orderings. *As implemented at 6.3: `NatterClient/VoiceClient.swift:transcript(text:isFinal:facts:)`, the client owning the utterance; unchanged by 8.1.* |
| Hazards H1 (CLI reads actor not mirror) | Replaced: the CLI reads `await client.phase` after `start()`; same rule, new name. *As implemented: still `status`, composed by `NatterClient.ClientStatus` and read off the actor at `NatterComposition/VoiceSession.swift:status` by `speechtest/Chat.swift`; unchanged by 8.1.* |
| AppModel FIFO lifecycle chain (G6, `AppModel.swift:61–113`) | Deleted: no engine swaps. The remaining async op is `shutdownForTermination` → `server.shutdown()` + `client.stop()`, still behind `.terminateLater` (G7). **As implemented at PR 7.1 (2026-09-13): PRESERVED and moved**, to `NatterClient.EngineLifecycleCoordinator` — there are still engine swaps, so the chain, the epoch, the intent and the stash are all still load-bearing; what changed is that they are now pinned by 24 tests over a fake engine with controllable `stop()` latency instead of by comment. The row comes true when the client subscribes instead of being rebuilt. *At 8.1 the machine is unchanged at `NatterClient/EngineLifecycleCoordinator.swift`; only the conformances moved, to `NatterComposition/EngineLifecycle.swift`, and the re-export the app used to reach it through is gone.* |

---

## F. Extension points

| Vault item | What makes it cheap in this design |
|---|---|
| **Multiple conversations / spokes (#16)** | `SessionServer` already holds `[ConversationID: Conversation]`; a spoke is a `Conversation` created with `ConversationConfig.role = .spoke(parent:)` and no audio client subscribed for speech. Its `turnDone` is injected into the hub as `Utterance(source: .system(from: spokeID))` or a `notice` — the "result injected as an event" pattern. Spoke approvals already route by `conversationID`/`approvalID`, removing the flat-list blocker the vault sized as "what makes it big". |
| **Second harness (Copilot CLI)** | Implement `AgentHarness` + `HarnessSession`; set `capabilities`. Where a capability is false the conversation degrades explicitly: no `promptsForApproval` → every tool runs under the harness's own policy and Natter shows `toolActivity` only, with a notice on launch; no `acceptsSystemPrompt` → the conventions text is prepended to the first `send`. `ConversationConfig.harness: HarnessKind` selects it per chat. |
| **Second client (iOS)** | Imports NatterProtocol, NatterClient and the client leaves; NatterAudio/NatterSpeech grow iOS implementations behind the same protocols (the Kokoro-on-Core ML port the vault cites). A `WebSocketClientTransport` is the only new networking code. It claims the lease explicitly; everything else is already multi-subscriber. |
| **Typed artifacts** | `Artifact` is on the wire and persisted from day one with `unknown` fallback; adding a type is a new enum case plus a native view; the agent emits them through a harness-intercepted tool (`HarnessEvent.artifact`). |
| **Client roles** | `ClientRole` is an enum with one case; `LeaseTable` is already role-keyed; a new role is a case plus a server rule for which messages it gates (artifacts to `.artifactSurface`). "Say it" assignment is a meta-command the hub resolves to `leaseClaim(role:, takeover: true)` on behalf of a named client. |
| **(input → output) queue with delayed-reply back-reference** | `Exchange` pairs input and output with `acceptedAt`/`completedAt`. When an exchange completes after a later one was accepted, the server marks `ExchangeOutput.answersEarlierInput = true`; the audio client, at delivery time, asks `requestReopener(exchangeID)` and the server runs the cheap `OneShotModel` (same shape as the titler) to return `reopener(exchangeID, text)` which the client speaks ahead of the reply. Nothing in the protocol changes except two messages. |
| **Editable system prompt (#52)** | `SystemPrompt` is composed by `Conversation` from `PromptLibrary` (files under Application Support, defaults as bundled resources) instead of the compiled constants at `ClaudeStream.swift:3–18`; changes apply at the next harness launch (the clean-boundary rule the vault wants for cache reasons). |
| **Per-chat prompts / personas (#53)** | `ConversationConfig.promptOverrides: PromptOverrides` (persisted, on the wire, editable via `configureConversation`); personas are presets of it. |
| **Harness-neutral conventions** | `SystemPrompt.conventions` is injected by Natter for every harness, independent of `CLAUDE.md`. |
| **Server daemon / Tailscale** | NatterServer has no UI or audio dependency; `natterd` is `SessionServer` + `WebSocketListener` + `PermissionRuleStore`. |
| **Proactive speech, notifications** | A server-originated `notice(spoken: true)` or a system `Utterance` on the hub reaches whichever client holds audio; the lease table is the "where it speaks" answer. |

---

## G. Risks and open questions

1. **Approval announcement latency across the wire.** Today the narrator's 0.8 s head start and the spoken question are on one actor. With `approvalRequested` + `approvalPhrased`, the audio client must implement the same deadline race locally; the risk is speaking the template and then receiving the phrased line. Rule proposed: once a client has started speaking an announcement it ignores `approvalPhrased` for that id. Needs a probe (`verify-permission.sh` with `SPEECHCHAT_NO_NARRATOR` on/off) to confirm identical timing in-process.

2. **Splitting `ChatConfig` changes what is persisted.** TTS/STT/mic settings stop being per-conversation. The current per-chat settings UI (`SettingsSheet.swift`) conflates them; the owner should confirm that voice/engine/mic mode are per-device preferences, while model/capability/workspace/prompt are per-conversation. The vault's "voices must be consistent across devices" suggests a future server-held `VoiceProfile`; left out of v1.

   *Resolved as far as code can resolve it, PR 7.4b (2026-09-13).* Implemented reversibly and recorded in ADR 0011, whose status stays `proposed` because the owner has not confirmed it: the on-disk keys are unchanged, a pre-split `conversations.json` re-encodes byte for byte, its audio keys are preserved rather than deleted, and the device's settings are seeded from the newest conversation on first launch so nothing visibly changes. The **UI did not split** — `SettingsSheet` still edits one draft behind one Apply and `AppModel.apply` routes each half to its file, so the controls and their order are identical. What the owner still has to confirm is the SCOPE: mic mode, barge-in, engine, voice, locale, timings, AEC and cues now apply to every conversation, not only the selected one.

3. **Unsent speech on conversation switch.** Today it becomes an `[unsent speech: …]` notice in the old conversation (`AppModel.swift:624–635`). With the assembler client-local and conversations server-side, the natural rule is "an utterance belongs to the conversation selected when it was captured", so the client tags its assembler buffer with the `ConversationID` it started under and sends there even after a switch. Decide: send to origin, discard, or notice.

4. **Approval timeout.** The vault names deny-as-safe-default but leaves it open. `ApprovalRequest.expiresAt` and `DecisionVia.timeout` are in the types; `ApprovalPolicy.timeout` defaults to `nil` (today's behaviour). Recommend a long bound (e.g. 15 min) once multi-device lands, since a parked approval also holds the harness process.

5. **Replay ring sizing versus delta volume.** ~100 deltas/s during a reply means a 10-minute ring of raw deltas is large. Mitigation: the server coalesces consecutive `replyDelta`s for the same exchange when appending to the ring (not on the live path), or stores the ring as "transcript diff since seq" rather than raw events. Decide after measuring.

6. **Server-side continuation trust.** The server withdraws an exchange on `interrupt(.continuation)` without being able to verify "nothing was heard"; a misbehaving client could erase replies. Acceptable for a personal server over Tailscale; note it in the trust-boundary view.

7. **The rescue path's future.** `drainLatest` and the `EventLoopWaker` exist because MainActor jobs starve under macOS; nothing here fixes that. Keep both until the OS does; do not let the refactor become the occasion to remove them.

8. **`Mutex`/`Atomic` availability.** `Synchronization` is macOS 15+; the package is macOS 26, fine. iOS client targets must be iOS 18+.

9. **Swift 6 strictness on AVFoundation and FoundationModels types.** `AVAudioConverter`, `AVAudioPCMBuffer`, `NSSound`, `LanguageModelSession` are not Sendable. Budgeted unchecked sites: one in NatterAudio (tap capture), one in NatterCues (NSSound box), one in NatterAgent (Process/Pipe session), `ApprovalNarrator` already an actor. Anything beyond that is a smell to review.

10. **Harness relaunch on reconfigure.** Changing model/capability today rebuilds the whole engine; here it relaunches the harness with `--resume`. Claude CLI keys sessions to cwd (`AppModel.swift:729–749`); workspace changes cannot resume. The reducer must treat `workspaceDirectory` change as "new session id" and say so in a notice.

11. **Persistence format change.** Per-conversation files plus an index replace `conversations.json`; a one-time migration is needed and the five independent writers under `~/Library/Application Support/SpeechChat/` collapse to NatterPersistence. Keep reading the legacy file until one release after migration.

12. **Verify scripts during migration.** They grep prose from a text log and drive `speechtest chat` through stdin. The `LegacyLineFormatter` keeps them green while code moves; the `natter chat` command must keep the same stdin grammar (blank line quits, whitespace line is Space, `y/a/n`, `b`) and the same `[approval]`/`claude:` stdout lines (`Chat.swift:138–209`, `276–291`). Converting the scripts to JSONL (`jq`) is a separate, later step.

---

## Suggested staging (sketch; each stage keeps `verify-*.sh` green)

0. Add all `Natter*` targets and test targets to `Package.swift`, empty or protocol-only; `SpeechChatCore` untouched. Compiles.
1. NatterSupport: `Mutex` primitives, `NatterClock`/`TickSource`, `EventRecorder` + `LegacyLineFormatter`. `ChatEngine.log(...)` call sites become typed `record(...)` through `MultiRecorder`. Scripts unchanged.
2. NatterProtocol: all wire types, `InProcessLink`, codec round-trip tests. Nothing uses it yet.
3. NatterAgent: move `ClaudeStream` → `ClaudeCLIHarness`; `ChatEngine` consumes `HarnessEvent` through a shim; interrupt-ack accounting moves into the adapter.
4. NatterApprovals: move `ToolPermission`/`ApprovalNarrator`; `verify-narration.sh` via `natter narrate`.
5. Client leaves as pure structs called from `ChatEngine.handle`: NatterCues (`verify-thinking.sh`), NatterVoiceGate, NatterUtterance. Behaviour byte-identical; unit tests land.
6. NatterAudio and NatterSpeech extraction; `ChatEngine` shrinks to the coordinator.
7. NatterConversation + NatterServer built from the server-side `handle` cases, with `FakeHarness` tests; then the cut-over: `ChatEngine` becomes `VoiceClient` talking through `InProcessLink`, `UISnapshot` → `ClientViewState`, `AppModel` loses the lifecycle chain.
8. NatterPersistence migration; delete `ChatStore`, `ConversationConfigSnapshot`, `EngineFinalState`, `carriedSpeech`.
9. Rename executables (`SpeechChatApp` → `NatterApp`, `speechtest` → `natter`), delete `SpeechChatCore`, drop `.v5`.

### Critical Files for Implementation

- `/Users/hevi/Projects/claude_code/natter_refactor/natter/Sources/SpeechChatCore/ChatEngine.swift` — the source of every responsibility in section C; `handle(_:)` at 1577–2278 is cut along the client/server seam described there.
- `/Users/hevi/Projects/claude_code/natter_refactor/natter/Sources/SpeechChatCore/ClaudeStream.swift` — becomes `ClaudeCLIHarness` behind `AgentHarness`; the compiled-in system prompt at lines 3–18 moves to `SystemPrompt`.
- `/Users/hevi/Projects/claude_code/natter_refactor/natter/Sources/SpeechChatCore/ToolPermission.swift` — `ApprovalPhrasing` and `ApprovalVoiceAnswer`; the risk-clause logic at 190–261 must move verbatim and stay server-side.
- `/Users/hevi/Projects/claude_code/natter_refactor/natter/Sources/SpeechChatCore/UIBridge.swift` — `TranscriptLog` moves to the server, `UISnapshot`/`EngineViewModel` become `ClientViewState`/`ConversationViewModel` with the same apply rules and rescue path.
- `/Users/hevi/Projects/claude_code/natter_refactor/natter/Sources/SpeechChatApp/AppModel.swift` — the lifecycle chain (61–113, 347–419, 536–618) is what the server-owned conversation deletes; `decide` at 426–429 is the persistence bug the server-side resolve path fixes. *(Since PR 7.1, 2026-09-13, the chain lives in `Sources/NatterClient/EngineLifecycleCoordinator.swift`; the line numbers here are the pre-7.1 file.)*
- `/Users/hevi/Projects/claude_code/natter_refactor/natter/Package.swift` — the module graph in A.2 is enforced here first (stage 0).
