import Foundation

/// One sentence of a reply as it is queued for speech, and where it came from
/// (natter#135, ADR 0021 decision 7).
public struct SpokenSentence: Sendable, Equatable {
    /// What is spoken, before `cleanForSpeech`: exactly what the reply path
    /// queued before natter#135.
    public var text: String
    /// The span of the raw text the sentence's pieces came from, in UTF-16 units
    /// from the start of the content block (`SpokenPiece.rawRange`'s unit). Nil
    /// only for a sentence made of nothing but the newlines the filter adds,
    /// which is never one, since those are trimmed.
    public var rawRange: Range<Int>?
    /// `.prose`, or `.say(narrates:)` for narration. The filter puts a newline
    /// between the two, so a sentence is never part of each.
    public var source: SpokenPiece.Source

    public init(text: String, rawRange: Range<Int>?, source: SpokenPiece.Source) {
        self.text = text
        self.rawRange = rawRange
        self.source = source
    }
}

/// The reply path's sentence buffer, keeping what `SpokenReplyFilter` said about
/// each piece (natter#135). Its `text` is exactly the string `VoiceClient` used to
/// keep, and its sentences are `SentenceChunker`'s cut of it, so nothing spoken
/// changes; what it adds is each sentence's raw range, the span of the pieces it
/// covers, taken from the filter rather than worked out again.
public struct SpokenSentenceBuffer: Sendable {
    /// One piece's share of `text`: its UTF-16 length there, and where its first
    /// unit came from (nil for a newline the filter added).
    private struct Span: Sendable {
        var length: Int
        var rawStart: Int?
        var source: SpokenPiece.Source
    }

    /// What has been released and not yet cut into sentences.
    public private(set) var text = ""
    /// `text`, piece by piece, in order: the lengths add up to `text.utf16.count`.
    private var spans: [Span] = []

    public init() {}

    public mutating func append(_ pieces: [SpokenPiece]) {
        for piece in pieces where !piece.text.isEmpty {
            text += piece.text
            spans.append(Span(
                length: piece.text.utf16.count,
                rawStart: piece.rawRange.isEmpty ? nil : piece.rawRange.lowerBound,
                source: piece.source))
        }
    }

    /// The complete sentences at the front, cut as `SentenceChunker.extractSentences`
    /// cuts them.
    public mutating func takeSentences() -> [SpokenSentence] {
        let before = text.utf16.count
        let cut = SentenceChunker.cutSentences(from: &text)
        let sentences = cut.map { sentence(text: $0.text, at: $0.range) }
        dropFront(before - text.utf16.count)
        return sentences
    }

    /// What is left, trimmed, as the one last sentence a block ends with; nil when
    /// that is blank. Empties the buffer.
    public mutating func takeRest() -> SpokenSentence? {
        defer { removeAll() }
        let rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rest.isEmpty else { return nil }
        let start = SentenceChunker.leadingWhitespaceLength(text[...])
        return sentence(text: rest, at: start..<start + rest.utf16.count)
    }

    public mutating func removeAll() {
        text = ""
        spans = []
    }

    /// The raw span of the pieces under `range` of `text`.
    private func sentence(text sentence: String, at range: Range<Int>) -> SpokenSentence {
        var raw: Range<Int>?
        var source: SpokenPiece.Source?
        var position = 0
        for span in spans {
            defer { position += span.length }
            let low = max(range.lowerBound, position)
            let high = min(range.upperBound, position + span.length)
            guard low < high else {
                if position >= range.upperBound { break }
                continue
            }
            guard let rawStart = span.rawStart else { continue }
            let piece = (rawStart + low - position)..<(rawStart + high - position)
            raw = raw.map { min($0.lowerBound, piece.lowerBound)..<max($0.upperBound, piece.upperBound) } ?? piece
            if source == nil { source = span.source }
        }
        return SpokenSentence(text: sentence, rawRange: raw, source: source ?? .prose)
    }

    /// Forgets the first `count` UTF-16 units of the spans, as `text` already has.
    private mutating func dropFront(_ count: Int) {
        var left = count
        var first = 0
        while first < spans.count, left > 0 {
            if spans[first].length <= left {
                left -= spans[first].length
                first += 1
            } else {
                spans[first].length -= left
                spans[first].rawStart = spans[first].rawStart.map { $0 + left }
                left = 0
            }
        }
        spans.removeFirst(first)
    }
}
