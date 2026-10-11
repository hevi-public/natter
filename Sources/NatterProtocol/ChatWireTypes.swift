import Foundation

// MARK: - wire-level chat types (plan §3 PR 2.1)
//
// Moved verbatim from ChatEngine.swift (top of file, at commit 20a26be),
// doc comments included. `SpeechChatCore` re-exported each of these as a
// `public typealias` until PR 8.1 deleted that target; every call site names this
// module now.
// `CapabilityLevel` and `ChatStatus` gained `Codable` here (they were not
// Codable in SpeechChatCore) to match NatterProtocol's module-wide
// invariant — every wire value type is `Codable & Sendable`; `ChatStatus`'s
// `String` associated values stay untyped for now (typed payloads are a
// later phase, per the plan).

/// Who decides when the user's turn ends.
public enum MicMode: String, Sendable, Codable, CaseIterable, Identifiable {
    /// Always listening; silence endpointing decides when to send.
    case open = "open"
    /// Mic is live only while held (micPress…micRelease); release sends.
    /// Nothing is heard un-pressed — no false barge-ins, no endpoint guessing.
    case pushToTalk = "ptt"
    /// A press arms the mic, the next press closes it and sends. Same
    /// semantics as an AirPods stem press (which cannot report "held").
    case toggle = "toggle"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .open: return "Open mic"
        case .pushToTalk: return "Push to talk"
        case .toggle: return "Toggle"
        }
    }

    /// The user gates the mic themselves: it starts shut and nothing is heard
    /// until they open it. The distinction almost every call site wants.
    public var isGated: Bool { self != .open }

    /// Held to talk, released to send — the only mode with a key-UP gesture,
    /// and so the only one where a release means "send".
    public var isHoldToTalk: Bool { self == .pushToTalk }

    /// Does silence endpointing decide the send right now?
    ///
    /// Toggle means "control when it listens", not "hold the turn open
    /// forever": once unmuted it endpoints exactly like open mic (field
    /// report — they expected the end of talk to be recognized).
    /// Push-to-talk keeps the user in charge of the boundary.
    public func endpoints(micArmed: Bool) -> Bool {
        switch self {
        case .open: return true
        case .toggle: return micArmed
        case .pushToTalk: return false
        }
    }
}

/// Whether the MICROPHONE may end the assistant's turn.
///
/// One ordered scale rather than two booleans: the fast energy path only ever
/// meant anything while barge-in was allowed at all, so it was a sub-switch of
/// a switch. Explicit gestures — the Interrupt control, typing, the talk key /
/// stem — cut in at EVERY level; this governs only what the mic is allowed to
/// do on its own.
public enum BargeInMode: String, Sendable, Codable, CaseIterable, Identifiable {
    /// ~350ms of mic energy above the noise floor interrupts, with recognized
    /// text as the backstop. The default.
    case full = "full"
    /// Transcript only. Room noise at the right level can no longer cut in;
    /// recognized words still do, ~1.5s later (recognition lags the audio).
    case speechOnly = "speech"
    /// Nothing the mic hears interrupts, and the mic is paused outright while
    /// reply audio plays — so the assistant's own voice never reaches the
    /// recognizer either. The manual escape hatch for a noisy room.
    case off = "off"

    public var id: String { rawValue }

    /// May recognized speech interrupt — or reclaim, via continuation repair —
    /// an in-flight reply?
    public var allowsSpeechInterrupt: Bool { self != .off }

    /// May sustained mic energy interrupt, without waiting for text?
    public var allowsEnergyInterrupt: Bool { self == .full }

    /// Is the mic gate held shut while reply audio plays?
    public var pausesMicWhileSpeaking: Bool { self == .off }

    public var displayName: String {
        switch self {
        case .full: return "On"
        case .speechOnly: return "Speech only"
        case .off: return "Off"
        }
    }
}

