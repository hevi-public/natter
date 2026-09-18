import Foundation

/// One flight-recorder entry. `t` is seconds since the recorder's epoch (the
/// engine's `startedAt`, so stamps match the legacy prose column); `at` is
/// the wall clock the event was recorded at.
public struct RecordedEvent: Sendable, Hashable {
    public var t: TimeInterval
    public var at: Date
    public var kind: EventKind

    public init(t: TimeInterval, at: Date, kind: EventKind) {
        self.t = t
        self.at = at
        self.kind = kind
    }
}

/// What happened. Starts with the single migration case: `.raw` carries a
/// prose line exactly as `ChatEngine.log` used to write it. Typed kinds are
/// added one log family per PR (plan Phase 0.3b…); the count of `.raw` call
/// sites is debt that must only go down (CONVENTIONS.md §5, ADR 0006).
public enum EventKind: Sendable, Hashable {
    /// A legacy prose line, verbatim, without its timestamp column.
    case raw(String)

    // MARK: lifecycle (converted in PR 0.3b — the template for every family)

    /// The first line of every run. `thinkCueScale` is always carried (1.0 =
    /// unscaled); the legacy line prints it only when it is not 1.0, which is
    /// what `verify-thinking.sh` greps (`thinkCueScale=`) to know the seam
    /// was applied.
    case engineStart(capability: String, tts: String, aecRequested: Bool, thinkCueScale: Double)
    case engineStop

    // MARK: audio recovery (converted for natter#49; ADR 0014)

    /// The backend saw a device/route change and stopped the graph. The start
    /// of a recovery episode, and on its own no claim that anything is wrong.
    case audioConfigChanged

    /// One rung of the recovery ladder is being tried. `strategy` is
    /// `NatterAudio.AudioRecoveryStrategy`'s name (`restart` / `rebuild`),
    /// carried as a plain string because this module is a shared leaf and may
    /// not import NatterAudio (`architecture/modules.json`); `attempt` counts
    /// from 1, so it pairs with `audioRecoveryFailed`'s total.
    case audioRecoveryAttempt(strategy: String, attempt: Int)

    /// The rung threw. Carries what AVFoundation said, because on the one
    /// machine that can reproduce natter#49 this is the most diagnostic line
    /// the run can produce — and a thrown rung escalates at once, so without it
    /// the trace shows two attempts back to back and no reason.
    case audioRecoveryAttemptFailed(strategy: String, attempt: Int, error: String)

    /// Both render counters moved after the attempt: the graph is passing
    /// audio again. The ONLY thing that may be read as recovery — a restart
    /// that returns without throwing is not evidence (natter#49).
    /// `inputRate` is the new device's sample rate, which is what the prose
    /// line this replaces carried.
    case audioRecovered(strategy: String, attempt: Int, inputRate: Double)

    /// The ladder is exhausted and the session is dead in both directions.
    /// Emitted once per episode.
    case audioRecoveryFailed(attempts: Int)

    /// A sentence was scheduled for playback, nobody cancelled it, and no frame
    /// of it was rendered — the route-change purge of natter#49, which used to
    /// be invisible because `play` slept out the buffer's duration and reported
    /// success. `replay` distinguishes the first drop (a replay is coming) from
    /// the replay's own drop (the sentence is lost and reported unheard), which
    /// is the difference between "the user missed a beat" and "the user missed
    /// a sentence" when a hardware trace is read back.
    case audioPlaybackDropped(replay: Bool)

    /// The playback stage has stopped replaying dropped sentences for the rest
    /// of the session, after `afterDrops` of them were lost in a row. The
    /// suspicion at that point is the drop DETECTOR rather than the audio — one
    /// route change cannot eat three sentences running — and a detector that
    /// has lost confidence must stop acting on its own readings. Recorded
    /// exactly once per session, because a breaker that disables itself
    /// silently is the same class of bug as a restart that reports success on a
    /// dead graph (ADR 0014). Drops carry on being recorded afterwards; only
    /// the replay stops.
    case audioReplayDisabled(afterDrops: Int)

    /// The JSONL discriminator, dotted by family (`engine.start`, `perm.ask`).
    public var name: String {
        switch self {
        case .raw: "raw"
        case .engineStart: "engine.start"
        case .engineStop: "engine.stop"
        case .audioConfigChanged: "audio.configChanged"
        case .audioRecoveryAttempt: "audio.recoveryAttempt"
        case .audioRecoveryAttemptFailed: "audio.recoveryAttemptFailed"
        case .audioRecovered: "audio.recovered"
        case .audioRecoveryFailed: "audio.recoveryFailed"
        case .audioPlaybackDropped: "audio.playbackDropped"
        case .audioReplayDisabled: "audio.replayDisabled"
        }
    }
}

extension EventKind {
    /// Every discriminator `name` can produce today — `natter trace kinds`
    /// (verification design §2.5) and the future coverage map (§5) read this
    /// rather than enumerating the `switch` themselves. Kept in lockstep with
    /// `name`'s cases by `KindNamesTests`; add to both in the same PR that adds
    /// a case.
    public static let allKindNames = [
        "raw", "engine.start", "engine.stop",
        "audio.configChanged", "audio.recoveryAttempt",
        "audio.recoveryAttemptFailed", "audio.recovered", "audio.recoveryFailed",
        "audio.playbackDropped", "audio.replayDisabled",
    ]
}

