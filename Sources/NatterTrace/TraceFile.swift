import Foundation

/// Reading and writing a JSONL trace file as `[RecordedEvent]`. The one place
/// `natter trace` (Sources/natter/TraceCommand.swift) touches the filesystem;
/// everything else in that command's code path is pure over the array this
/// returns, which is what makes it testable here instead of only by hand
/// against a built binary (plan §3 PR 8.5).
public enum TraceFile {
    /// A line that does not decode as a `RecordedEvent`, naming its 1-based
    /// position in the file so `natter trace validate` can point at it.
    public struct LineError: Error, CustomStringConvertible, Sendable {
        public let line: Int
        public let underlying: String
        public var description: String { "line \(line): \(underlying)" }
    }

    /// Every line, decoded, paired with its original JSON text — `query`
    /// prints the original text back so a match is byte-identical to the
    /// source file rather than a re-encoding of it.
    public static func readEventsWithLines(from url: URL) throws -> [(line: String, event: RecordedEvent)] {
        let text = try String(contentsOf: url, encoding: .utf8)
        let decoder = JSONLSink.makeDecoder()
        var out: [(String, RecordedEvent)] = []
        for (index, sub) in text.split(separator: "\n", omittingEmptySubsequences: true).enumerated() {
            let line = String(sub)
            do {
                out.append((line, try decoder.decode(RecordedEvent.self, from: Data(line.utf8))))
            } catch {
                throw LineError(line: index + 1, underlying: String(describing: error))
            }
        }
        return out
    }

    public static func readEvents(from url: URL) throws -> [RecordedEvent] {
        try readEventsWithLines(from: url).map(\.event)
    }

    /// Writes events as one JSON object per line, overwriting `url`.
    public static func write(_ events: [RecordedEvent], to url: URL) throws {
        let encoder = JSONLSink.makeEncoder()
        var out = Data()
        for event in events {
            out.append(try encoder.encode(event))
            out.append(UInt8(ascii: "\n"))
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try out.write(to: url)
    }
}
