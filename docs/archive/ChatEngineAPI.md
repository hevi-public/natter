# ChatEngine API contract

> **Archived 2026-09-13 (PR 8.4): historical, superseded, not maintained
> further.** Kept for its reasoning and the investigation detail its
> successors intentionally do not carry (CONVENTIONS.md §2 — "comments in
> code" is the weakest of the three sources, and an archived design doc sits
> below even that). Behaviour claims below are dated to when the doc was
> live and have not been re-verified; treat every "today" in this file as
> "as of the date given", never as current.
>
> Successors: the target layout it described is
> `architecture/modules.json` + each `Sources/Natter*/README.md`'s "public
> surface" and "must never depend on" sections; the "Behavioral rules" this
> doc numbered are, where a test now exists to prove them, invariant cards
> under `docs/invariants/` (see `docs/invariants/INDEX.md` for which have
> landed and which have not yet); the config defaults table is superseded in
> spirit by `Tests/Fixtures/config-defaults.json`-style fixture assertions
> where they exist, though the generated `docs/generated/constants.md` the
> verification design proposes (§4.4) has not been built. The rename note
> immediately below is original to this file (PR 8.1) and is left as it was.

> **Renamed out from under this document on 2026-09-13 (PR 8.1).** `ChatEngine` is
> `NatterComposition.VoiceSession` and the `SpeechChatCore` target no longer exists;
> `UISnapshot`/`EngineViewModel` are `NatterClient.ClientViewState`/
> `ConversationViewModel`. The public surface described below is otherwise unchanged
> apart from the deprecated `make` forwarder, which PR 6.4 replaced with
> `InProcessComposition.make` and 8.1 deleted. Read every `ChatEngine` below as
> `VoiceSession` and every `SpeechChatCore` as "whichever module declares it"
> (`architecture/modules.json` is the map). Plan §3 PR 8.4 converts this document
> into invariant cards and archives it; it is left as written until then rather than
> half-rewritten, because a contract document half-way through a rename is worse than
> one with a dated correction on top.

`SpeechChatCore` exposes the voice-conversation pipeline as one actor, mirrored
onto the MainActor for display, so the CLI and the SwiftUI app share identical
behavior. This document is the agreed contract — both the core implementation
and the app UI are built against it. Do not change the public surface without
updating this file.

Split into two halves in PR 7.4b (ADR 0011; verified against `ChatEngine.swift`
and `NatterProtocol/ConversationConfig.swift`, 2026-09-13). The flat accessors are
computed forwards onto whichever half owns each field, so every call site below
still reads `config.micMode`; what changed is where each field is PERSISTED — the
conversation half with the conversation, the device half once per machine in
`preferences.json`.

