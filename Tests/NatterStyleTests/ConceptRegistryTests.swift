import AppKit
@testable import NatterStyle
import Testing

// The symbol registry, checked against the symbols the OS ships. A name SwiftUI does not
// know draws as NOTHING and says nothing: found 2026-10-10, `ear.slash` (QuickConfigBar's
// barge-in-off icon) is not an SF Symbol on macOS 27.0.1, and renders as an empty icon
// slot. `glyphsExist` is why such a name cannot be registered.

/// The glyph and the kind of every concept a surface draws today, as literals. Read at 72a1d02
/// (2026-10-10), except `approvalPending`: a waiting approval is a live state, and filled means
/// acting now (ADR 0022, Decided 1), so since iteration 2 it is the filled lock, on both
/// surfaces that draw it through the registry (the status capsule and the approval card).
/// Where a surface draws two glyphs for one concept (the hold-to-talk label shows `mic` for
/// "muted", the tap button `mic.slash`), the one the registry keeps is the one listed here.
/// The approval card's three buttons draw `allowOnce`, `approvalAllowed` and `approvalDenied`
/// since iteration 2 (the audit's F9, 2026-10-10); the two shields are idle states (outcomes),
/// so they stay outlines even on a button.
/// Since iteration 2b (2026-10-11) the settings sheet's section headers draw `voice`, `timing`,
/// `auditoryCues`, `reach` and `toolPermissions`, and the sidebar's context menu draws `rename`,
/// `nameAutomatically` and `delete` (rows at the end). Microphone, Barge-in and Model reuse `micMode`,
/// `bargeIn` and `model` above. The headers are settings, so outlines; the menu's items are commands,
/// so filled where a filled form exists: `trash.fill` is, `pencil` and `sparkles` have none.
/// `display` (ChatView's toolbar, the audit's F4) and `newChat` (the empty state, F11) were added on
/// 2026-10-11: `display` is a filled command because `rectangle.on.rectangle.angled.fill` exists, and
/// `newChat` an outline because `square.and.pencil` has none.
/// `sessionNotes` (the settings sheet's Session notes header) was added on 2026-12-15: a header is a
/// setting, so an outline.
let glyphsDrawnToday: [(Concept, String, Concept.Kind)] = [
    (.start, "play.fill", .command), (.stop, "stop.fill", .command),
    (.interrupt, "hand.raised.fill", .command), (.send, "arrow.up", .command),
    (.allowOnce, "checkmark", .command),
    (.micOpen, "mic.fill", .liveState), (.statusListening, "waveform", .liveState),
    (.statusSpeaking, "waveform.circle.fill", .liveState),
    (.statusFailed, "exclamationmark.triangle.fill", .liveState),
    (.approvalPending, "lock.badge.clock.fill", .liveState),
    (.micMuted, "mic.slash", .idleState), (.statusIdle, "moon.zzz", .idleState),
    (.approvalAllowed, "checkmark.shield", .idleState), (.approvalDenied, "xmark.shield", .idleState),
    (.micMode, "mic", .setting), (.bargeIn, "ear", .setting), (.model, "cpu", .setting),
    (.capability, "shield.lefthalf.filled", .setting), (.workspaceFolder, "folder", .setting),
    (.voice, "waveform.circle", .setting), (.timing, "timer", .setting),
    (.auditoryCues, "speaker.wave.2", .setting), (.reach, "folder.badge.gearshape", .setting),
    (.toolPermissions, "lock.shield", .setting),
    (.rename, "pencil", .command), (.nameAutomatically, "sparkles", .command),
    (.delete, "trash.fill", .command),
    (.display, "rectangle.on.rectangle.angled.fill", .command),
    (.newChat, "square.and.pencil", .command),
    (.sessionNotes, "note.text", .setting),
]

/// The concepts drawn with an overlay laid over their glyph: concept, glyph, overlay, kind.
/// `ear.badge.xmark` and `ear.slash` do not exist and nothing else in the OS's ear family means
/// "off" (checked 2026-10-10), hence the slash laid over `ear`. QuickConfigBar's barge-in picker
/// draws it since iteration 2, through `Label(_:concept:)` and `ConceptIcon`.
let glyphsOverlaid: [(Concept, String, Concept.Overlay, Concept.Kind)] = [
    (.bargeInOff, "ear", .slash, .setting),
]

