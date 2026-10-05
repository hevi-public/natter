import Foundation
import NatterAgent
import NatterDisplay
import NatterProtocol
import NatterSpeech
import NatterTestSupport
import NatterTrace
import Testing
@testable import NatterComposition

/// natter#211 through a real `VoiceSession`: a presentation the user cuts off
/// is told to the agent on the user's next turn, as natter's own note ahead of
/// the user's words, because the CLI discards the `present` tool result after
/// the interrupt (verified against CLI 2.1.274, 2026-09-28). The note exists
/// only on the harness wire: `ScriptedHarness.sent` and the transcript keep
/// the user's words alone.
struct VoiceSessionAgentNoteTests {
    typealias Rig = VoiceSessionPresentationTests.Rig

    static let four = PresentationScript(steps: [
        PresentationStep(say: "First, the parser."),
        PresentationStep(say: "Then its caller hands the tree to the checker."),
        PresentationStep(say: "The checker reports the first error."),
        PresentationStep(say: "And that is why the tests pass."),
    ])

    /// Turn 0 opens the turn `present` runs in and stays open; every later
    /// turn ends at once, with nothing spoken.
    static func reply(_ text: String, _ turn: Int) -> [HarnessEvent] {
        turn == 0 ? [] : [.turnDone(isError: false, message: nil)]
    }

    @Test("after a barge-in during step 2 of 4, the next turn carries the note ahead of the user's unchanged words, once")
    func bargeInNoteRidesTheNextTurn() async throws {
        let rig = Rig(synthesizer: ScriptedSynthesizer(), reply: Self.reply)
        try await rig.startTurn()
        #expect(rig.harness.sentNotes == [[]])

        rig.present(Self.four)
        try await rig.waitForPlaying("step 1 to play")
        await rig.finishPlaying()
        try await rig.waitUntil("step 2 to play") { rig.steps.count == 2 && rig.audio.isPlaying }

        rig.engine.interrupt()
        #expect(try await rig.answer() == .success("stopped during step 2 of 4 (barge-in)"))
        rig.harness.emit(.turnDone(isError: true, message: nil))   // the CLI's ack of the interrupt
        #expect(rig.harness.sent.count == 1, "the interrupt sends no user turn, and takes no note")

        rig.engine.sendText("what was I looking at?")
        try await rig.waitUntil("the next turn to be sent") { rig.harness.sent.count == 2 }
        #expect(rig.harness.sent[1] == "what was I looking at?")
        let notes = rig.harness.sentNotes[1]
        #expect(notes == [
            "[natter: the user interrupted your presentation during step 2 of 4, while the user was hearing: "
                + "\"Then its caller hands the tree to the checker.\". Steps 3–4 were not spoken.]",
        ])
        #expect(rig.kinds.contains(.presentNote(step: 2, of: 4, stepStarted: true)))

        // Consumed once: the turn after carries nothing.
        try await rig.waitUntil("the turn to end") { rig.engine.latestSnapshot.get()?.status != .thinking }
        rig.engine.sendText("thanks")
        try await rig.waitUntil("the third turn to be sent") { rig.harness.sent.count == 3 }
        #expect(rig.harness.sentNotes[2] == [])
        #expect(rig.kinds.filter { $0.name == "present.note" }.count == 1)

        // natter's own view: the user's rows are the user's words, and no row
        // anywhere holds the note.
        let shown = try #require(rig.engine.latestSnapshot.get()).transcript
        #expect(shown.filter { $0.role == .user }.map(\.text)
            == ["walk me through the change", "what was I looking at?", "thanks"])
        #expect(!shown.contains { $0.text.contains("[natter") })
        let final = await rig.engine.stop()
        #expect(!final.transcript.contains { $0.text.contains("[natter") })
    }

    @Test("a presentation that completes leaves no note on the next turn")
    func completedLeavesNoNote() async throws {
        let rig = Rig(synthesizer: ScriptedSynthesizer(), reply: Self.reply)
        try await rig.startTurn()
        rig.present(PresentationScript(steps: [
            PresentationStep(say: "First, the parser."), PresentationStep(say: "Then its caller."),
        ]))
        try await rig.waitForPlaying("step 1 to play")
        await rig.finishPlaying()
        try await rig.waitForPlaying("step 2 to play")
        await rig.finishPlaying()
        #expect(try await rig.answer() == .success("completed: spoke all 2 steps"))

        rig.harness.emit(.turnDone(isError: false, message: nil))
        try await rig.waitUntil("the turn to end") { rig.engine.latestSnapshot.get()?.status != .thinking }
        rig.engine.sendText("what was I looking at?")
        try await rig.waitUntil("the next turn to be sent") { rig.harness.sent.count == 2 }
        #expect(rig.harness.sentNotes == [[], []])
        #expect(!rig.kinds.contains { $0.name == "present.note" })
        _ = await rig.engine.stop()
    }

    /// The second producer: a push-to-talk press while step 1 plays and none
    /// of the reply has been heard is a continuation. Its note says step 1 had
    /// started, and rides whatever the user sends next.
    @Test("a continuation during step 1 leaves the note for the next turn")
    func continuationLeavesANote() async throws {
        let rig = Rig(synthesizer: ScriptedSynthesizer(), configure: { $0.micMode = .pushToTalk }, reply: Self.reply)
        try await rig.startTurn()
        rig.present(Self.four)
        try await rig.waitForPlaying("step 1 to play")

        rig.engine.micPress()
        #expect(try await rig.answer() == .success("stopped during step 1 of 4 (continuation)"))
        rig.harness.emit(.turnDone(isError: true, message: nil))   // the CLI's ack of the interrupt
        rig.engine.micRelease()
        await rig.engine.drain()

        rig.engine.sendText("and the tests")
        try await rig.waitUntil("the next turn to be sent") { rig.harness.sent.count == 2 }
        #expect(!rig.harness.sent[1].contains("[natter"))
        #expect(rig.harness.sentNotes[1] == [
            "[natter: the user interrupted your presentation during step 1 of 4, while the user was hearing: "
                + "\"First, the parser.\". Steps 2–4 were not spoken.]",
        ])
        _ = await rig.engine.stop()
    }
}

