# ChatEngine API contract

`SpeechChatCore` exposes the voice-conversation pipeline as one observable
object so the CLI and the SwiftUI app share identical behavior. This document
is the agreed contract — both the core implementation and the app UI are built
against it. Do not change the public surface without updating this file.

```swift
public struct ChatConfig: Sendable {
    public var ttsEngine: String = "kokoro"      // "kokoro" | "qwen" | "apple"
    public var ttsVoice: String? = nil            // engine-specific voice name
    public var localeID: String? = nil            // STT locale, nil = current
    public var pauseSeconds: Double = 0.8         // silence that ends an utterance
    public var newThoughtSeconds: Double = 4.0    // continuation window after a send
    public var echoCancellation: Bool = true      // voice processing on the input node
    public var energyBargeIn: Bool = true         // fast VAD interrupt while speaking
    public var model: String? = nil               // claude model alias (opus|sonnet|haiku), nil = CLI default
    public var resumeSessionID: String? = nil     // resume an existing claude session
    public var workspaceDirectory: String? = nil  // pins the claude subprocess cwd
    public var capability: CapabilityLevel = .readOnly
    public var privateFolders: [String]           // never-readable paths (defaults provided)
    public init()
}

public enum CapabilityLevel: String, Sendable, Codable, CaseIterable, Identifiable {
    case readOnly = "read-only"   // permission-needing tools auto-denied (claude -p default)
    case editWorkspace = "edit"   // --permission-mode acceptEdits (workspace-scoped edits)
    case fullAgent = "full"       // + Bash under macOS Seatbelt sandbox
                                  //   (--settings sandbox.enabled, allowUnsandboxedCommands:false)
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

@MainActor
public final class ChatEngine: ObservableObject {
    @Published public private(set) var status: ChatStatus
    @Published public private(set) var transcript: [ChatTurn]
    @Published public private(set) var partialText: String   // live user speech, display-only

    /// The claude session id backing this conversation — published once the
    /// session's init event arrives (same id when resuming). Persist it and
    /// pass it back via ChatConfig.resumeSessionID to continue a conversation
    /// in a later launch.
    @Published public private(set) var claudeSessionID: String?

    /// `restoredTranscript` pre-populates `transcript` for display; it is not
    /// re-sent to claude (the resumed session already has the history).
    public init(config: ChatConfig, restoredTranscript: [ChatTurn] = [])

    /// Requests mic permission, starts STT/TTS/claude, begins listening.
    public func start() async

    /// Tears everything down; safe to call more than once.
    public func stop()

    /// Space-equivalent: send accumulated speech now (arms if not yet finalized).
    public func sendNow()

    /// Manual barge-in: stop playback and cancel the in-flight reply.
    public func interrupt()

    /// Send a typed message (bypasses STT) — used by the app's text field.
    public func sendText(_ text: String)
}
```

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
   AVSpeechSynthesizer rendering to file instead.
8. **No AEC fallback:** when `echoCancellation` is false, ignore mic input
   while speaking and for 2s after playback ends.

## Target layout

- `Sources/SpeechChatCore/` — ChatEngine.swift plus ClaudeStream, TTSWorker,
  LocalTTS, STT/TTS helpers moved from the CLI target (types made public as
  needed by the contract; helpers stay internal where possible).
- `Sources/speechtest/` — CLI: Main/Commands/voices/speak/transcribe/listen
  unchanged in behavior; `chat` renders ChatEngine state in the terminal
  (same output style as today: you:/claude: lines, \r partial line, raw-mode
  Space/Return keys).
- `Sources/SpeechChatApp/` — SwiftUI macOS app: transcript view, live partial,
  status indicator, Space shortcut, interrupt button, text input, settings
  (engine/voice/pause/AEC/VAD). Calls `NSApp.setActivationPolicy(.regular)`
  and activates on launch so the SwiftPM executable fronts a real window.
