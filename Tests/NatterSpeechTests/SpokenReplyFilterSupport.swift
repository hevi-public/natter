import Foundation
import NatterSpeech
import Testing

/// Drives a `SpokenReplyFilter` the way the reply path does and holds every
/// property the filter's tests share: where its output came from, and that it
/// does not matter how the text was cut into deltas.
enum FilterHarness {
    /// Feeds each delta, in order, then ends the block.
    static func run(_ deltas: [String]) -> [SpokenPiece] {
        var filter = SpokenReplyFilter()
        var pieces: [SpokenPiece] = []
        for delta in deltas { pieces += filter.feed(delta) }
        pieces += filter.flush()
        return pieces
    }

    static func run(_ text: String) -> [SpokenPiece] { run([text]) }

    static func spoken(_ pieces: [SpokenPiece]) -> String { pieces.map(\.text).joined() }

    static func spoken(_ text: String) -> String { spoken(run(text)) }

    /// `text` cut before the scalars numbered in `cuts`. Scalars, not
    /// `Character`s: a real delta can end between a ZWJ and the emoji it joins,
    /// or between `\r` and `\n`.
    static func deltas(of text: String, cuts: [Int]) -> [String] {
        let scalars = Array(text.unicodeScalars)
        let points = ([0] + cuts.sorted().filter { $0 > 0 && $0 < scalars.count } + [scalars.count])
        return zip(points, points.dropFirst()).map { start, end in
            var piece = String.UnicodeScalarView()
            piece.append(contentsOf: scalars[start..<end])
            return String(piece)
        }
    }

    /// Adjacent pieces of one source whose ranges touch are one piece: how a
    /// split feed legitimately differs from a whole one, and the form two feeds
    /// are compared in.
    static func canonical(_ pieces: [SpokenPiece]) -> [SpokenPiece] {
        var merged: [SpokenPiece] = []
        for piece in pieces {
            if var last = merged.last, last.source == piece.source,
               !last.rawRange.isEmpty, !piece.rawRange.isEmpty,
               last.rawRange.upperBound == piece.rawRange.lowerBound {
                last.text += piece.text
                last.rawRange = last.rawRange.lowerBound..<piece.rawRange.upperBound
                merged[merged.count - 1] = last
            } else {
                merged.append(piece)
            }
        }
        return merged
    }

    // MARK: ranges

    /// What is wrong with where `pieces` say they came from, as sentences. For a
    /// piece with a range, the raw text at the range is the piece's text, scalar
    /// for scalar in UTF-16; a piece without one is the one newline the filter
    /// makes up. Ranges never go backwards or overlap.
    static func rangeProblems(_ pieces: [SpokenPiece], in raw: String) -> [String] {
        let units = Array(raw.utf16)
        var problems: [String] = []
        var floor = 0
        for piece in pieces {
            if piece.rawRange.isEmpty {
                if piece.text != "\n" { problems.append("an empty range for \(piece.text.debugDescription)") }
                if piece.rawRange.lowerBound < floor {
                    problems.append("a made-up newline at \(piece.rawRange.lowerBound), behind the text before it (\(floor))")
                }
                continue
            }
            guard piece.rawRange.lowerBound >= floor, piece.rawRange.upperBound <= units.count else {
                problems.append("\(piece.rawRange) of \(piece.text.debugDescription) overlaps or leaves the text")
                continue
            }
            floor = piece.rawRange.upperBound
            let rawText = Array(units[piece.rawRange])
            if rawText != Array(piece.text.utf16) {
                problems.append("\(piece.text.debugDescription) is not the raw text at \(piece.rawRange): "
                    + "\(String(decoding: rawText, as: UTF16.self).debugDescription)")
            }
        }
        return problems
    }

    // MARK: streaming

    /// Where feeding `text` in other ways gives something other than `whole`,
    /// as sentences: cut at every scalar, a scalar at a time, and at a
    /// few seeded random sets of cut points.
    static func splitProblems(_ text: String, whole: [SpokenPiece]) -> [String] {
        let count = text.unicodeScalars.count
        let expected = canonical(whole)
        var problems: [String] = []
        func check(_ label: String, _ cuts: [Int]) {
            let got = canonical(run(deltas(of: text, cuts: cuts)))
            if got != expected { problems.append("\(label): \(got) instead of \(expected)") }
        }
        // Every cut, up to a length where that is slow; past it every few, and the
        // random sets below cover the rest.
        for cut in stride(from: 0, through: count, by: count > 120 ? 5 : 1) { check("cut at \(cut)", [cut]) }
        check("one scalar at a time", Array(0..<count))
        var random = SeededGenerator(seed: stableSeed(of: text))
        for round in 0..<8 {
            let cuts = (0..<Int.random(in: 1...max(1, count / 2), using: &random))
                .map { _ in Int.random(in: 0...max(0, count), using: &random) }
            check("random cuts \(round) \(cuts.sorted())", cuts)
        }
        return problems
    }
}

/// Checks `input` speaks `expected`, then that every way of cutting it into
/// deltas speaks the same, from the same places, and that every piece's range
/// is the raw text it claims to be.
func expectSpoken(
    _ input: String, _ expected: String, sourceLocation: SourceLocation = #_sourceLocation
) {
    let whole = FilterHarness.run(input)
    #expect(FilterHarness.spoken(whole) == expected, sourceLocation: sourceLocation)
    expectSound(input, whole: whole, sourceLocation: sourceLocation)
}

/// The two properties every input must have, whatever it speaks.
func expectSound(
    _ input: String, whole: [SpokenPiece]? = nil, sourceLocation: SourceLocation = #_sourceLocation
) {
    let whole = whole ?? FilterHarness.run(input)
    let ranges = FilterHarness.rangeProblems(whole, in: input)
    #expect(ranges.isEmpty, Comment(rawValue: "ranges: \(ranges.prefix(3))"), sourceLocation: sourceLocation)
    let splits = FilterHarness.splitProblems(input, whole: whole)
    #expect(splits.isEmpty, Comment(rawValue: "splits: \(splits.prefix(2))"), sourceLocation: sourceLocation)
}

/// FNV-1a over the UTF-8 bytes. `String.hashValue` differs between runs, which
/// would make a failing split impossible to run twice.
func stableSeed(of text: String) -> UInt64 {
    text.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
}

/// SplitMix64: a seeded stream, so a property test that fails fails the same
/// way twice.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
