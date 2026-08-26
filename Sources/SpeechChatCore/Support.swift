import Foundation

/// Error type shared by the core pipeline and the CLI.
public struct CLIError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Thread-safe interruption counter shared between the event loop and workers.
final class Epoch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func current() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
    func bump() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

/// Thread-safe boolean shared between the event loop and the mic tap: the
/// push-to-talk gate. The tap callback (audio thread) reads it per buffer;
/// the MainActor event loop flips it on press/release.
final class GateFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var open: Bool
    init(open: Bool) { self.open = open }
    func isOpen() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return open
    }
    func set(_ value: Bool) {
        lock.lock()
        defer { lock.unlock() }
        open = value
    }
}

/// Thread-safe box for a value shared between the engine actor and its
/// nonisolated control surface — the Event-stream continuation lives here so
/// sendNow()/micPress()/… can stay synchronous and callable from anywhere.
/// Same pattern as Epoch/GateFlag. (G1)
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
    func set(_ newValue: Value) {
        lock.lock()
        defer { lock.unlock() }
        value = newValue
    }
}

/// Removes complete sentences from the front of the buffer and returns them.
/// A sentence ends at . ! ? followed by whitespace (so "3.5" survives), or at
/// a newline. Trailing text without a terminator stays in the buffer.
func extractSentences(from buffer: inout String) -> [String] {
    var sentences: [String] = []
    var index = buffer.startIndex
    while index < buffer.endIndex {
        let char = buffer[index]
        let next = buffer.index(after: index)
        let isEnd = char == "\n"
            || (".!?".contains(char) && next < buffer.endIndex && buffer[next].isWhitespace)
        if isEnd {
            let sentence = String(buffer[..<next]).trimmingCharacters(in: .whitespacesAndNewlines)
            buffer.removeSubrange(buffer.startIndex..<next)
            index = buffer.startIndex
            if !sentence.isEmpty { sentences.append(sentence) }
        } else {
            index = next
        }
    }
    return sentences
}

/// Strips characters that TTS engines tend to read out loud or stumble on.
func cleanForSpeech(_ text: String) -> String {
    text.replacingOccurrences(of: "*", with: "")
        .replacingOccurrences(of: "`", with: "")
        .replacingOccurrences(of: "#", with: "")
        .trimmingCharacters(in: .whitespaces)
}