```swift
public struct ChatConfig: Sendable, Equatable {
    public var conversation: ConversationConfig   // NatterProtocol; on the wire
    public var audio: ClientAudioConfig           // NatterClient; never on the wire
    public var resumeSessionID: String? = nil     // seed only — resume an existing session
    public var alwaysAllowedTools: Set<String>    // seed only (see the approval flow below)
    public init(conversation:audio:resumeSessionID:alwaysAllowedTools:)  // all defaulted

    // the flat surface, forwarded onto one half or the other
    public var ttsEngine: TTSEngine               // .kokoro | .qwen | .apple
    public var ttsVoice: String?                  // engine-specific voice name
    public var localeID: String?                  // STT locale, nil = current
    public var micMode: MicMode                   // who decides the user's turn is over
    public var pauseSeconds: Double               // silence that ends an utterance (1.4)
    public var newThoughtSeconds: Double          // continuation window after a send (4.0)
    public var echoCancellation: Bool             // voice processing on the input node
    public var bargeIn: BargeInMode               // may the MIC interrupt the assistant
                                                  // (seed only — the engine owns it live)
    public var auditoryCues: Bool                 // soft sounds for the conversation states
    public var model: String?                     // alias (opus|sonnet|haiku|fable) or exact id,
                                                  // nil = the caller's default
    public var workspaceDirectory: String?        // pins the claude subprocess cwd
    public var capability: CapabilityLevel
    public var privateFolders: [String]           // never-readable paths (defaults provided)
    public var promptOverrides: PromptOverrides?  // #52/#53 placeholder; always nil today

    /// "Has a setting the user can edit changed?" — the two halves, ignoring the
    /// two seed-only fields. What decides whether an Apply rebuilds the engine.
    public func sameSettings(as other: ChatConfig) -> Bool
}

public enum CapabilityLevel: String, Sendable, Codable, CaseIterable, Identifiable {
    case readOnly = "read-only"   // nothing pre-granted: every ask reaches the user
    case editWorkspace = "edit"   // --permission-mode acceptEdits (workspace-scoped edits)
    case fullAgent = "full"       // + Bash under macOS Seatbelt sandbox
                                  //   (--settings sandbox.enabled, allowUnsandboxedCommands:false)
}
// At EVERY level, a tool that is not pre-granted raises an approval prompt
// rather than being auto-denied. Private-folder deny rules still short-circuit
// to refusal with no prompt.

/// One parked tool-permission request. The claude subprocess blocks its turn
/// until it is answered, so a pending ask means "waiting for you", never
/// "stuck". See Sources/SpeechChatCore/ToolPermission.swift.
public struct PermissionAsk: Identifiable, Sendable, Equatable {
    public let requestID: String     // echoed back in the control response
    public let toolName: String      // e.g. "Bash", "mcp__github__get_me" — the rule key
    public let displayName: String
    public let inputSummary: String  // one line for the eye: what the tool wants to do
    public let rawArgument: String   // for the ear: the command/path/URL, unprettified
    public let rawArgumentIsStructured: Bool  // true = it is the argument object as JSON
    public let askedAt: Date
    public var friendlyName: String { get }
    public var isMCP: Bool { get }
    /// "The agent wants to run force push to main. Allow it?" — a verb chosen
    /// from the tool name and an object naming what it is pointed at, plus
    /// any risk the object failed to mention (", as root").
    public var spokenAnnouncement: String { get }
    /// The same line with the narrator's paraphrase of `rawArgument` as the
    /// object; nil object = the deterministic one. The narrator never supplies
    /// the verb. See Sources/SpeechChatCore/ApprovalNarrator.swift.
    public func spokenAnnouncement(object: String?) -> String
    public var spokenLeadIn: String { get }
    public var spokenObjectFallback: String { get }
    /// The deterministic anchor spoken ahead of any paraphrase, because a
    /// paraphrase summarises text the gated agent wrote: program and operand
    /// for a command ("rm Projects"), basename for a file tool, host for a
    /// fetch. Nil when the argument holds nothing unspoofable to name.
    public var spokenAnchor: String? { get }
    /// The binary a shell command runs — the head of `spokenAnchor`.
    public var commandProgram: String? { get }
}

public enum PermissionDecision: String, Sendable, Codable {
    case allowOnce, allowAlways, deny
}

/// Short spoken/typed answers. `parse` returns nil for anything that is not
/// an unambiguous answer, so a pending prompt never swallows a real sentence.
public enum PermissionVoiceAnswer: Sendable, Equatable {
    case yes, always, no
    public static func parse(_ text: String) -> PermissionVoiceAnswer?
}

/// Why the app is speaking — this picks the voice, so the user can tell
/// "Claude answered" from "the app needs something from me" before parsing a
/// word. Add a case when the app gains another thing to say for itself; the
/// synthesis path needs no changes.
public enum SpeechType: String, Sendable, CaseIterable, Codable {
    case reply          // Claude's words, in ChatConfig.ttsVoice
    case announcement   // the app as itself (currently: an approval request)

    /// Voice id for this type, or nil for the engine default. Announcements
    /// skip any candidate equal to `conversationVoice`, so a user who already
    /// picked the alternate still hears a contrast.
    public func voice(engine: String, conversationVoice: String?) -> String?
}

/// The two turn-taking axes, each owning its own policy so the engine asks
/// the mode a question instead of pattern-matching config fields inline.
/// They stay separate on purpose: MicMode governs the USER's turn, BargeInMode
/// the ASSISTANT's, and collapsing them yields a six-case product.
public enum MicMode: String, Sendable, Codable, CaseIterable, Identifiable {
    case open, pushToTalk = "ptt", toggle

    var isGated: Bool                          // user opens the mic themselves
    var isHoldToTalk: Bool                     // key-UP sends
    func endpoints(micArmed: Bool) -> Bool     // does silence decide the send now?
}

/// Whether the MICROPHONE may end the assistant's turn. Explicit gestures —
/// Interrupt, typing, the talk key / stem — cut in at EVERY level; this
/// governs only what the mic may do on its own.
public enum BargeInMode: String, Sendable, Codable, CaseIterable, Identifiable {
    case full = "full"          // energy (~350ms) + transcript backstop. Default.
    case speechOnly = "speech"  // words only; room noise can no longer trip it
    case off = "off"            // nothing from the mic; mic paused during playback

    var allowsSpeechInterrupt: Bool    // barge-in AND continuation repair
    var allowsEnergyInterrupt: Bool    // the fast VAD path (was `energyBargeIn`)
    var pausesMicWhileSpeaking: Bool   // gate held shut while reply audio plays
}

public enum ChatStatus: Sendable, Equatable {
    case idle          // engine not started or stopped
    case starting      // permissions, model warmup, claude launch
    case listening     // waiting for / accumulating user speech
    case thinking      // utterance sent, reply not yet audible
    case speaking      // reply audio playing
    case failed(String)
}

public struct ChatTurn: Identifiable, Sendable, Equatable, Codable {
    public enum Role: String, Sendable, Codable { case user, assistant, notice }
    public let id: UUID
    public let role: Role
    public var text: String       // assistant turns grow as deltas stream in
    public var isComplete: Bool
    public init(id: UUID, role: Role, text: String, isComplete: Bool)
}

// Since the actor refactor (2026-08-26): the engine owns no observable
// surface. It runs its event loop on the cooperative pool and pushes
// immutable snapshots to a MainActor mirror, so a starved MainActor can
// never stall the conversation. UI observes EngineViewModel, never the
// engine. See docs/ACTOR-REFACTOR-PLAN.md and DEBUGGING-HANDOFF round 12.
public actor ChatEngine {

    /// UI frames: `.bufferingNewest(1)`, so a busy MainActor always applies
    /// the FRESHEST state instead of replaying a backlog. Created in init,
    /// ended only by the engine's deinit.
    public nonisolated let snapshots: AsyncStream<UISnapshot>

    /// `restoredTranscript` pre-populates the transcript for display; it is
    /// not re-sent to claude (a resumed session already has the history).
    /// `restoredPendingSpeech` carries unsent words across an engine swap.
    public init(config: ChatConfig,
                restoredTranscript: [ChatTurn] = [],
                restoredPendingSpeech: String? = nil)

    /// The ONLY sanctioned construction path — builds a correctly seeded
    /// (engine, viewModel) pair and attaches the snapshot pump.
    ///
    /// Since PR 6.4 (2026-09-13) this lives in `InProcessComposition.make(...)`,
    /// because what is composed is a `SessionServer`, a `VoiceClient` and the link
    /// between them; `ChatEngine.make` is a deprecated forwarder for one release.
    @MainActor
    public static func make(config: ChatConfig,
                            restoredTranscript: [ChatTurn] = [],
                            restoredPendingSpeech: String? = nil)
        -> (engine: ChatEngine, viewModel: ConversationViewModel)

    /// Requests mic permission, starts STT/TTS/claude, begins listening.
    /// Returning means "pipeline ready, or status == .failed".
    public func start() async

    /// Commits to running synchronously, then starts the pipeline in an
    /// engine-owned task. For callers that must not block on the unbounded
    /// parts of startup (mic-permission dialog, STT model download).
    public func beginStart()

    /// Tears everything down; safe to call more than once. Returns the
    /// authoritative final state — engine swaps and quit MUST use this
    /// rather than the (deliberately stale) mirror. Since PR 6.3 its `transcript`
    /// is the client's view of the conversation and its `claudeSessionID` the
    /// server's; see `ChatEngine.stop()` for why the two come from different halves.
    @discardableResult
    public func stop() -> EngineFinalState

    /// Actor-isolated. Composed rather than stored since PR 6.3: this client's
    /// lifecycle phase + whether it is speaking + the conversation's phase off the
    /// wire (`NatterClient.ClientStatus`). Same values in the same situations.
    public var status: ChatStatus

    // Control surface — synchronous, callable from any thread or actor.
    // These only yield into the event stream; they never touch the actor,
    // so they are delivered promptly even while it is busy.
    public nonisolated func sendNow()
    public nonisolated func interrupt()
    public nonisolated func micPress()
    public nonisolated func micRelease()
    public nonisolated func micToggle()
    public nonisolated func sendText(_ text: String)
    public nonisolated func decidePermission(requestID: String, _ decision: PermissionDecision)
    public nonisolated func noteExternal(_ line: String)
}

/// The MainActor mirror everything else observes. Applies at most one
/// snapshot per drain, and assigns each @Published property only when it
/// actually changed, so idle costs zero SwiftUI updates.
@MainActor
public final class EngineViewModel: ObservableObject {
    @Published public private(set) var status: ChatStatus
    @Published public private(set) var transcript: [ChatTurn]
    @Published public private(set) var partialText: String   // display-only
    @Published public private(set) var micOpen: Bool
    @Published public private(set) var claudeSessionID: String?
    @Published public private(set) var pendingApprovals: [PermissionAsk]
    /// Display/debug only — stale by design under coalescing. For swap
    /// correctness use `EngineFinalState.pendingSpeechText` from `stop()`.
    @Published public private(set) var pendingSpeechText: String?
}
```

