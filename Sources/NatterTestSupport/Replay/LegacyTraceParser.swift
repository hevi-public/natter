import Foundation
import NatterAgent
import NatterProtocol
import NatterTrace

/// Turns one of the committed prose traces in `docs/traces/` into a
/// `ReplayScript` — the Swift half of the plan's `convert-legacy`
/// (verification design §2.5, plan §3 PR 3.1).
///
/// ## What it can reconstruct
///
/// The recognizer's output and the agent's, because both are logged as they
/// arrive: every `stt vol` / `stt FINAL` line becomes a partial / final at its
/// own stamp, and `clde ready` / `blockDone` / `tool` / `turnDone` / `FAILED`
/// become harness events at theirs. A 0.25 s tick grid is laid over the span,
/// because the ticker is periodic and its phase is the only thing the trace
/// does not say.
///
/// ## What it cannot, and why that is fine
///
/// The traces predate the input/output separation the JSONL recorder will give
/// us (verification design §1.8 says so outright: they "cannot seed golden
/// replays" on their own). Specifically:
///
/// - **No mic levels.** `micLevel` is deliberately not logged — it arrives per
///   buffer, ~100 Hz. So the energy half of the pipeline is inert in a legacy
///   replay: `noiseFloor` keeps its initial 0.005, `lastVoiceAt` stays
///   `.distantPast` (energy never vetoes an endpoint), fewer than 60 speech
///   samples are ever collected so `recalibrateVoiceThreshold` never runs, and
///   no `CALIBRATE` line appears even though the source trace has several. The
///   replayed `endpoint hold/fire` lines therefore carry `thr=0.0150/leg` and
///   `vIdle=inf` where the original carried calibrated values. Hand-written
///   scripts cover the energy path instead, with `.micLevel` inputs.
///
///   "Inert" is worth spelling out, because it does not mean "ignored": with no
///   levels, `lastVoiceAt` stays `.distantPast`, so `voiceIdle` is infinite and
///   the endpoint arbiter's second signal always AGREES that the user has
///   stopped. A legacy replay therefore sends EARLIER and more often than the
///   session it came from — and round 14's golden shows precisely the
///   eager-send/continuation loop the energy veto was added to prevent. That
///   makes these goldens a statement about today's engine under the
///   reconstructible half of those inputs, never a reproduction of the original
///   sessions.
/// - **No reply text.** Deltas are not logged (they are per token). `clde
///   blockDone` tells us a block ended but not what was in it, so the replay
///   has nothing to synthesize and the TTS leg never runs: no `play start`, no
///   `play end`, `turnAudioFinishedCount` stays 0. `play end` lines are counted
///   in the report and dropped. This is the "text-idle leg only" the plan asks
///   for, and it also means the thinking ladder behaves as it would for a turn
///   that never spoke — which is why a legacy golden can contain `think cue`
///   lines the 2026-08-26 original does not.
/// - **Truncated text.** `stt` lines keep 70 characters and `SEND` 80, so a
///   long utterance is replayed short. Dedup and endpointing read the text, so
///   this is a real difference, not a cosmetic one.
/// - **Short request ids.** `perm ASK` logs 8 characters of the id, so an ask
///   parsed out of a trace cannot be answered by id; the parser keeps the
///   prefix and says so.
/// - **Engine start offset.** The replayer starts the engine at stamp 0 and
///   keeps every other stamp as written, so the decisions line up with the
///   source trace's column. The original's `=== engine start` is at 5.38 s
///   (round 13) or 1.57 s (round 14); the replay's is at 0.00.
///
/// Everything the engine DECIDED is, of course, not replayed: `SEND`,
/// `endpoint hold/fire`, `CALIBRATE`, the cue lines and the rest are outputs.
/// They are counted separately from genuinely unrecognised lines, so the report
/// distinguishes "ignored on purpose" from "the parser does not know this".
public enum LegacyTraceParser {
    public struct Result: Sendable {
        public let script: ReplayScript
        public let report: Report
    }

    /// What the conversion did with every line, so a converter regression is a
    /// diff rather than a surprise (verification design §2.5 commits the
    /// unparsed report as a fixture for the same reason).
    public struct Report: Sendable {
        public var totalLines = 0
        public var stampedLines = 0
        public var inputs = 0
        public var ticks = 0
        /// Lines recognised as the engine's own decisions — outputs, never
        /// replayed. Counted by prefix.
        public var outputs: [String: Int] = [:]
        /// Recognised, but not reconstructible as an input (see the type's doc).
        public var unreconstructible: [String: Int] = [:]
        /// Lines the parser does not recognise at all.
        public var unparsed: [String] = []
        public var firstStamp: Double?
        public var lastStamp: Double?

