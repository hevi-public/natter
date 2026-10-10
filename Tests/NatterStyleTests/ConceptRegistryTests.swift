import AppKit
@testable import NatterStyle
import Testing

// The symbol registry, checked against the symbols the OS ships. A name SwiftUI does not
// know draws as NOTHING and says nothing: found 2026-10-10, `ear.slash` (QuickConfigBar's
// barge-in-off icon) is not an SF Symbol on macOS 27.0.1, and renders as an empty icon
// slot. `glyphsExist` is why such a name cannot be registered.

/// The glyphs the reference surfaces draw today, as literals, read at 72a1d02 (2026-10-10).
/// Where a surface draws two glyphs for one concept (the hold-to-talk label shows `mic` for
/// "muted", the tap button `mic.slash`), the one the registry keeps is the one listed here.
let glyphsDrawnToday: [(Concept, String)] = [
    (.start, "play.fill"), (.stop, "stop.fill"), (.interrupt, "hand.raised.fill"),
    (.sendNow, "arrow.up.circle"), (.send, "arrow.up"),
    (.micOpen, "mic.fill"), (.micMuted, "mic.slash"),
    (.statusIdle, "moon.zzz"), (.statusListening, "waveform"),
    (.statusSpeaking, "waveform.circle.fill"), (.statusFailed, "exclamationmark.triangle.fill"),
    (.approvalPending, "lock.badge.clock"),
    (.micMode, "mic"), (.bargeIn, "ear"), (.model, "cpu"),
    (.capability, "shield.lefthalf.filled"), (.workspaceFolder, "folder"),
]

private func isSymbol(_ name: String) -> Bool {
    NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
}

/// Whether this process can ask the OS about symbols at all: `star` is in every release of the
/// set. Where it cannot (a headless runner with no symbol set), the two tests that need the OS
/// are skipped with this reason, the way the repo's capability tags skip, instead of failing
/// on a question that cannot be answered.
private let symbolSetAvailable = isSymbol("star")
private let needsSymbolSet = "the system symbol set cannot be queried in this process"

struct ConceptRegistryTests {
    @Test("every concept has a glyph of its own: none is empty and no two concepts share one")
    func glyphsAreUnique() {
        let glyphs = Concept.allCases.map(\.glyph)
        #expect(glyphs.allSatisfy { !$0.isEmpty })
        #expect(Set(glyphs).count == glyphs.count)
    }

    @Test("every glyph is a symbol the OS ships: an unknown name draws as nothing, silently",
          .enabled(if: symbolSetAvailable, Comment(rawValue: needsSymbolSet)))
    func glyphsExist() {
        for concept in Concept.allCases {
            #expect(isSymbol(concept.glyph), "\(concept) -> \(concept.glyph)")
        }
    }

    @Test("the table of glyphs drawn today has exactly one row per concept, so a new concept cannot go unchecked")
    func todayCoversConcepts() {
        let covered = glyphsDrawnToday.map(\.0)
        #expect(covered.count == Concept.allCases.count)
        #expect(Set(covered) == Set(Concept.allCases))
    }

    @Test("the registry keeps the glyph each reference surface draws today", arguments: glyphsDrawnToday)
    func reproducesToday(concept: Concept, glyph: String) {
        #expect(concept.glyph == glyph)
    }

    @Test("a command is filled where a filled form exists, a state or setting is an outline, and the exceptions are exactly the pinned ones",
          .enabled(if: symbolSetAvailable, Comment(rawValue: needsSymbolSet)))
    func fillRule() {
        var violators: Set<Concept> = []
        for concept in Concept.allCases {
            let glyph = concept.glyph
            let isFilled = glyph.hasSuffix(".fill")
            switch concept.kind {
            case .command:
                if !isFilled, isSymbol(glyph + ".fill") { violators.insert(concept) }
            case .state, .setting:
                if isFilled { violators.insert(concept) }
            }
        }
        #expect(violators == Concept.formDeviations)
    }

    @Test("every kind of concept is in use, so the fill rule has something to say about each")
    func everyKindIsUsed() {
        #expect(Set(Concept.allCases.map(\.kind)) == [.command, .state, .setting])
    }
}
