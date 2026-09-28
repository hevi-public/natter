import Foundation
import NatterTestSupport
import NatterTrace
import Testing

/// Pins `FlightRecorder.legacyLine(for:)` to the bytes `ChatEngine.log` wrote
/// before PR 0.3. The verify scripts grep these lines and do awk arithmetic
/// on the stamp column, so a one-character drift here is a probe that lies.
struct LegacyLineFormatTests {
    /// Real lines lifted from `docs/traces/*.log` (stamp widths 4, 3 and 2
    /// leading spaces among them). Each is split at the stamp column, rebuilt
    /// as `.raw(text)` at that `t`, and must come back byte-for-byte.
    @Test("a recorded .raw line renders byte-identical to the field trace it came from")
    func goldenLinesRoundTrip() throws {
        let fixture = try Fixtures.string("legacy-golden-lines.log", in: Bundle.module)
        let lines = fixture.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        #expect(lines.count >= 6)
        for line in lines {
            // Column layout: 8 characters of stamp, one space, the text.
            let stampEnd = line.index(line.startIndex, offsetBy: 8)
            let stamp = String(line[..<stampEnd])
            let text = String(line[line.index(after: stampEnd)...])
            let t = try #require(Double(stamp.trimmingCharacters(in: .whitespaces)))
            let event = RecordedEvent(t: t, at: Date(), kind: .raw(text))
            #expect(FlightRecorder.legacyLine(for: event) == line + "\n", "line: \(line)")
        }
    }

    @Test("the stamp is %8.2f: right-aligned to eight columns, two decimals, then one space",
          arguments: [
            (0.0, "    0.00 x\n"),
            (0.004, "    0.00 x\n"),
            (5.38, "    5.38 x\n"),
            (16.04, "   16.04 x\n"),
            (123.45, "  123.45 x\n"),
            (1234.56, " 1234.56 x\n"),
            (12345.678, "12345.68 x\n"),
            (123456.789, "123456.79 x\n"),   // wider than the column: never truncated
          ])
    func stampWidths(t: Double, rendered: String) {
        let event = RecordedEvent(t: t, at: Date(), kind: .raw("x"))
        #expect(FlightRecorder.legacyLine(for: event) == rendered)
    }

    @Test("the recorder stamps t as the distance from its epoch and the sink writes that line")
    func recorderStampsFromEpoch() throws {
        let epoch = Date(timeIntervalSinceReferenceDate: 1_000)
        let sink = InMemorySink()
        let recorder = FlightRecorder(epoch: epoch, sinks: [sink])
        let event = recorder.record(.raw("=== engine stop"), at: epoch.addingTimeInterval(30.89))
        #expect(abs(event.t - 30.89) < 1e-9)   // Date arithmetic is not exact to the ulp
        #expect(sink.events == [event])
        #expect(FlightRecorder.legacyLine(for: event) == "   30.89 === engine stop\n")
    }
}

/// The file sink reproduces the old `openDebugLog` procedure.
struct LegacyProseSinkFileTests {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("natter-trace-tests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("engine-debug.log")
    }

    @Test("the sink creates the parent directory and appends to an existing file")
    func createsAndAppends() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let first = LegacyProseSink(url: url)
        first.write(RecordedEvent(t: 5.38, at: Date(), kind: .raw("=== engine start")))
        first.close()
        let second = LegacyProseSink(url: url)
        second.write(RecordedEvent(t: 30.89, at: Date(), kind: .raw("=== engine stop")))
        second.close()
        let contents = try String(contentsOf: url, encoding: .utf8)
        #expect(contents == "    5.38 === engine start\n   30.89 === engine stop\n")
    }

    @Test("a file over 2 MB is deleted on open; one under is kept")
    func rotatesByDeletion() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: UInt8(ascii: "x"), count: LegacyProseSink.rotationThresholdBytes + 1)
            .write(to: url)
        let sink = LegacyProseSink(url: url)
        sink.write(RecordedEvent(t: 0, at: Date(), kind: .raw("fresh")))
        sink.close()
        #expect(try String(contentsOf: url, encoding: .utf8) == "    0.00 fresh\n")

        try Data(repeating: UInt8(ascii: "y"), count: LegacyProseSink.rotationThresholdBytes)
            .write(to: url)
        let kept = LegacyProseSink(url: url)
        kept.write(RecordedEvent(t: 0, at: Date(), kind: .raw("kept")))
        kept.close()
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int
        #expect(size == LegacyProseSink.rotationThresholdBytes + "    0.00 kept\n".utf8.count)
    }

    @Test("writes after close are dropped, not crashes")
    func writeAfterCloseIsNoOp() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let sink = LegacyProseSink(url: url)
        sink.close()
        sink.write(RecordedEvent(t: 1, at: Date(), kind: .raw("late")))
        #expect(try String(contentsOf: url, encoding: .utf8) == "")
    }

    @Test("an unopenable path costs nothing: writes are dropped, not raised")
    func unopenablePathIsHarmless() throws {
        // The parent "directory" is a regular file, so neither the folder nor
        // the file can be created.
        let blocker = tempURL().deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: blocker) }
        try Data("not a folder".utf8).write(to: blocker)
        let sink = LegacyProseSink(url: blocker.appendingPathComponent("engine-debug.log"))
        sink.write(RecordedEvent(t: 1, at: Date(), kind: .raw("dropped")))
        sink.write(RecordedEvent(t: 2, at: Date(), kind: .engineStop))
        sink.close()
        #expect(try Data(contentsOf: blocker) == Data("not a folder".utf8))
    }

    @Test("a write that fails after a good open is dropped, not raised (EPIPE standing in for a full disk)")
    func failedWriteIsDropped() async {
        await #expect(processExitsWith: .success) {
            let sink = LegacyProseSink(url: BrokenPipe.url())
            sink.write(RecordedEvent(t: 1, at: Date(), kind: .raw("dropped")))
            sink.write(RecordedEvent(t: 2, at: Date(), kind: .engineStop))
            sink.close()
        }
    }
}
