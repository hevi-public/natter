import Foundation
import NatterTrace
import Testing

/// The JSONL shape is a file format: a trace outlives the build that wrote it.
struct JSONLRoundTripTests {
    // On the codec's millisecond grid: the ISO 8601 column carries millisecond
    // precision, so only a date on the grid can come back equal.
    private let at = JSONLSink.millisecondGrid(Date(timeIntervalSince1970: 1_756_204_816.040))

    @Test("an event encodes to one flat object and decodes back equal")
    func encodeDecodeEqual() throws {
        let event = RecordedEvent(t: 16.04, at: at, kind: .raw("perm ASK Bash [a1b2c3d4] touch x"))
        let data = try JSONLSink.makeEncoder().encode(event)
        let back = try JSONLSink.makeDecoder().decode(RecordedEvent.self, from: data)
        #expect(back == event)
    }

    @Test("the line layout is {t, at, kind, data} with kind as the discriminator")
    func lineLayout() throws {
        let event = RecordedEvent(t: 16.04, at: at, kind: .raw("play start"))
        let text = try String(decoding: JSONLSink.makeEncoder().encode(event), as: UTF8.self)
        #expect(text == #"{"at":"2025-08-26T10:40:16.040Z","data":{"text":"play start"},"kind":"raw","t":16.04}"#)
    }

    @Test("a date just under a millisecond boundary is written rounded, not truncated")
    func fractionRounds() throws {
        let event = RecordedEvent(t: 0, at: Date(timeIntervalSince1970: 1_756_204_816.040), kind: .raw("x"))
        let text = try String(decoding: JSONLSink.makeEncoder().encode(event), as: UTF8.self)
        #expect(text.contains(#""at":"2025-08-26T10:40:16.040Z""#))
    }

    @Test("an unknown kind is a decoding error, not a silent .raw")
    func unknownKindFails() {
        let text = #"{"at":"2025-08-26T10:40:16.040Z","data":{},"kind":"no.such.kind","t":1}"#
        #expect(throws: DecodingError.self) {
            try JSONLSink.makeDecoder().decode(RecordedEvent.self, from: Data(text.utf8))
        }
    }

    @Test("the file sink writes one object per line and appends across opens")
    func fileSinkAppendsLines() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("natter-jsonl-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("events.jsonl")
        let a = RecordedEvent(t: 1, at: at, kind: .raw("one"))
        let b = RecordedEvent(t: 2, at: JSONLSink.millisecondGrid(at.addingTimeInterval(1)), kind: .raw("two"))
        let first = JSONLSink(url: url)
        first.write(a)
        first.close()
        let second = JSONLSink(url: url)
        second.write(b)
        second.close()
        let lines = try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: true)
        let decoder = JSONLSink.makeDecoder()
        let back = try lines.map { try decoder.decode(RecordedEvent.self, from: Data($0.utf8)) }
        #expect(back == [a, b])
    }
}

/// A trace file that cannot be written costs the session nothing.
struct JSONLSinkFileTests {
    @Test("an unopenable path costs nothing: writes are dropped, not raised")
    func unopenablePathIsHarmless() throws {
        // The parent "directory" is a regular file, so neither the folder nor
        // the file can be created.
        let blocker = FileManager.default.temporaryDirectory
            .appendingPathComponent("natter-jsonl-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: blocker) }
        try Data("not a folder".utf8).write(to: blocker)
        let sink = JSONLSink(url: blocker.appendingPathComponent("events.jsonl"))
        sink.write(RecordedEvent(t: 1, at: Date(), kind: .raw("dropped")))
        sink.write(RecordedEvent(t: 2, at: Date(), kind: .engineStop))
        sink.close()
        #expect(try Data(contentsOf: blocker) == Data("not a folder".utf8))
    }

    @Test("a write that fails after a good open is dropped, not raised (EPIPE standing in for a full disk)")
    func failedWriteIsDropped() async {
        await #expect(processExitsWith: .success) {
            let sink = JSONLSink(url: BrokenPipe.url())
            sink.write(RecordedEvent(t: 1, at: Date(), kind: .raw("dropped")))
            sink.write(RecordedEvent(t: 2, at: Date(), kind: .engineStop))
            sink.close()
        }
    }
}
