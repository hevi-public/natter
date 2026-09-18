import Foundation
import NatterTrace
import Testing

/// `LegacyConverter` — the minimal `convert-legacy` (verification design
/// §2.5) that keeps `natter trace`'s code path to
/// NatterTrace/NatterSupport/NatterProtocol only (plan §3 PR 8.5), as opposed
/// to `NatterTestSupport.LegacyTraceParser`, which reconstructs a whole
/// replay script and needs `NatterAgent`.
struct LegacyConverterTests {
    /// Three directories up from `Tests/NatterTraceTests/` is the repo root —
    /// the same climb `Tests/NatterReplayTests/Goldens.swift` uses to reach
    /// `docs/traces/`.
    private static let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func trace(_ name: String) throws -> String {
        let url = Self.repositoryRoot.appendingPathComponent("docs/traces/\(name).log")
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test("engine start/stop become typed events; every other line is .raw, and nothing is skipped",
          arguments: [
            "2026-08-26-round13-occluded-confirmed",
            "2026-08-26-round14-quit-during-active-session",
          ])
    func convertsRealTraces(name: String) throws {
        let text = try trace(name)
        let result = LegacyConverter.convert(text)
        #expect(result.skippedLines.isEmpty, "unrecognised stamp column: \(result.skippedLines)")
        #expect(result.events.count == result.totalLines)
        let starts = result.events.filter { if case .engineStart = $0.kind { true } else { false } }
        let stops = result.events.filter { if case .engineStop = $0.kind { true } else { false } }
        #expect(starts.count == 1)
        #expect(stops.count == 1)
    }

    @Test("converting and rendering back through the legacy formatter is byte-identical to the source",
          arguments: [
            "2026-08-26-round13-occluded-confirmed",
            "2026-08-26-round14-quit-during-active-session",
          ])
    func roundTripsByteIdentical(name: String) throws {
        let text = try trace(name)
        let result = LegacyConverter.convert(text)
        let rendered = result.events.map(FlightRecorder.legacyLine(for:)).joined()
        #expect(rendered == text)
    }

    @Test("thinkCueScale round-trips through the prose suffix")
    func engineStartWithScale() {
        let body = "=== engine start capability=full tts=apple aecRequested=false thinkCueScale=0.10"
        let result = LegacyConverter.convert("    0.00 \(body)\n")
        #expect(result.events == [
            RecordedEvent(t: 0, at: Date(timeIntervalSinceReferenceDate: 0), kind: .engineStart(
                capability: "full", tts: "apple", aecRequested: false, thinkCueScale: 0.1)),
        ])
    }

    @Test("a malformed engine-start line (missing a required field) stays .raw rather than guessing")
    func malformedEngineStartStaysRaw() {
        let result = LegacyConverter.convert("    0.00 === engine start tts=apple\n")
        #expect(result.events == [
            RecordedEvent(
                t: 0, at: Date(timeIntervalSinceReferenceDate: 0),
                kind: .raw("=== engine start tts=apple")),
        ])
    }

    @Test("a line with no stamp column is reported, not silently dropped")
    func unstampedLineIsSkipped() {
        let result = LegacyConverter.convert("not a trace line\n    1.00 ok\n")
        #expect(result.skippedLines == ["not a trace line"])
        #expect(result.events.count == 1)
        #expect(result.totalLines == 2)
    }
}