/// How much the conversation's claude session may do. Enforcement happens in
/// Claude Code's own permission engine via the launch arguments — never by
/// trusting the model.
public enum CapabilityLevel: String, Sendable, Codable, CaseIterable, Identifiable {
    /// Nothing is pre-granted: every permission-needing tool call (edits,
    /// shell, web) is routed to the user as an approval prompt over
    /// `--permission-prompt-tool stdio` (`ClaudeCLIHarness.restrictionArguments`)
    /// instead of the `claude -p` default of auto-denying it. Displayed as
    /// "Ask for everything" (`displayName`), which names that behaviour; the
    /// raw value stays `"read-only"` because it is persisted in saved
    /// conversations and passed as `--capability read-only` — renamed
    /// 2026-09-24, natter#166 (the level's behaviour did not change, only
    /// what it is called).
    case readOnly = "read-only"
    /// File edits inside the workspace are auto-approved; shell still denied.
    case editWorkspace = "edit"
    /// Edits plus shell commands, sandboxed at the OS level where supported.
    case fullAgent = "full"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .readOnly: return "Ask for everything"
        case .editWorkspace: return "Edit workspace"
        case .fullAgent: return "Full agent"
        }
    }
}

/// One-time local-voice setup, with its progress (plan §3 PR 7.5). Replaces
/// the bare `String` `ChatStatus.installing` used to carry — the display text
/// is unchanged (`message`), `stage` is new structure for a consumer that
/// wants to tell "just started" from "under way" without parsing prose.
public struct InstallProgress: Sendable, Equatable, Codable {
    public enum Stage: String, Sendable, Codable, CaseIterable {
        /// The venv did not exist yet; provisioning is starting from scratch.
        case starting
        /// One line of ongoing pip/uv output.
        case step
    }
    public let stage: Stage
    public let message: String

    public init(stage: Stage, message: String) {
        self.stage = stage
        self.message = message
    }
}

/// Why the engine cannot continue (plan §3 PR 7.5). Replaces the bare
/// `String` `ChatStatus.failed` used to carry. `message` is exactly what
/// `.failed(String)` used to hold — the CLI and ChatView show the same text
/// as before — and `kind` is enumerated from the actual `failAndStop` call
/// sites and the stages of `ChatEngine.startPipeline`, not invented: every
/// throw site in the pipeline maps onto exactly one of these (see
/// `ChatEngine.staged(_:_:)`).
public struct EngineFailure: Sendable, Equatable, Codable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        /// Microphone permission/authorization, the audio graph (`AudioBackend`),
        /// or a live device restart mid-session.
        case audio
        /// The speech recognizer (`SpeechSource`) — model load, format
        /// negotiation, or the transcription stream ending unexpectedly.
        case stt
        /// The claude subprocess started and then exited or was killed.
        case harnessDied = "harness_died"
        /// The speech synthesizer (`Synthesizer`) — process launch or model load.
        case tts
        /// The local-voice venv provisioning step (`LocalVoiceProvisioner`).
        case venv
        /// The configured workspace directory does not exist, or TCC denies
        /// reading it (`ClaudeCLIHarness.init`).
        case workspaceUnreadable = "workspace_unreadable"
        /// Anything that reaches `runStartPipeline`'s catch-all without a more
        /// specific stage — kept so a future pipeline step is a display
        /// oddity, not a compile error or a crash.
        case other
    }
    public let kind: Kind
    public let message: String

    public init(kind: Kind, message: String) {
        self.kind = kind
        self.message = message
    }
}

public enum ChatStatus: Sendable, Equatable, Codable {
    case idle          // engine not started or stopped
    case starting      // permissions, model warmup, claude launch
    case installing(InstallProgress)  // one-time local-voice setup, with its progress
    case listening     // waiting for / accumulating user speech
    case thinking      // utterance sent, reply not yet audible
    case speaking      // reply audio playing
    case failed(EngineFailure)

    /// Is there a session to stop? Three views asked this by switching over every
    /// case, identically, and each copy had to be kept in step with a new case by
    /// hand (PR 7.2). Matched case by case rather than `!= .idle` so a `.failed`
    /// engine — which has nothing left to stop — is not described as running, and
    /// exhaustively rather than with a `default` so a new case is a compile error
    /// here instead of a silently-wrong answer at four call sites.
    ///
    /// It is a view-level predicate and reads the MainActor mirror, so it lags one
    /// drain around start/stop boundaries (accepted delta E.2.1/E.2.2). `micGate`
    /// remains the audio-thread ground truth; nothing here gates audio.
    public var isRunning: Bool {
        switch self {
        case .starting, .installing, .listening, .thinking, .speaking: return true
        case .idle, .failed: return false
        }
    }

