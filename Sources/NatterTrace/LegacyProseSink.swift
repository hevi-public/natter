import Foundation
import Synchronization

/// Renders today's prose log, byte for byte: `"%8.2f <text>\n"` per event.
/// `scripts/verify-*.sh` grep these lines and `verify-thinking.sh` does awk
/// arithmetic on the stamp column, so this output is a contract until Phase 8
/// moves the probes to JSONL (ADR 0006; the vocabulary is pinned by
/// `scripts/check-log-vocabulary.sh`).
///
/// Opening mirrors what `ChatEngine.openDebugLog` did before PR 0.3 (verified
/// against ChatEngine.swift:696–724 at commit 856405a, 2026-09-12): create the
/// parent directory, DELETE the file if it is over 2 MB (rotation by deletion
/// is why a probe must own its recorder outright — `TraceConfig`), create it
/// if missing, open for writing and seek to the end. A failed open leaves the
/// sink silent rather than failing the engine, as before.
public final class LegacyProseSink: TraceSink {
    public static let rotationThresholdBytes = 2_000_000

    private let handle: Mutex<FileHandle?>

    public init(url: URL) {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int,
           size > Self.rotationThresholdBytes {
            try? FileManager.default.removeItem(at: url)
        }
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let opened = try? FileHandle(forWritingTo: url)
        _ = try? opened?.seekToEnd()
        handle = Mutex(opened)
    }

    public func write(_ event: RecordedEvent) {
        let line = FlightRecorder.legacyLine(for: event)
        handle.withLock { $0?.write(Data(line.utf8)) }
    }

    public func close() {
        handle.withLock { handle in
            try? handle?.close()
            handle = nil
        }
    }
}
