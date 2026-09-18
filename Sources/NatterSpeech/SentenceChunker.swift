import Foundation

/// Splits a streaming reply into speakable sentences, and strips the markup
/// a TTS engine would otherwise read out loud. Moved from
/// SpeechChatCore/Support.swift in PR 4.1 (plan §3 Phase 4), verbatim, as a
/// namespace instead of two bare free functions — the shape the reply chunker in
/// `NatterClient.VoiceClient` calls across the module boundary.
public enum SentenceChunker {
    /// Removes complete sentences from the front of the buffer and returns them.
    /// A sentence ends at . ! ? followed by whitespace (so "3.5" survives), or at
    /// a newline. Trailing text without a terminator stays in the buffer.
    public static func extractSentences(from buffer: inout String) -> [String] {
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
    public static func cleanForSpeech(_ text: String) -> String {
        text.replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "#", with: "")
            .trimmingCharacters(in: .whitespaces)
    }
}