// MARK: - Codable

/// A string-keyed coding key for the per-kind `data` object.
struct DataKey: CodingKey, Hashable {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
    init(_ name: String) { stringValue = name }
}

extension EventKind {
    /// Field names are stable once committed: a JSONL trace outlives the build
    /// that wrote it.
    func encodeData(into container: inout KeyedEncodingContainer<DataKey>) throws {
        switch self {
        case .raw(let text):
            try container.encode(text, forKey: DataKey("text"))
        case .engineStart(let capability, let tts, let aecRequested, let thinkCueScale):
            try container.encode(capability, forKey: DataKey("capability"))
            try container.encode(tts, forKey: DataKey("tts"))
            try container.encode(aecRequested, forKey: DataKey("aecRequested"))
            try container.encode(thinkCueScale, forKey: DataKey("thinkCueScale"))
        case .engineStop:
            break
        case .audioConfigChanged:
            break
        case .audioRecoveryAttempt(let strategy, let attempt):
            try container.encode(strategy, forKey: DataKey("strategy"))
            try container.encode(attempt, forKey: DataKey("attempt"))
        case .audioRecoveryAttemptFailed(let strategy, let attempt, let error):
            try container.encode(strategy, forKey: DataKey("strategy"))
            try container.encode(attempt, forKey: DataKey("attempt"))
            try container.encode(error, forKey: DataKey("error"))
        case .audioRecovered(let strategy, let attempt, let inputRate):
            try container.encode(strategy, forKey: DataKey("strategy"))
            try container.encode(attempt, forKey: DataKey("attempt"))
            try container.encode(inputRate, forKey: DataKey("inputRate"))
        case .audioRecoveryFailed(let attempts):
            try container.encode(attempts, forKey: DataKey("attempts"))
        case .audioPlaybackDropped(let replay):
            try container.encode(replay, forKey: DataKey("replay"))
        case .audioReplayDisabled(let afterDrops):
            try container.encode(afterDrops, forKey: DataKey("afterDrops"))
        }
    }

    init(name: String, data: KeyedDecodingContainer<DataKey>) throws {
        switch name {
        case "raw":
            self = .raw(try data.decode(String.self, forKey: DataKey("text")))
        case "engine.start":
            self = .engineStart(
                capability: try data.decode(String.self, forKey: DataKey("capability")),
                tts: try data.decode(String.self, forKey: DataKey("tts")),
                aecRequested: try data.decode(Bool.self, forKey: DataKey("aecRequested")),
                thinkCueScale: try data.decode(Double.self, forKey: DataKey("thinkCueScale")))
        case "engine.stop":
            self = .engineStop
        case "audio.configChanged":
            self = .audioConfigChanged
        case "audio.recoveryAttempt":
            self = .audioRecoveryAttempt(
                strategy: try data.decode(String.self, forKey: DataKey("strategy")),
                attempt: try data.decode(Int.self, forKey: DataKey("attempt")))
        case "audio.recoveryAttemptFailed":
            self = .audioRecoveryAttemptFailed(
                strategy: try data.decode(String.self, forKey: DataKey("strategy")),
                attempt: try data.decode(Int.self, forKey: DataKey("attempt")),
                error: try data.decode(String.self, forKey: DataKey("error")))
        case "audio.recovered":
            self = .audioRecovered(
                strategy: try data.decode(String.self, forKey: DataKey("strategy")),
                attempt: try data.decode(Int.self, forKey: DataKey("attempt")),
                inputRate: try data.decode(Double.self, forKey: DataKey("inputRate")))
        case "audio.recoveryFailed":
            self = .audioRecoveryFailed(
                attempts: try data.decode(Int.self, forKey: DataKey("attempts")))
        case "audio.playbackDropped":
            self = .audioPlaybackDropped(
                replay: try data.decode(Bool.self, forKey: DataKey("replay")))
        case "audio.replayDisabled":
            self = .audioReplayDisabled(
                afterDrops: try data.decode(Int.self, forKey: DataKey("afterDrops")))
        default:
            throw DecodingError.dataCorrupted(.init(
                codingPath: data.codingPath,
                debugDescription: "unknown event kind \(name)"))
        }
    }
}

extension RecordedEvent: Codable {
    /// Flat layout, one object per line:
    /// `{"t":16.04,"at":"2026-08-26T10:00:16.040Z","kind":"raw","data":{"text":"…"}}`
    /// — the shape the verification design (§2.1) gives a reader: `kind` is
    /// the discriminator, `data` holds the kind's own fields.
    private enum CodingKeys: String, CodingKey {
        case t, at, kind, data
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        t = try c.decode(TimeInterval.self, forKey: .t)
        at = try c.decode(Date.self, forKey: .at)
        let name = try c.decode(String.self, forKey: .kind)
        let data = try c.nestedContainer(keyedBy: DataKey.self, forKey: .data)
        kind = try EventKind(name: name, data: data)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(t, forKey: .t)
        try c.encode(at, forKey: .at)
        try c.encode(kind.name, forKey: .kind)
        var data = c.nestedContainer(keyedBy: DataKey.self, forKey: .data)
        try kind.encodeData(into: &data)
    }
}