        public var rendered: String {
            var out: [String] = []
            out.append("lines=\(totalLines) stamped=\(stampedLines) inputs=\(inputs) ticks=\(ticks)")
            out.append("span=\(String(format: "%.2f", firstStamp ?? 0))…\(String(format: "%.2f", lastStamp ?? 0))s")
            for (prefix, count) in outputs.sorted(by: { $0.key < $1.key }) {
                out.append("output (not replayed): \(prefix) ×\(count)")
            }
            for (prefix, count) in unreconstructible.sorted(by: { $0.key < $1.key }) {
                out.append("unreconstructible: \(prefix) ×\(count)")
            }
            for line in unparsed {
                out.append("unparsed: \(line)")
            }
            return out.joined(separator: "\n") + "\n"
        }
    }

    /// Lines that are the engine deciding something. Recognised so they are
    /// counted rather than reported as unparsed — and NEVER replayed, which is
    /// the whole point: they are what the golden compares against.
    static let outputPrefixes = [
        "=== engine", "AUDIO CONFIG CHANGED", "BARGE-IN", "CALIBRATE", "CONTINUE",
        "EVENT LOOP STALL", "PROMOTE volatile", "SEND", "aec active", "app  ",
        "backchannel ignored", "barge-in", "darwin-bg", "endpoint fire", "endpoint hold",
        "gated flush", "gated tail duplicate dropped", "interrupt ack consumed", "local voices",
        "mic ", "perm allow", "perm auto-allow", "perm deny", "perm decide", "perm hold cue",
        "perm narrate", "perm own-announcement", "say ", "stt  FAILED", "think cue",
        "tick alive", "tick consumer lag", "venv:",
    ]

    /// Parses `text` (the whole log file).
    ///
    /// `tickInterval` is the engine's own 0.25 s; `includeTicksFrom` defaults to
    /// the first stamped line, so no tick is spent before the trace begins.
    public static func parse(
        _ text: String, name: String, tickInterval: Double = 0.25
    ) -> Result {
        var report = Report()
        var inputs: [ReplayInput] = []

        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            report.totalLines += 1
            guard let (stamp, body) = split(line) else {
                report.unparsed.append(line)
                continue
            }
            report.stampedLines += 1
            report.firstStamp = report.firstStamp ?? stamp
            report.lastStamp = stamp

            if let input = input(at: stamp, body: body) {
                inputs.append(input)
                report.inputs += 1
                continue
            }
            if body.hasPrefix("play start") || body.hasPrefix("play end") {
                // Playback needs reply text the trace does not carry.
                report.unreconstructible[String(body.prefix(10)), default: 0] += 1
                continue
            }
            if let prefix = outputPrefixes.first(where: { body.hasPrefix($0) }) {
                report.outputs[prefix, default: 0] += 1
                continue
            }
            report.unparsed.append(line)
        }

