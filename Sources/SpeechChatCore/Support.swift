import Foundation
import NatterSupport

/// Error type shared by the core pipeline and the CLI. Moved to NatterSupport
/// in PR 1.1 (plan §3 Phase 1); kept as a typealias here because it is part
/// of the public surface used by speechtest and SpeechChatApp.
public typealias CLIError = NatterSupport.CLIError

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
