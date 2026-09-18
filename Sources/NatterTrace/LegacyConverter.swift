import Foundation

/// `natter trace convert-legacy <in.log> <out.jsonl>` (verification design
/// §2.5). This is the minimal counterpart to
/// `NatterTestSupport/Replay/LegacyTraceParser`, which reconstructs a whole
/// `ReplayScript` and therefore depends on `NatterAgent` (harness events,
/// `PermissionAsk`, `BargeInMode`) — too heavy for a command whose code path
/// is scoped to NatterTrace/NatterSupport/NatterProtocol (plan §3 PR 8.5).
/// This converter only has to invert what `FlightRecorder.legacyText` can
/// produce: the stamp column, and the `.engineStart`/`.engineStop` cases.
/// Everything else becomes `.raw`, exactly like the day-one migration case
/// (RecordedEvent.swift) — a legacy log converts losslessly by construction,
/// since `.raw` is defined to carry the line verbatim.
public enum LegacyConverter {
    public struct Result: Sendable {
        public var events: [RecordedEvent]
        /// Lines with no parseable `"%8.2f "` stamp column — not present in
        /// any log `FlightRecorder` wrote, but a converter must say so rather
        /// than silently drop them.
        public var skippedLines: [String]
        public var totalLines: Int

        public var report: String {
            "lines=\(totalLines) converted=\(events.count) skipped=\(skippedLines.count)"
        }
    }

    /// `referenceDate` anchors `RecordedEvent.at`, which a prose line does not
    /// carry (only its offset `t` from the engine's epoch does).
    public static func convert(
        _ text: String, referenceDate: Date = Date(timeIntervalSinceReferenceDate: 0)
    ) -> Result {
        var events: [RecordedEvent] = []
        var skipped: [String] = []
        var total = 0
        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            total += 1
            guard let (t, body) = split(line) else {
                skipped.append(line)
                continue
            }
            events.append(RecordedEvent(t: t, at: referenceDate.addingTimeInterval(t), kind: kind(for: body)))
        }
        return Result(events: events, skippedLines: skipped, totalLines: total)
    }

    /// `"%8.2f <body>"` apart — the stamp column is right-aligned to 8
    /// characters and followed by exactly one space
    /// (`FlightRecorder.legacyLine`), so `body` keeps any leading spaces of
    /// its own. Mirrors `LegacyTraceParser.split` (NatterTestSupport), which
    /// inverts the same format for the same reason.
    static func split(_ line: String) -> (t: Double, body: String)? {
        var index = line.startIndex
        while index < line.endIndex, line[index] == " " { index = line.index(after: index) }
        var end = index
        while end < line.endIndex, line[end].isNumber || line[end] == "." {
            end = line.index(after: end)
        }
        guard index < end, let t = Double(line[index..<end]) else { return nil }
        guard end < line.endIndex, line[end] == " " else { return nil }
        return (t, String(line[line.index(after: end)...]))
    }

    static func kind(for body: String) -> EventKind {
        if body == "=== engine stop" { return .engineStop }
        if body.hasPrefix("=== engine start "), let parsed = parseEngineStart(body) {
            return parsed
        }
        return .raw(body)
    }

    /// Inverts the `.engineStart` branch of `FlightRecorder.legacyText`:
    /// `=== engine start capability=<c> tts=<t> aecRequested=<b>[ thinkCueScale=<d>]`.
    /// A line missing `capability`/`tts`/`aecRequested` did not come from that
    /// branch (a hand-edited or truncated log) and is kept as `.raw` instead.
    static func parseEngineStart(_ body: String) -> EventKind? {
        let fields = body.dropFirst("=== engine start ".count).split(separator: " ")
        var capability: String?
        var tts: String?
        var aec: Bool?
        var scale = 1.0
        for field in fields {
            let parts = field.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "capability": capability = String(parts[1])
            case "tts": tts = String(parts[1])
            case "aecRequested": aec = Bool(String(parts[1]))
            case "thinkCueScale": scale = Double(parts[1]) ?? 1.0
            default: break
            }
        }
        guard let capability, let tts, let aec else { return nil }
        return .engineStart(capability: capability, tts: tts, aecRequested: aec, thinkCueScale: scale)
    }
}
