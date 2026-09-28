import Foundation
import Synchronization

/// One JSON object per line, appended to a path the caller chose. Off unless
/// `TraceConfig.jsonlURL` is set; never rotated — a live trace file is never
/// deleted (ADR 0006). Per-session file naming and retention arrive with the
/// `JSONLFileSink` of the verification design §2.2; this is the minimal sink
/// the migration needs so the typed stream can be inspected at all.
///
/// A failed open leaves the sink silent, and a failed write (a full disk) is
/// dropped, not raised: `FileHandle.write(_:)` would throw an Objective-C
/// exception Swift cannot catch and take the app down (natter#200 review, F2).
public final class JSONLSink: TraceSink {
    private let handle: Mutex<FileHandle?>
    private let encoder: JSONEncoder

    /// Shared by the sink and the round-trip tests, so both agree on the
    /// date format (ISO 8601 with fractional seconds, millisecond precision).
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Self.isoString(date))
        }
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            do {
                return try Self.dateStyle.parse(text)
            } catch {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: decoder.codingPath,
                    debugDescription: "not an ISO 8601 date: \(text)"))
            }
        }
        return decoder
    }

    private static let dateStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// The style TRUNCATES the fraction, and a Date meant as `.040` is usually
    /// stored a hair under it, so unbiased formatting writes `.039`. Half a
    /// millisecond of bias turns truncation into rounding (measured on
    /// Swift 6.2.3, 2026-09-12: `1_756_204_816.040` formatted as `…16.039Z`).
    private static func isoString(_ date: Date) -> String {
        date.addingTimeInterval(0.0005).formatted(dateStyle)
    }

    /// The nearest instant this sink can write and read back identically:
    /// millisecond precision. Tests build expected dates on this grid so an
    /// encode → decode comparison is exact rather than "within a millisecond".
    public static func millisecondGrid(_ date: Date) -> Date {
        // The string is the ground truth, so parsing it is the definition.
        (try? dateStyle.parse(isoString(date))) ?? date
    }

    public init(url: URL) {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let opened = try? FileHandle(forWritingTo: url)
        _ = try? opened?.seekToEnd()
        handle = Mutex(opened)
        encoder = Self.makeEncoder()
    }

    public func write(_ event: RecordedEvent) {
        guard var data = try? encoder.encode(event) else { return }
        data.append(UInt8(ascii: "\n"))
        handle.withLock { try? $0?.write(contentsOf: data) }
    }

    public func close() {
        handle.withLock { handle in
            try? handle?.close()
            handle = nil
        }
    }
}
