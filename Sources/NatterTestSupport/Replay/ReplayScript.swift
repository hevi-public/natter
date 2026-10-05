import Foundation
import NatterAgent
import NatterProtocol

/// One timed input to the engine, at `t` seconds on the replay clock.
///
/// "Input" means exactly that: something that happens TO the engine. Its
/// decisions (`SEND`, `endpoint fire`, `CALIBRATE`, the cue ladders) are
/// outputs and never appear here — that asymmetry is what makes a golden
/// meaningful, and it is why `LegacyTraceParser` drops the `SEND` lines of the
/// trace it reads rather than replaying them.
///
/// `Codable` so a script can be committed as a fixture and so a capture can be
/// converted into one (plan §2 "Replay goldens", verification design §1.8). The
/// synthesized enum coding is used deliberately: the case name is the
/// discriminator, which reads well enough in a fixture and costs no hand-written
/// coder that could drift from the cases.
public enum ReplayInput: Sendable, Codable, Equatable {
    /// A volatile recognizer result (`stt vol` in the trace).
    case sttPartial(t: Double, text: String)
    /// A finalized recognizer result (`stt FINAL`).
    case sttFinal(t: Double, text: String)
    /// One mic level sample, as the tap's `onLevel` would deliver it. Dropped
    /// by the scripted backend while the mic gate is shut, exactly as the real
    /// tap drops it.
    case micLevel(t: Double, level: Float)
    /// One 0.25 s engine tick. The spine: endpointing, the gated flush, both
    /// cue ladders and the watchdog all run here, so a script that forgets its
    /// ticks gets an engine that never decides anything.
    case tick(t: Double)
    /// Something the agent said.
    case harness(t: Double, event: ReplayHarnessEvent)
    /// Wait until the engine's playback pump has started a sentence (the
    /// `play start` line). A barrier, not a stimulus: it pins where
    /// `.spokenStart` lands relative to the inputs around it, which the engine
    /// decides on its own schedule once a sentence is queued.
    case playbackStarted(t: Double)
    /// Let the sentence currently playing finish (`play end`). The scripted
    /// audio backend's `play` waits for this instead of a duration, so
    /// playback costs no wall time and cannot drift.
    case playbackFinished(t: Double)
    /// Text typed into the app's field (`sendText`). Also how a typed
    /// "yes"/"no" answers a parked approval.
    case userText(t: Double, text: String)
    case control(t: Double, action: ReplayControl)
    /// The UI answering a parked ask (`decidePermission`).
    case decision(t: Double, requestID: String, decision: PermissionDecision)

    /// When this input is delivered, in seconds since the engine started.
    public var t: Double {
        switch self {
        case .sttPartial(let t, _), .sttFinal(let t, _), .micLevel(let t, _),
             .tick(let t), .harness(let t, _), .playbackStarted(let t),
             .playbackFinished(let t), .userText(let t, _), .control(let t, _),
             .decision(let t, _, _):
            return t
        }
    }

    /// The same input moved to another stamp — what the tick grid builder and
    /// the legacy converter need.
    public func at(_ t: Double) -> ReplayInput {
        switch self {
        case .sttPartial(_, let text): return .sttPartial(t: t, text: text)
        case .sttFinal(_, let text): return .sttFinal(t: t, text: text)
        case .micLevel(_, let level): return .micLevel(t: t, level: level)
        case .tick: return .tick(t: t)
        case .harness(_, let event): return .harness(t: t, event: event)
        case .playbackStarted: return .playbackStarted(t: t)
        case .playbackFinished: return .playbackFinished(t: t)
        case .userText(_, let text): return .userText(t: t, text: text)
        case .control(_, let action): return .control(t: t, action: action)
        case .decision(_, let requestID, let decision):
            return .decision(t: t, requestID: requestID, decision: decision)
        }
    }

    /// `.harness` spelled with the engine's own event type at the call site.
    public static func harness(_ t: Double, _ event: HarnessEvent) -> ReplayInput {
        .harness(t: t, event: ReplayHarnessEvent(event))
    }
}

/// The nonisolated control surface of `ChatEngine`, as script cases: the four
/// gestures plus the policy flip. `interrupt` is the Interrupt button,
/// `forceSend` is the space bar.
public enum ReplayControl: Sendable, Codable, Equatable {
    case micPress
    case micRelease
    case micToggle
    case forceSend
    case interrupt
    case setBargeIn(BargeInMode)
}

/// `HarnessEvent` with a `Codable` conformance it cannot have itself.
///
/// A mirror rather than a retroactive conformance on purpose: `HarnessEvent`
/// belongs to NatterAgent and its wire shape is the agent's business, while
/// this one's is a test fixture's — pinning the fixture format here means a
/// case added to the agent vocabulary fails to compile in one obvious place
/// instead of silently changing a committed script's meaning.
public enum ReplayHarnessEvent: Sendable, Codable, Equatable {
    case ready(session: String, model: String?)
    case delta(text: String)
    case blockDone
    case toolUse(name: String, rawArgument: String, rawArgumentIsStructured: Bool)
    case permissionAsk(ReplayPermissionAsk)
    case permissionCancelled(requestID: String)
    case turnDone(isError: Bool, message: String?)
    case died(reason: String)

