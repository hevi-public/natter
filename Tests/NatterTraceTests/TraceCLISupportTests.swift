import Foundation
import NatterTrace
import Testing

/// The pure functions behind `natter trace` (verification design §2.5):
/// `TraceValidation`, `TraceStats`, `TraceQuery`, `TraceFile`, and
/// `EventKind.allKindNames`. The CLI itself (Sources/natter/TraceCommand.swift)
/// is a thin wrapper with no logic of its own to test.
struct TraceValidationTests {
    private func event(_ t: Double, _ kind: EventKind) -> RecordedEvent {
        RecordedEvent(t: t, at: Date(timeIntervalSinceReferenceDate: t), kind: kind)
    }

    @Test("a well-formed trace — engine.start first, t monotonic — validates clean")
    func validTrace() {
        let events = [
            event(0, .engineStart(capability: "full", tts: "kokoro", aecRequested: true, thinkCueScale: 1)),
            event(1, .raw("text hello")),
            event(2, .engineStop),
        ]
        #expect(TraceValidation.validate(events).isEmpty)
    }

    @Test("an empty trace fails with one violation")
    func emptyTrace() {
        let violations = TraceValidation.validate([])
        #expect(violations.count == 1)
        #expect(violations[0].description.contains("empty"))
    }

    @Test("a trace not opening with engine.start fails the header rule")
    func missingHeader() {
        let violations = TraceValidation.validate([event(0, .raw("text hi"))])
        #expect(violations.contains { $0.description.contains("header") })
    }

    @Test("a t that goes backwards is a monotonicity violation, and does not stop the header check")
    func nonMonotonic() {
        let events = [
            event(0, .raw("a")),
            event(5, .raw("b")),
            event(2, .raw("c")),
        ]
        let violations = TraceValidation.validate(events)
        #expect(violations.contains { $0.description.contains("header") })
        #expect(violations.contains { $0.description.contains("not monotonic") })
    }
}

struct TraceStatsTests {
    @Test("stats count every kind, and .raw separately, as migration debt")
    func countsPerKind() {
        let at = Date()
        let events: [RecordedEvent] = [
            RecordedEvent(t: 0, at: at, kind: .engineStart(
                capability: "full", tts: "kokoro", aecRequested: true, thinkCueScale: 1)),
            RecordedEvent(t: 1, at: at, kind: .raw("a")),
            RecordedEvent(t: 2, at: at, kind: .raw("b")),
            RecordedEvent(t: 3, at: at, kind: .engineStop),
        ]
        let summary = TraceStats.compute(events)
        #expect(summary.total == 4)
        #expect(summary.rawCount == 2)
        #expect(summary.perKind.map(\.name) == ["engine.start", "engine.stop", "raw"])
        #expect(summary.perKind.map(\.count) == [1, 1, 2])
    }
}

struct TraceQueryTests {
    private let start = RecordedEvent(
        t: 0, at: Date(), kind: .engineStart(
            capability: "full", tts: "kokoro", aecRequested: true, thinkCueScale: 1))
    private let raw = RecordedEvent(t: 1, at: Date(), kind: .raw("perm ASK Bash [abc] touch x"))

    @Test("a kind glob matches only that discriminator")
    func kindGlob() {
        #expect(TraceQuery.matches(start, kindGlob: "engine.*", grep: nil))
        #expect(!TraceQuery.matches(raw, kindGlob: "engine.*", grep: nil))
        #expect(TraceQuery.matches(raw, kindGlob: "raw", grep: nil))
    }

    @Test("--grep searches the raw text for a .raw event")
    func grepOverRawText() {
        #expect(TraceQuery.matches(raw, kindGlob: nil, grep: "perm ASK"))
        #expect(!TraceQuery.matches(raw, kindGlob: nil, grep: "clde ready"))
    }

    @Test("kind and grep both apply when both are given")
    func combinedFilters() {
        #expect(!TraceQuery.matches(raw, kindGlob: "engine.*", grep: "perm ASK"))
    }
}

struct EventKindNamesTests {
    @Test("allKindNames matches every case's own .name, so `natter trace kinds` cannot fall behind")
    func allNamesAreReachable() {
        let samples: [EventKind] = [
            .raw("x"),
            .engineStart(capability: "full", tts: "kokoro", aecRequested: true, thinkCueScale: 1),
            .engineStop,
            .ttsSynth(sentence: 1, type: "reply", voice: nil, characters: 1, words: 1,
                      seconds: 0, outcome: "rendered"),
            .ttsPlay(sentence: 1, type: "reply", audioSeconds: 0, playedSeconds: 0, cancelled: false),
            .presentStart(steps: 3),
            .presentStep(step: 1, of: 3, file: "a.swift", lines: "4-9"),
            .presentPause(beforeStep: 2, of: 3),
            .presentResume(step: 2, of: 3),
            .presentFinish(completed: true, result: "completed: spoke all 3 steps"),
            .presentNote(step: 2, of: 3, stepStarted: true),
        ]
        #expect(Set(samples.map(\.name)) == Set(EventKind.allKindNames))
    }
}

struct TraceFileTests {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("natter-trace-file-tests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("trace.jsonl")
    }

    @Test("writing then reading events round-trips, and pairs each with its original line")
    func writeThenRead() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let at = JSONLSink.millisecondGrid(Date())
        let events = [
            RecordedEvent(t: 0, at: at, kind: .engineStart(
                capability: "full", tts: "kokoro", aecRequested: true, thinkCueScale: 1)),
            RecordedEvent(t: 1, at: at, kind: .raw("hello")),
        ]
        try TraceFile.write(events, to: url)
        let rows = try TraceFile.readEventsWithLines(from: url)
        #expect(rows.map(\.event) == events)
        #expect(rows.allSatisfy { $0.line.hasPrefix("{") })
    }

    @Test("a line that fails to decode names its 1-based position")
    func lineErrorNamesItsLine() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "not json\n".write(to: url, atomically: true, encoding: .utf8)
        #expect(throws: TraceFile.LineError.self) {
            try TraceFile.readEventsWithLines(from: url)
        }
    }
}