        let script = ReplayScript.withTickGrid(
            name: name,
            from: report.firstStamp ?? 0,
            to: report.lastStamp ?? 0,
            interval: tickInterval,
            inputs: inputs
        )
        report.ticks = script.inputs.count - inputs.count
        return Result(script: script, report: report)
    }

    /// The trace read back as recorded events, so `TraceInvariants` can be run
    /// over a field capture exactly as it is run over a replay (this is what
    /// `natter-trace check` will do — verification design §2.5). Every line
    /// becomes a `.raw` kind at its own stamp; `at` is the stamp as an offset
    /// from the reference date, because a prose trace does not carry wall time.
    public static func events(_ text: String) -> [RecordedEvent] {
        text.components(separatedBy: "\n").compactMap { line in
            guard let (stamp, body) = split(line) else { return nil }
            return RecordedEvent(
                t: stamp, at: Date(timeIntervalSinceReferenceDate: stamp), kind: .raw(body))
        }
    }

    /// `"%8.2f <body>"` back apart. The stamp column is right-aligned to 8
    /// characters and followed by exactly one space (`FlightRecorder.legacyLine`),
    /// so the body keeps any leading spaces of its own.
    static func split(_ line: String) -> (stamp: Double, body: String)? {
        var index = line.startIndex
        while index < line.endIndex, line[index] == " " { index = line.index(after: index) }
        var end = index
        while end < line.endIndex, line[end].isNumber || line[end] == "." {
            end = line.index(after: end)
        }
        guard index < end, let stamp = Double(line[index..<end]) else { return nil }
        guard end < line.endIndex, line[end] == " " else { return nil }
        return (stamp, String(line[line.index(after: end)...]))
    }

    /// The one line-to-input table. nil = not an input.
    static func input(at stamp: Double, body: String) -> ReplayInput? {
        if body.hasPrefix("stt FINAL ") || body.hasPrefix("stt vol ") {
            // `stt <FINAL|vol  > [spk=0 turn=0 fin=0] <text>` — the text is
            // everything after the state bracket (`ChatEngine.logEvent`).
            guard let bracket = body.range(of: "] ") else { return nil }
            let text = String(body[bracket.upperBound...])
            guard !text.isEmpty else { return nil }
            return body.hasPrefix("stt FINAL")
                ? .sttFinal(t: stamp, text: text)
                : .sttPartial(t: stamp, text: text)
        }
        if body.hasPrefix("clde ready ") {
            // `clde ready <session prefix>[ model=<model>]`. Older traces (both
            // committed ones) have no model — it was added with the init
            // event's `model` field.
            let fields = body.dropFirst("clde ready ".count).split(separator: " ").map(String.init)
            guard let session = fields.first else { return nil }
            let model = fields.first { $0.hasPrefix("model=") }?
                .dropFirst("model=".count)
                .description
            return .harness(stamp, .ready(session: session, model: model == "?" ? nil : model))
        }
        if body.hasPrefix("clde blockDone") {
            return .harness(stamp, .blockDone)
        }
        if body.hasPrefix("clde tool ") {
            // The legacy line names the tool and nothing else, so a replayed call has
            // no argument and its line reads "use <tool>" (natter#167).
            return .harness(stamp, .toolUse(
                name: String(body.dropFirst("clde tool ".count)),
                rawArgument: "", rawArgumentIsStructured: false))
        }
        if body.hasPrefix("clde turnDone ") {
            let isError = body.contains("err=true")
            return .harness(stamp, .turnDone(isError: isError, message: isError ? "(turn aborted)" : nil))
        }
        if body.hasPrefix("clde FAILED ") {
            return .harness(stamp, .died(String(body.dropFirst("clde FAILED ".count))))
        }
        if body.hasPrefix("perm ASK ") {
            // `perm ASK <tool> [<8 chars of id>] <summary>`. The id is a
            // PREFIX: a replayed ask cannot be answered by the id the original
            // session used, only by the one this script states.
            let rest = body.dropFirst("perm ASK ".count)
            guard let open = rest.firstIndex(of: "["), let close = rest.firstIndex(of: "]") else { return nil }
            let tool = rest[rest.startIndex..<open].trimmingCharacters(in: .whitespaces)
            let requestID = String(rest[rest.index(after: open)..<close])
            let summary = rest[rest.index(after: close)...].trimmingCharacters(in: .whitespaces)
            return .harness(stamp, .permissionAsk(PermissionAsk(
                requestID: requestID,
                toolName: tool,
                displayName: tool,
                inputSummary: summary,
                rawArgument: summary,
                askedAt: Date(timeIntervalSinceReferenceDate: stamp))))
        }
        if body.hasPrefix("perm cancelled [") {
            let rest = body.dropFirst("perm cancelled [".count)
            guard let close = rest.firstIndex(of: "]") else { return nil }
            return .harness(stamp, .permissionCancelled(requestID: String(rest[rest.startIndex..<close])))
        }
        if body.hasPrefix("key  forceSend") { return .control(t: stamp, action: .forceSend) }
        if body.hasPrefix("key  manualInterrupt") { return .control(t: stamp, action: .interrupt) }
        if body.hasPrefix("key  micPress") { return .control(t: stamp, action: .micPress) }
        if body.hasPrefix("key  micRelease") { return .control(t: stamp, action: .micRelease) }
        if body.hasPrefix("key  micToggle") { return .control(t: stamp, action: .micToggle) }
        if body.hasPrefix("key  setBargeIn ") {
            let raw = String(body.dropFirst("key  setBargeIn ".count))
            guard let mode = BargeInMode(rawValue: raw) else { return nil }
            return .control(t: stamp, action: .setBargeIn(mode))
        }
        if body.hasPrefix("text ") {
            return .userText(t: stamp, text: String(body.dropFirst("text ".count)))
        }
        return nil
    }
}