    public init(_ event: HarnessEvent) {
        switch event {
        case .ready(let session, let model): self = .ready(session: session, model: model)
        case .delta(let text): self = .delta(text: text)
        case .blockDone: self = .blockDone
        case .toolUse(let name, let raw, let structured, _):
            // A script carries no file edits: nothing it replays renders the
            // Changes window, and the fixture format stays as committed.
            self = .toolUse(name: name, rawArgument: raw, rawArgumentIsStructured: structured)
        case .permissionAsk(let ask): self = .permissionAsk(ReplayPermissionAsk(ask))
        case .permissionCancelled(let requestID): self = .permissionCancelled(requestID: requestID)
        case .turnDone(let isError, let message): self = .turnDone(isError: isError, message: message)
        case .died(let reason): self = .died(reason: reason)
        }
    }

    public var event: HarnessEvent {
        switch self {
        case .ready(let session, let model): return .ready(session: session, model: model)
        case .delta(let text): return .delta(text)
        case .blockDone: return .blockDone
        case .toolUse(let name, let raw, let structured):
            return .toolUse(name: name, rawArgument: raw, rawArgumentIsStructured: structured)
        case .permissionAsk(let ask): return .permissionAsk(ask.ask)
        case .permissionCancelled(let requestID): return .permissionCancelled(requestID: requestID)
        case .turnDone(let isError, let message): return .turnDone(isError: isError, message: message)
        case .died(let reason): return .died(reason)
        }
    }
}

/// A `PermissionAsk` whose `askedAt` is fixed, because a script must describe
/// the same session every time it runs. `PermissionAsk`'s own default is
/// `Date()`, which would put a wall-clock stamp in a fixture.
public struct ReplayPermissionAsk: Sendable, Codable, Equatable {
    public var requestID: String
    public var toolName: String
    public var displayName: String
    public var inputSummary: String
    public var rawArgument: String
    public var rawArgumentIsStructured: Bool
    /// Seconds on the replay clock, not a wall-clock date.
    public var askedAt: Double

    public init(
        requestID: String,
        toolName: String,
        displayName: String = "",
        inputSummary: String,
        rawArgument: String = "",
        rawArgumentIsStructured: Bool = false,
        askedAt: Double = 0
    ) {
        self.requestID = requestID
        self.toolName = toolName
        self.displayName = displayName
        self.inputSummary = inputSummary
        self.rawArgument = rawArgument
        self.rawArgumentIsStructured = rawArgumentIsStructured
        self.askedAt = askedAt
    }

    public init(_ ask: PermissionAsk) {
        self.init(
            requestID: ask.requestID,
            toolName: ask.toolName,
            displayName: ask.displayName,
            inputSummary: ask.inputSummary,
            rawArgument: ask.rawArgument,
            rawArgumentIsStructured: ask.rawArgumentIsStructured,
            askedAt: ask.askedAt.timeIntervalSinceReferenceDate
        )
    }

    public var ask: PermissionAsk {
        PermissionAsk(
            requestID: requestID,
            toolName: toolName,
            displayName: displayName,
            inputSummary: inputSummary,
            rawArgument: rawArgument,
            rawArgumentIsStructured: rawArgumentIsStructured,
            askedAt: Date(timeIntervalSinceReferenceDate: askedAt)
        )
    }
}

/// An ordered list of timed inputs, plus the name its golden file is keyed on.
///
/// Inputs are kept sorted by `t` and, within a stamp, in the order they were
/// written: a replay delivers them in exactly this order, so two inputs at the
/// same stamp are a deliberate statement about which comes first.
public struct ReplayScript: Sendable, Codable, Equatable {
    public var name: String
    public var inputs: [ReplayInput]

    public init(name: String, inputs: [ReplayInput]) {
        self.name = name
        // Stable so equal stamps keep their written order — `sorted(by:)` is
        // not stable in the stdlib, hence the index decoration.
        self.inputs = inputs.enumerated()
            .sorted { left, right in
                left.element.t == right.element.t
                    ? left.offset < right.offset
                    : left.element.t < right.element.t
            }
            .map(\.element)
    }

    /// `inputs` with a 0.25 s tick grid merged in over `span`, the way the
    /// engine's own ticker would have produced it. Ticks land BEFORE any other
    /// input sharing their stamp: a tick is the engine waking up on its own,
    /// and the input that arrives "at the same time" arrives after it.
    public static func withTickGrid(
        name: String,
        from start: Double,
        to end: Double,
        interval: Double = 0.25,
        inputs: [ReplayInput]
    ) -> ReplayScript {
        var ticks: [ReplayInput] = []
        // Integer stepping: 0.25 accumulates error over a 200 s trace.
        var step = Int((start / interval).rounded(.up))
        while Double(step) * interval <= end + 1e-9 {
            ticks.append(.tick(t: (Double(step) * interval * 100).rounded() / 100))
            step += 1
        }
        return ReplayScript(name: name, inputs: ticks + inputs)
    }

    public var duration: Double { inputs.last?.t ?? 0 }
}
