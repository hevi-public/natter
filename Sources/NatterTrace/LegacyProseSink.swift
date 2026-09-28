import Foundation
import Synchronization

/// Renders today's prose log, byte for byte: `"%8.2f <text>\n"` per event.
/// Until PR 8.5 `scripts/verify-*.sh` grepped these lines directly (and
/// `verify-thinking.sh` did awk arithmetic on the stamp column); the probes
/// now read the JSONL trace instead (`scripts/lib/trace.sh`), and this sink
/// stays on only because a human still opens the file — `natter trace
/// timeline` renders any JSONL trace back through this exact formatter
/// (`FlightRecorder.legacyLine`), so the two are never two implementations of
/// the same idea (ADR 0006).
///
/// Opening mirrors what `ChatEngine.openDebugLog` did before PR 0.3 (verified
/// against ChatEngine.swift:696–724 at commit 856405a, 2026-09-12): create the
/// parent directory, DELETE the file if it is over 2 MB (rotation by deletion
/// is why a probe must own its recorder outright — `TraceConfig`), create it
/// if missing, open for writing and seek to the end. A failed open leaves the
/// sink silent rather than failing the engine, as before. A failed write (a
/// full disk) is dropped too: `FileHandle.write(_:)` would throw an
/// Objective-C exception Swift cannot catch (natter#200 review, F2).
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
        handle.withLock { try? $0?.write(contentsOf: Data(line.utf8)) }
    }

    public func close() {
        handle.withLock { handle in
            try? handle?.close()
            handle = nil
        }
    }
}
