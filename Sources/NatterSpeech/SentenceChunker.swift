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
        cutSentences(from: &buffer).map(\.text)
    }

    /// `extractSentences`, also saying where each sentence stood: UTF-16 offsets
    /// into the buffer as it was when called, without the whitespace trimmed off
    /// it. The cut is the same one, so the read-along highlight (natter#135) cannot
    /// make a sentence that speech did not.
    static func cutSentences(from buffer: inout String) -> [(text: String, range: Range<Int>)] {
        var sentences: [(text: String, range: Range<Int>)] = []
        var consumed = 0
        var index = buffer.startIndex
        while index < buffer.endIndex {
            let char = buffer[index]
            let next = buffer.index(after: index)
            let isEnd = char == "\n"
                || (".!?".contains(char) && next < buffer.endIndex && buffer[next].isWhitespace)
            if isEnd {
                let prefix = buffer[..<next]
                let sentence = String(prefix).trimmingCharacters(in: .whitespacesAndNewlines)
                let start = consumed + leadingWhitespaceLength(prefix)
                consumed += prefix.utf16.count
                buffer.removeSubrange(buffer.startIndex..<next)
                index = buffer.startIndex
                if !sentence.isEmpty { sentences.append((sentence, start..<start + sentence.utf16.count)) }
            } else {
                index = next
            }
        }
        return sentences
    }

    /// UTF-16 length of what `trimmingCharacters(in: .whitespacesAndNewlines)`
    /// takes off the front.
    static func leadingWhitespaceLength(_ text: Substring) -> Int {
        var length = 0
        for scalar in text.unicodeScalars {
            guard CharacterSet.whitespacesAndNewlines.contains(scalar) else { break }
            length += scalar.utf16.count
        }
        return length
    }

    /// Strips characters that TTS engines tend to read out loud or stumble on.
    public static func cleanForSpeech(_ text: String) -> String {
        text.replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "#", with: "")
            .trimmingCharacters(in: .whitespaces)
    }
}
