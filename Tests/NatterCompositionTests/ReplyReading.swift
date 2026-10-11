import Foundation
import SwiftUI
@testable import NatterApp

/// One run of what a reply's bubble shows, as a reader would see it (natter#188).
struct ShownRun: Equatable {
    var text: String
    var link: URL?
    var intent: InlinePresentationIntent?
    /// Set in the secondary colour: a link's note, a quote's mark.
    var isSecondary: Bool
}

/// A link as the bubble would offer it: what it says, where it goes, and the
/// note set after it.
struct ShownLink: Equatable {
    var label: String
    var url: URL
    /// The note's text without its brackets, or nil when none follows.
    var note: String?
}

/// A fixed-seed generator, so a failing random case can be run again.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Reads a reply's rendering back from the `AttributedString`s the bubble's
/// `Text` is given, so a test sees what the reader would and not what the
/// parser said.
enum ReplyReading {
    static func runs(_ text: AttributedString) -> [ShownRun] {
        text.runs.map {
            ShownRun(
                text: String(text[$0.range].characters),
                link: $0.link,
                intent: $0.inlinePresentationIntent,
                isSecondary: $0.foregroundColor == .secondary
            )
        }
    }

    static func textSegments(_ reply: String) -> [AttributedString] {
        ReplyMarkdown.segments(for: reply).compactMap {
            if case .text(let text) = $0 { text } else { nil }
        }
    }

    /// Every run of every text segment, in order.
    static func textRuns(_ reply: String) -> [ShownRun] {
        textSegments(reply).flatMap(runs)
    }

    /// The reply's characters in the order they are laid out: text, code
    /// verbatim, and a rule as "---".
    static func shown(_ reply: String) -> String {
        ReplyMarkdown.segments(for: reply).map {
            switch $0 {
            case .text(let text): String(text.characters)
            case .code(let code): code
            case .rule: "---"
            }
        }.joined(separator: "\n")
    }

    /// The links the bubble would make clickable, each with its note.
    static func links(_ reply: String) -> [ShownLink] {
        var links: [ShownLink] = []
        for text in textSegments(reply) {
            let runs = runs(text)
            for (index, run) in runs.enumerated() {
                guard let url = run.link else { continue }
                var note: String?
                if runs.indices.contains(index + 1), runs[index + 1].isSecondary, runs[index + 1].link == nil,
                   runs[index + 1].text.hasPrefix(" ("), runs[index + 1].text.hasSuffix(")") {
                    note = String(runs[index + 1].text.dropFirst(2).dropLast())
                }
                links.append(ShownLink(label: run.text, url: url, note: note))
            }
        }
        return links
    }
}
