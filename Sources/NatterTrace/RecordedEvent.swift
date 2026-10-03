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

    // MARK: speech timing (natter#191)
    //
    // What each spoken sentence cost, so averages can be built up across
    // sessions and narration timing estimated from them later. Raw durations
    // only; a reader derives rates. `sentence` joins a `ttsSynth` to its
    // `ttsPlay` within one trace. Mirrors `NatterSpeech.SpeechTiming`, spelled
    // in plain values because this module sits below NatterSpeech.

    /// One synthesis call. `type` is a `SpeechType` raw value, `voice` the
    /// voice it was spoken in (nil only when the synthesizer could not name
    /// one), `seconds` the call's duration, `outcome` one of
    /// `rendered`/`failed`/`superseded`. The sentence's text is not recorded.
    case ttsSynth(sentence: Int, type: String, voice: String?, characters: Int, words: Int,
                  seconds: Double, outcome: String)
    /// One playback: the audio's own length, how long `play` ran, and
    /// whether a barge-in cut it off.
    case ttsPlay(sentence: Int, type: String, audioSeconds: Double, playedSeconds: Double, cancelled: Bool)

    // MARK: presentations (natter#204, 2026-09-28 — typed from the start)
    //
    // One `present` call's life: its start, each step's audio starting (with
    // what it showed), a step held for a pending approval and released, and
    // the one finish, carrying the same sentence the agent was given. Step
    // numbers are 1-based, as the result sentence counts them.

    case presentStart(steps: Int)
    /// A step's audio started. `file`/`lines` are its display action, both
    /// nil when the step showed nothing new.
    case presentStep(step: Int, of: Int, file: String?, lines: String?)
    /// A due step was held because an approval was pending.
    case presentPause(beforeStep: Int, of: Int)
    /// The held step was enqueued once nothing was pending.
    case presentResume(step: Int, of: Int)
    /// `result` is the tool result sentence (`PresentationResult.text`).
    case presentFinish(completed: Bool, result: String)
    /// natter#211: the note about a cut-off presentation went out ahead of
    /// the user's next turn. `step` is the one it stopped in; `stepStarted`
    /// says whether its audio had started. The note's text is not recorded:
    /// the step's `say` is in the agent's own `present` call.
    case presentNote(step: Int, of: Int, stepStarted: Bool)

    /// The JSONL discriminator, dotted by family (`engine.start`, `perm.ask`).
    public var name: String {
        switch self {
        case .raw: "raw"
        case .engineStart: "engine.start"
        case .engineStop: "engine.stop"
        case .ttsSynth: "tts.synth"
        case .ttsPlay: "tts.play"
        case .presentStart: "present.start"
        case .presentStep: "present.step"
        case .presentPause: "present.pause"
        case .presentResume: "present.resume"
        case .presentFinish: "present.finish"
        case .presentNote: "present.note"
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
        "tts.synth", "tts.play",
        "present.start", "present.step", "present.pause", "present.resume", "present.finish",
        "present.note",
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
        case .ttsSynth(let sentence, let type, let voice, let characters, let words, let seconds, let outcome):
            try container.encode(sentence, forKey: DataKey("sentence"))
            try container.encode(type, forKey: DataKey("type"))
            try container.encodeIfPresent(voice, forKey: DataKey("voice"))
            try container.encode(characters, forKey: DataKey("characters"))
            try container.encode(words, forKey: DataKey("words"))
            try container.encode(seconds, forKey: DataKey("seconds"))
            try container.encode(outcome, forKey: DataKey("outcome"))
        case .ttsPlay(let sentence, let type, let audioSeconds, let playedSeconds, let cancelled):
            try container.encode(sentence, forKey: DataKey("sentence"))
            try container.encode(type, forKey: DataKey("type"))
            try container.encode(audioSeconds, forKey: DataKey("audioSeconds"))
            try container.encode(playedSeconds, forKey: DataKey("playedSeconds"))
            try container.encode(cancelled, forKey: DataKey("cancelled"))
        case .presentStart(let steps):
            try container.encode(steps, forKey: DataKey("steps"))
        case .presentStep(let step, let of, let file, let lines):
            try container.encode(step, forKey: DataKey("step"))
            try container.encode(of, forKey: DataKey("of"))
            try container.encodeIfPresent(file, forKey: DataKey("file"))
            try container.encodeIfPresent(lines, forKey: DataKey("lines"))
        case .presentPause(let beforeStep, let of):
            try container.encode(beforeStep, forKey: DataKey("beforeStep"))
            try container.encode(of, forKey: DataKey("of"))
        case .presentResume(let step, let of):
            try container.encode(step, forKey: DataKey("step"))
            try container.encode(of, forKey: DataKey("of"))
        case .presentFinish(let completed, let result):
            try container.encode(completed, forKey: DataKey("completed"))
            try container.encode(result, forKey: DataKey("result"))
        case .presentNote(let step, let of, let stepStarted):
            try container.encode(step, forKey: DataKey("step"))
            try container.encode(of, forKey: DataKey("of"))
            try container.encode(stepStarted, forKey: DataKey("stepStarted"))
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
        case "tts.synth":
            self = .ttsSynth(
                sentence: try data.decode(Int.self, forKey: DataKey("sentence")),
                type: try data.decode(String.self, forKey: DataKey("type")),
                voice: try data.decodeIfPresent(String.self, forKey: DataKey("voice")),
                characters: try data.decode(Int.self, forKey: DataKey("characters")),
                words: try data.decode(Int.self, forKey: DataKey("words")),
                seconds: try data.decode(Double.self, forKey: DataKey("seconds")),
                outcome: try data.decode(String.self, forKey: DataKey("outcome")))
        case "tts.play":
            self = .ttsPlay(
                sentence: try data.decode(Int.self, forKey: DataKey("sentence")),
                type: try data.decode(String.self, forKey: DataKey("type")),
                audioSeconds: try data.decode(Double.self, forKey: DataKey("audioSeconds")),
                playedSeconds: try data.decode(Double.self, forKey: DataKey("playedSeconds")),
                cancelled: try data.decode(Bool.self, forKey: DataKey("cancelled")))
        case "present.start":
            self = .presentStart(steps: try data.decode(Int.self, forKey: DataKey("steps")))
        case "present.step":
            self = .presentStep(
                step: try data.decode(Int.self, forKey: DataKey("step")),
                of: try data.decode(Int.self, forKey: DataKey("of")),
                file: try data.decodeIfPresent(String.self, forKey: DataKey("file")),
                lines: try data.decodeIfPresent(String.self, forKey: DataKey("lines")))
        case "present.pause":
            self = .presentPause(
                beforeStep: try data.decode(Int.self, forKey: DataKey("beforeStep")),
                of: try data.decode(Int.self, forKey: DataKey("of")))
        case "present.resume":
            self = .presentResume(
                step: try data.decode(Int.self, forKey: DataKey("step")),
                of: try data.decode(Int.self, forKey: DataKey("of")))
        case "present.finish":
            self = .presentFinish(
                completed: try data.decode(Bool.self, forKey: DataKey("completed")),
                result: try data.decode(String.self, forKey: DataKey("result")))
        case "present.note":
            self = .presentNote(
                step: try data.decode(Int.self, forKey: DataKey("step")),
                of: try data.decode(Int.self, forKey: DataKey("of")),
                stepStarted: try data.decode(Bool.self, forKey: DataKey("stepStarted")))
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