Isolation rules that callers must respect:

- **Never** read engine state to make a decision — read `EngineFinalState`
  returned by `stop()`. The mirror is allowed to lag one MainActor drain.
- The mic gate (`micGate`, an audio-thread lock) is the ground truth for
  whether audio is being captured; `micOpen` in the mirror is only a label.
- Earcons play from the actor on purpose. Do not hop them to the MainActor:
  the "I heard you" cue must still sound when the MainActor is starved,
  which is the whole reason the engine left it.

## Behavioral rules the implementation must keep (ported from the CLI)

1. **Voice processing gives a multichannel input format** — extract channel 0
   to mono before converting to the analyzer format, or speech becomes silence.
2. **Only finalized STT text is ever sent.** Volatile text goes to
   `partialText` only; sending it duplicates words when a continuation merges.
3. **Eager send + continuation:** send after `pauseSeconds` of idle. If the
   user resumes while the reply is < 2 sentences old and younger than
   `newThoughtSeconds`, cancel (claude interrupt + epoch bump), restore the
   sent utterance into the accumulator, and merge — the cancelled turn must
   not appear in `transcript`. Turns are appended only when the reply starts
   (first delta), mirroring the CLI's deferred header.
4. **Barge-in:** transcript text ≥ 4 chars or ~350ms of mic energy above 6×
   noise floor while `speaking` (energy path only when `echoCancellation`).
   Past the continuation window it interrupts; within it, it continues.
   Both paths are governed by `BargeInMode`, which the app may change LIVE via
   `setBargeIn(_:)` — the one setting that must not cost an engine swap, since
   it is what the user reaches for when the room turns noisy (issue #18):
   - `.speechOnly` drops the energy path only.
   - `.off` means nothing the mic hears may interrupt, continue, or even
     accumulate while `speaking || inTurn`: the transcript is dropped with a
     rate-limited `barge-in off: mic ignored` line. Words kept there would
     surface as a spurious follow-up turn the moment the reply ended.
     Explicit gestures (`manualInterrupt`, `userText`, `micPress`) still
     interrupt, and a parked permission ask still owns the next "yes"/"no",
     because that interception sits ABOVE this branch.
5. **Epoch invalidation:** bumping the epoch drops queued sentences and wavs;
   the play worker polls the epoch every 100ms rather than trusting
   completion callbacks. `AVAudioPlayerNode.scheduleFile` must be called with
   `completionHandler: nil` explicitly (the async overload traps otherwise).
6. **claude stream-json:** persistent `claude -p --input-format stream-json
   --output-format stream-json --include-partial-messages --verbose` process
   (append `--resume <id>` when ChatConfig.resumeSessionID is set — verified
   to keep context and the same session id);
   text deltas feed sentence-chunked TTS (flush on content_block_stop and at
   result); `control_request` subtype `interrupt` on cancel; tool_use block
   starts surface as a `notice` turn "[<tool name>…]".
7. **TTS worker:** persistent `Resources/tts_worker.py` process (JSON lines,
   one request in flight). Locate `.venv/bin/python` and `Resources/` by
   walking up from the binary and CWD. The "apple" engine uses
   AVSpeechSynthesizer rendering to file instead. Every utterance is queued
   through `speak(_:as:epoch:)` carrying a `SpeechType`, which resolves the
   voice — the ONLY place `turnSentenceCount` is incremented, so the
   end-of-speech cue's accounting cannot drift from what was queued. The
   announcement voice is resolved once per engine and logged (`say
   announcement voice=…`), because the Apple path scans installed system
   voices and this runs on the latency-critical actor.
8. **No AEC fallback:** when `echoCancellation` is false, ignore mic input
   while speaking and for 2s after playback ends.
8b. **Mic gate has TWO owners.** `micArmed` (the user's mic mode) and the
   barge-in-off playback mute both close it, and `refreshMicGate()` is the only
   writer — writing `micGate` directly drops whichever reason the writer
   forgot. With `.off`, the gate shuts at `spokenStart` and reopens
   `speechMuteTailSeconds` (0.4s) after the last `spokenEnd`, expired by the
   tick loop. The tail is load-bearing: `speaking` flaps per SENTENCE, so
   without it the gate flicks open in every inter-sentence gap. It is also why
   the mute cannot get stuck — it decays even if a sentence fails to
   synthesize and never reports an end.
9. **Tool-permission approvals.** The claude subprocess runs with
   `--permission-prompt-tool stdio`, so a tool it may not use yet arrives as a
   `can_use_tool` control request instead of being auto-denied, and its turn
   PARKS until answered (verified: a 20s hold then allow still ran the tool in
   the same turn). Asks queue in `pendingApprovals`; the first is announced
   aloud and cued with `Earcons.approval(.requested)`. Rules:
   - A tool in `alwaysAllowed` (seeded from `alwaysAllowedTools`, grown by
     `.allowAlways`) is answered immediately and recorded as a notice turn —
     an automatic approval is never invisible.
   - The announcement is spoken as `SpeechType.announcement`, i.e. in a
     DIFFERENT voice from the reply (kokoro `bf_emma`, qwen `ryan`, apple's
     best male voice). The app asking for something must not sound like
     Claude answering.
   - The voice answer is intercepted in the `.transcript` handler ABOVE the
     backchannel guard ("yes"/"ok"/"sure" are on that list) and ABOVE the
     barge-in branch (whose `count >= 4` gate discards "yes"). Only a short,
     unambiguous utterance counts.
   - While an ask is pending, a transcript that is a fragment of the
     announcement we just spoke is DROPPED — it must neither answer the
     prompt (the app approving itself) nor barge in and deny it. Observed in
     a headless probe: the announcement comes back as a FINAL ~5s later.
   - Barge-in, continuation repair, and teardown all deny everything parked
     BEFORE interrupting or killing the process, so the subprocess is never
     left waiting and a resumed session has no dangling `tool_use`.
   - Denial is a normal outcome: the model gets the message as a tool result
     and continues; the turn still ends with `is_error = false`.
   - **The approval loop is audible end to end**, because silence at any of
     its three points is ambiguous eyes-free (waiting? registered? which
     way?). `.approval(.requested)` on arrival; `.approval(.waiting)` softly
     1.5s after the announcement stops and every 2.5s after that while parked; `.approval(.granted)` / `.approval(.denied)` at
     the top of `resolve`, BEFORE the `respond()` round trip, so the
     confirmation follows the user's "yes" closely enough to read as an
     answer to it. All three answer paths (voice, typed, card) funnel through
     `resolve`, so there is exactly one place that cue lives.
   - The hold cue rides the 0.25s tick and sits ABOVE its
     `guard !speaking, !inTurn` — a parked ask holds the turn open, so
     nothing past that guard runs while the user is being waited on. It is
     rescheduled to `approvalHoldCueLeadIn` on every `spokenEnd` (`speaking`
     flaps per SENTENCE, so `!speaking` alone would drop a tick into an
     inter-sentence gap of the announcement; queued sentences are ~10ms
     apart, so the lead-in clears them). The lead-in is shorter than the
     interval on purpose: a full interval of silence after the question
     reads as nothing-is-happening rather than you-are-being-waited-on and bounded by `approvalHoldCueWindow` (2 min): NSSound
     bypasses the audio graph, so AEC does NOT cancel it and the recognizer
     hears every tick. That bound is a DURATION, not a tick count, so
     retuning `approvalHoldCueInterval` changes only the rhythm and not how
     long the app waits on the user. `rearmApprovalHoldCue()` is its single
     writer, the same rule `refreshMicGate()` follows.
   - Since PR 1.3 both cue schedules are pure state machines in `NatterCues`
     (`ApprovalHoldCueScheduler`, `ThinkingCueScheduler`) over `CueTimings`,
     which holds the twelve durations named here; the engine reads the facts
     each tick and applies the returned `CueAction`s in `apply(_:)`. The
     behaviour and every recorder line are unchanged — see
     `Tests/NatterCuesTests`. (Verified against source 2026-09-12.)
   - Two deliberate silences. An `alwaysAllowed` auto-approval gets NO cue —
     nothing was ever parked, so there is no waiting state to resolve, and
     the notice turn already records it. `denyPendingApprovals` cues once for
     the batch and only when `note != nil`: an interruption that also refused
     a tool must not be silent, but teardown has no one left to tell.

## Target layout

- `Sources/SpeechChatCore/` — ChatEngine.swift plus TTSWorker,
  LocalTTS, ToolPermission(+Store), STT/TTS helpers moved from the CLI target (types made public as
  needed by the contract; helpers stay internal where possible).
  The claude subprocess left in PR 2.2: it is `NatterAgent/ClaudeCLIHarness.swift`
  behind `AgentHarness`, and the engine holds it as `harness` (2026-09-13).
- `Sources/speechtest/` — CLI: Main/Commands/voices/speak/transcribe/listen
  unchanged in behavior; `chat` renders ChatEngine state in the terminal
  (same output style as today: you:/claude: lines, \r partial line, raw-mode
  Space/Return keys).
- `Sources/SpeechChatApp/` — SwiftUI macOS app: transcript view, live partial,
  status indicator, Space shortcut, interrupt button, text input, settings
  (engine/voice/pause/AEC/VAD). Calls `NSApp.setActivationPolicy(.regular)`
  and activates on launch so the SwiftPM executable fronts a real window.