/// `AgentNote` on its own: which ends leave a note, and its wording in each
/// position (natter#211).
struct AgentNoteTests {
    private static func result(
        _ outcome: PresentationResult.Outcome, of count: Int = 4, reached: PresentationResult.Reached?
    ) -> PresentationResult {
        PresentationResult(outcome: outcome, stepCount: count, pauses: 0, reached: reached)
    }

    @Test("only a barge-in or a continuation leaves a note", arguments: [
        (PresentationStopReason.bargeIn, true), (.continuation, true), (.turnEnded, false),
        (.sessionEnded, false), (.timedOut, false), (.stepNotSpoken, false),
    ])
    func whichEndsLeaveOne(_ sample: (PresentationStopReason, Bool)) {
        let note = AgentNote(after: Self.result(
            .stopped(duringStep: 2, reason: sample.0), reached: .init(step: 2, started: true, say: "Two.")))
        #expect((note != nil) == sample.1)
    }

    @Test("a completed presentation leaves none")
    func completedLeavesNone() {
        #expect(AgentNote(after: Self.result(.completed, reached: nil)) == nil)
    }

    @Test("the wording for each position", arguments: [
        (2, 4, true, "during step 2 of 4, while the user was hearing: \"Two.\". Steps 3–4 were not spoken."),
        (3, 4, true, "during step 3 of 4, while the user was hearing: \"Two.\". Step 4 was not spoken."),
        (4, 4, true, "during step 4 of 4, while the user was hearing: \"Two.\"."),
        (2, 4, false, "before step 2 of 4 began playing; that step was to say: \"Two.\". Steps 2–4 were not spoken."),
        (4, 4, false, "before step 4 of 4 began playing; that step was to say: \"Two.\". Step 4 was not spoken."),
    ])
    func wording(_ sample: (Int, Int, Bool, String)) {
        let note = AgentNote.presentationCutOff(step: sample.0, of: sample.1, stepStarted: sample.2, say: "Two.")
        #expect(note.text == "[natter: the user interrupted your presentation \(sample.3)]")
    }
}
