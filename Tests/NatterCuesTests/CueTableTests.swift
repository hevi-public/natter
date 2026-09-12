import NatterCues
import Testing

/// Characterization test over `Earcons.sound(for:)`: pins the system sound
/// name and volume each `Cue` maps to, so a retune shows up as a deliberate
/// diff in review rather than an unnoticed drift (the table's own reasoning
/// for its choices lives in Earcons.swift, next to the switch). Enumerated
/// via the leaf enums' `CaseIterable` conformance (added in PR 1.2 as a pure
/// addition — the cases themselves are unchanged) so a new case is exercised
/// automatically, and the exhaustive `switch` inside each test body means a
/// case with no expectation yet fails to compile rather than being skipped
/// silently.
struct CueTableTests {
    @Test("session cues map to their fixed system sound and volume", arguments: Earcons.Cue.Session.allCases)
    func sessionCueSounds(_ session: Earcons.Cue.Session) {
        let (name, volume) = Earcons.sound(for: .session(session))
        let expected: (name: String, volume: Float)
        switch session {
        case .ready: expected = ("Bottle", 0.35)
        case .failure: expected = ("Basso", 0.7)
        case .recovered: expected = ("Purr", 0.5)
        }
        #expect(name == expected.name)
        #expect(volume == expected.volume)
    }

    @Test("turn cues map to their fixed system sound and volume", arguments: Earcons.Cue.Turn.allCases)
    func turnCueSounds(_ turn: Earcons.Cue.Turn) {
        let (name, volume) = Earcons.sound(for: .turn(turn))
        let expected: (name: String, volume: Float)
        switch turn {
        case .sent: expected = ("Pop", 0.35)
        case .working: expected = ("Blow", 0.1)
        case .workingLate: expected = ("Sosumi", 0.3)
        case .replyDone: expected = ("Tink", 0.3)
        }
        #expect(name == expected.name)
        #expect(volume == expected.volume)
    }

    @Test("approval cues map to their fixed system sound and volume", arguments: Earcons.Cue.Approval.allCases)
    func approvalCueSounds(_ approval: Earcons.Cue.Approval) {
        let (name, volume) = Earcons.sound(for: .approval(approval))
        let expected: (name: String, volume: Float)
        switch approval {
        case .requested: expected = ("Submarine", 0.5)
        case .waiting: expected = ("Ping", 0.2)
        case .granted: expected = ("Glass", 0.4)
        case .denied: expected = ("Funk", 0.4)
        }
        #expect(name == expected.name)
        #expect(volume == expected.volume)
    }

    @Test("every cue case is covered by exactly one of the three families")
    func everyCaseEnumerated() {
        let all: [Earcons.Cue] =
            Earcons.Cue.Session.allCases.map(Earcons.Cue.session)
            + Earcons.Cue.Turn.allCases.map(Earcons.Cue.turn)
            + Earcons.Cue.Approval.allCases.map(Earcons.Cue.approval)
        #expect(all.count == 11)
    }
}
