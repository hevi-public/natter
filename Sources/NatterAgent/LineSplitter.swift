import Foundation
import Synchronization

/// Cuts a byte stream into newline-delimited lines across chunk boundaries.
///
/// Replaces the `var buffer` the stdout `readabilityHandler` captured before
/// PR 2.2 (`ClaudeStream.swift:162–173` at 1c66354): a mutable local captured
/// by an escaping `@Sendable` closure that Dispatch calls on whichever thread
/// it pleases. Swift 5 allowed it silently; Swift 6 rejects it, and the race
/// was real rather than theoretical — two readability callbacks for one pipe
/// can overlap. Lock-protected for the same reason `TailBuffer` is.
///
/// A chunk may hold no newline (the line continues), several, or end exactly on
/// one; the remainder is kept for the next chunk. Empty lines are returned as
/// empty `Data`, because dropping them here would be a parsing decision and
/// `ClaudeCLIHarness.parse(line:)` already ignores them.
public final class LineSplitter: Sendable {
    private let pending = Mutex(Data())

    public init() {}

    /// The complete lines `chunk` finishes, newline excluded, in order.
    public func push(_ chunk: Data) -> [Data] {
        pending.withLock { buffer in
            buffer.append(chunk)
            var lines: [Data] = []
            while let newline = buffer.firstIndex(of: 0x0A) {
                lines.append(Data(buffer[buffer.startIndex..<newline]))
                buffer = Data(buffer[buffer.index(after: newline)...])
            }
            return lines
        }
    }

    /// Whatever is buffered but not yet terminated. Diagnostics only — the
    /// stream ends with a newline in practice, and a half line is not a line.
    public var partial: Data { pending.withLock { $0 } }
}