/// The concepts decided on 2026-10-10 (ADR 0022, "Decided") and registered ahead of any view
/// that draws their registry glyph: concept, glyph, overlay, kind. Kept apart from
/// `glyphsDrawnToday` so the registry never claims that a surface draws a glyph nobody draws
/// yet. `sendNow` is the filled arrow, but ControlsBar still draws its own `arrow.up.circle`.
let glyphsDecided: [(Concept, String, Concept.Overlay?, Concept.Kind)] = [
    (.sendNow, "arrow.up.circle.fill", nil, .command),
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
    @Test("every concept has a drawing of its own: no glyph is empty, and no two concepts share a glyph and an overlay")
    func drawingsAreUnique() {
        #expect(Concept.allCases.allSatisfy { !$0.glyph.isEmpty })
        let drawings = Concept.allCases.map { "\($0.glyph) + \($0.overlay.map { "\($0)" } ?? "none")" }
        #expect(Set(drawings).count == drawings.count)
    }

    @Test("every glyph is a symbol the OS ships: an unknown name draws as nothing, silently",
          .enabled(if: symbolSetAvailable, Comment(rawValue: needsSymbolSet)))
    func glyphsExist() {
        for concept in Concept.allCases {
            #expect(isSymbol(concept.glyph), "\(concept) -> \(concept.glyph)")
        }
    }

    @Test("the three tables, glyphs drawn today, glyphs drawn with an overlay and concepts decided since, hold exactly one row per concept between them, so a new concept cannot go unchecked")
    func tablesCoverConcepts() {
        let covered = glyphsDrawnToday.map(\.0) + glyphsOverlaid.map(\.0) + glyphsDecided.map(\.0)
        #expect(covered.count == Concept.allCases.count)
        #expect(Set(covered) == Set(Concept.allCases))
    }

    @Test("the registry keeps the glyph and the kind each surface draws today, with no overlay", arguments: glyphsDrawnToday)
    func reproducesToday(concept: Concept, glyph: String, kind: Concept.Kind) {
        #expect(concept.glyph == glyph)
        #expect(concept.kind == kind)
        #expect(concept.overlay == nil)
    }

    @Test("barge-in off is `ear` with a slash laid over it, and the only concept with an overlay", arguments: glyphsOverlaid)
    func reproducesOverlaid(concept: Concept, glyph: String, overlay: Concept.Overlay, kind: Concept.Kind) {
        #expect(concept.glyph == glyph)
        #expect(concept.overlay == overlay)
        #expect(concept.kind == kind)
        #expect(Concept.allCases.filter { $0.overlay != nil } == glyphsOverlaid.map(\.0))
    }

    @Test("the registry holds the glyph, overlay and kind decided for each concept not yet drawn", arguments: glyphsDecided)
    func reproducesDecided(concept: Concept, glyph: String, overlay: Concept.Overlay?, kind: Concept.Kind) {
        #expect(concept.glyph == glyph)
        #expect(concept.overlay == overlay)
        #expect(concept.kind == kind)
    }

    @Test("the concepts marked not yet drawn are exactly the decided table")
    func notYetDrawnIsTheDecidedTable() {
        #expect(Concept.notYetDrawn == Set(glyphsDecided.map(\.0)))
    }

    @Test("filled means acting now: a command or a live state is filled where a filled form exists, an idle state or a setting is an outline, and the exceptions are exactly the pinned ones",
          .enabled(if: symbolSetAvailable, Comment(rawValue: needsSymbolSet)))
    func fillRule() {
        var violators: Set<Concept> = []
        for concept in Concept.allCases {
            let glyph = concept.glyph
            let isFilled = glyph.hasSuffix(".fill")
            switch concept.kind {
            case .command, .liveState:
                if !isFilled, isSymbol(glyph + ".fill") { violators.insert(concept) }
            case .idleState, .setting:
                if isFilled { violators.insert(concept) }
            }
        }
        #expect(violators == Concept.formDeviations)
    }

    @Test("the fill rule has no exceptions: sendNow and approvalPending were the last two, and iteration 2 flipped them")
    func noFormDeviations() {
        #expect(Concept.formDeviations.isEmpty)
    }

    @Test("every kind of concept is in use, so the fill rule has something to say about each")
    func everyKindIsUsed() {
        #expect(Set(Concept.allCases.map(\.kind)) == [.command, .liveState, .idleState, .setting])
    }

    @Test("the Voice setting is the outline of the speaking status's glyph: filled while a reply is spoken, an outline where it is only a setting")
    func voiceIsTheOutlineOfSpeaking() {
        #expect(Concept.statusSpeaking.glyph == Concept.voice.glyph + ".fill")
        #expect(Concept.statusSpeaking.kind == .liveState)
        #expect(Concept.voice.kind == .setting)
    }
}
