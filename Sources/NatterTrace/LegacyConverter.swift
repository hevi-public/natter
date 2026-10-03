import Foundation

/// `natter trace convert-legacy <in.log> <out.jsonl>` (verification design
/// §2.5). This is the minimal counterpart to
/// `NatterTestSupport/Replay/LegacyTraceParser`, which reconstructs a whole
/// `ReplayScript` and therefore depends on `NatterAgent` (harness events,
/// `PermissionAsk`, `BargeInMode`) — too heavy for a command whose code path
/// is scoped to NatterTrace/NatterSupport/NatterProtocol (plan §3 PR 8.5).
/// This converter only has to invert what `FlightRecorder.legacyText` can
/// produce: the stamp column, the `.engineStart`/`.engineStop` cases, and
/// natter#191's `.ttsSynth`/`.ttsPlay` — the always-on prose log is the one
/// place a GUI session's speech timing lands by default, so it has to come
/// back typed.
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
        if let parsed = parseTTSSynth(body) ?? parseTTSPlay(body) { return parsed }
        return .raw(body)
    }

    /// Inverts `.ttsSynth`:
    /// `tts  synth #<n> <type> <outcome> <s>s chars=<c> words=<w>[ voice=<v>]`.
    /// The voice goes last and is read to the end of the line, so an id is
    /// never cut at a space. Durations come back at the prose's millisecond
    /// precision. Anything that does not fit the shape stays `.raw`.
    static func parseTTSSynth(_ body: String) -> EventKind? {
        guard body.hasPrefix("tts  synth ") else { return nil }
        var rest = body.dropFirst("tts  synth ".count)
        var voice: String?
        if let marker = rest.range(of: " voice=") {
            voice = String(rest[marker.upperBound...])
            rest = rest[..<marker.lowerBound]
        }
        let fields = rest.split(separator: " ")
        guard fields.count == 6,
              let sentence = sentenceNumber(fields[0]),
              let seconds = secondsValue(fields[3]),
              let characters = value(fields[4], after: "chars=").flatMap({ Int($0) }),
              let words = value(fields[5], after: "words=").flatMap({ Int($0) })
        else { return nil }
        return .ttsSynth(
            sentence: sentence, type: String(fields[1]), voice: voice,
            characters: characters, words: words, seconds: seconds, outcome: String(fields[2]))
    }

    /// Inverts `.ttsPlay`:
    /// `tts  play #<n> <type> audio=<a>s played=<p>s[ (cancelled)]`.
    static func parseTTSPlay(_ body: String) -> EventKind? {
        guard body.hasPrefix("tts  play ") else { return nil }
        var rest = body.dropFirst("tts  play ".count)
        let cancelled = rest.hasSuffix(" (cancelled)")
        if cancelled { rest = rest.dropLast(" (cancelled)".count) }
        let fields = rest.split(separator: " ")
        guard fields.count == 4,
              let sentence = sentenceNumber(fields[0]),
              let audio = value(fields[2], after: "audio=").flatMap(secondsValue),
              let played = value(fields[3], after: "played=").flatMap(secondsValue)
        else { return nil }
        return .ttsPlay(
            sentence: sentence, type: String(fields[1]),
            audioSeconds: audio, playedSeconds: played, cancelled: cancelled)
    }

    /// `#3` → 3.
    private static func sentenceNumber(_ field: Substring) -> Int? {
        field.hasPrefix("#") ? Int(field.dropFirst()) : nil
    }

    /// `1.250s` → 1.25 (`FlightRecorder.secondsText`'s format).
    private static func secondsValue(_ field: Substring) -> Double? {
        field.hasSuffix("s") ? Double(field.dropLast()) : nil
    }

    /// `chars=42` → `42` when the key matches.
    private static func value(_ field: Substring, after key: String) -> Substring? {
        field.hasPrefix(key) ? field.dropFirst(key.count) : nil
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