    /// Is there something in flight for barge-in to cancel? Deliberately NOT
    /// `isRunning`: a `.listening` engine is running with nothing to interrupt, and
    /// offering Interrupt there is what made the button read as dead. Kept as its
    /// own predicate for that reason.
    public var canInterrupt: Bool {
        switch self {
        case .thinking, .speaking: return true
        case .idle, .starting, .installing, .listening, .failed: return false
        }
    }
}

/// Where a user's turn came from (natter#243): typed into the text field or the
/// CLI, or said aloud and recognized. Only a user turn has one, and a turn
/// whose origin nobody recorded has none — an assistant or notice row, a
/// conversation saved before this existed, a value this build does not know
/// (see `decodeIfPresent(_:forKey:)` below).
///
/// A turn made of recognized speech plus a typed line is `.typed`, because the
/// client sends it as a typed utterance (`VoiceClient.appendTyped`).
public enum TurnOrigin: String, Sendable, Codable, Equatable, CaseIterable {
    case typed
    case spoken
}

extension KeyedDecodingContainer {
    /// An origin this build does not recognise is "not known", not an error.
    ///
    /// The synthesized decoder for an enum throws on a raw value it has no case
    /// for, and the types that hold a `TurnOrigin?` (`ChatTurn`,
    /// `TranscriptEntry`, `ExchangeAccepted`) are decoded as part of something
    /// larger. A newer build that added a third origin would otherwise make an
    /// older one fail the whole `conversations.json`, which `ChatStore.load()`
    /// answers with an empty list that the next save writes over the file.
    /// Declared as an overload so the synthesized `init(from:)` of every such
    /// type picks it, in this module only. A wrongly typed value (a number)
    /// still throws: that is a corrupt record, not a newer one.
    func decodeIfPresent(_ type: TurnOrigin.Type, forKey key: Key) throws -> TurnOrigin? {
        guard let raw = try decodeIfPresent(String.self, forKey: key) else { return nil }
        return TurnOrigin(rawValue: raw)
    }
}

extension Date {
    /// Whole seconds since 1970, rounded down: the only precision a transcript
    /// row's time is kept at (`ChatTurn.createdAt`).
    ///
    /// The reasoning is in `NatterProtocol/README.md` ("As implemented
    /// 2026-10-09"): `ChatStore` writes `.iso8601`, which drops the fraction,
    /// and the wire's `.secondsSince1970` does not return a `Date()` reading
    /// exactly. A whole second survives both unchanged, and rounding the same
    /// reading on the server and in the client's fold gives the same answer.
    var wholeSecond: Date {
        Date(timeIntervalSince1970: timeIntervalSince1970.rounded(.down))
    }
}

public struct ChatTurn: Identifiable, Sendable, Equatable, Codable {
    public enum Role: String, Sendable, Codable { case user, assistant, notice }
    public let id: UUID
    public let role: Role
    public var text: String       // assistant turns grow as deltas stream in
    public var isComplete: Bool
    /// Where a user turn came from; nil for an assistant or notice turn and for
    /// a turn saved before this was recorded. `let`, like `createdAt`: nothing
    /// that grows or seals a row can change it.
    public let origin: TurnOrigin?
    /// When this turn was first appended, in whole seconds (`Date.wholeSecond`);
    /// nil for a turn saved before this was recorded, which stay nil (nothing
    /// back-fills them). Set once by the one place that appends the row, from the
    /// injected clock; streaming deltas and the seal never touch it.
    public let createdAt: Date?

    public init(
        id: UUID, role: Role, text: String, isComplete: Bool,
        origin: TurnOrigin? = nil, createdAt: Date? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.isComplete = isComplete
        self.origin = origin
        self.createdAt = createdAt?.wholeSecond
    }
}
