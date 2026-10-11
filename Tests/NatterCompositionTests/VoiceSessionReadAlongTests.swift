import Foundation
import NatterAgent
import NatterClient
import NatterDisplay
import NatterProtocol
import NatterSpeech
import NatterTestSupport
import Testing
@testable import NatterComposition

/// The read-along highlight through a real `VoiceSession` and speech pipeline
/// (natter#135): what the published frame says is being spoken, sentence by
/// sentence, as playback advances. `VoiceSessionPresentationTests.Rig` holds each
/// sentence in synthesis and in `play` until the test lets it go, so "sentence 2
/// is playing" is a state the test can stop at and read.
struct VoiceSessionReadAlongTests {
    typealias Rig = VoiceSessionPresentationTests.Rig

    /// What the published frame lights: the row's id and the raw text under the range.
    private func lit(_ rig: Rig) -> (row: UUID, text: String)? {
        guard let frame = rig.engine.latestSnapshot.get(), let chunk = frame.speakingChunk,
              let row = frame.transcript.first(where: { $0.id == chunk.turnID }) else { return nil }
        let units = Array(row.text.utf16)
        guard chunk.range.upperBound <= units.count else { return (chunk.turnID, "<range past the row's end>") }
        return (chunk.turnID, String(decoding: units[chunk.range], as: UTF16.self))
    }

    private func replyRowID(_ rig: Rig) -> UUID? {
        rig.engine.latestSnapshot.get()?.transcript.last { $0.role == .assistant }?.id
    }

    private func speakingChunk(_ rig: Rig) -> SpeakingChunk? {
        rig.engine.latestSnapshot.get()?.speakingChunk
    }

    /// Lets sentence `n` (1-based) through synthesis and waits for it to play.
    private func play(_ n: Int, _ synthesizer: ScriptedSynthesizer, _ rig: Rig) async throws {
        try await rig.waitUntil("sentence \(n) to be queued") { synthesizer.generatedCount >= n }
        synthesizer.release()
        try await rig.waitForPlaying("sentence \(n) to play")
    }

    @Test("each reply sentence lights its own words in its bubble while it plays, and the highlight goes when the reply has finished")
    func followsPlayback() async throws {
        let synthesizer = ScriptedSynthesizer(gated: true)
        let rig = Rig(synthesizer: synthesizer, reply: { _, _ in
            [.delta("First, the **parser**. Then "), .delta("[its caller](https://example.com/b).\n"), .blockDone]
        })
        try await rig.startTurn()
        defer { synthesizer.releaseAll() }

        try await play(1, synthesizer, rig)
        let row = try #require(replyRowID(rig))
        #expect(lit(rig)?.row == row)
        #expect(lit(rig)?.text == "First, the **parser**.")

        await rig.finishPlaying()
        #expect(lit(rig)?.text == "First, the **parser**.", "the turn is still going: it stays until the next one starts")
        try await play(2, synthesizer, rig)
        #expect(lit(rig)?.text == "Then [its caller](https://example.com/b).")

        rig.harness.emit(.turnDone(isError: false, message: nil))
        try await Task.sleep(for: .milliseconds(50))
        await rig.engine.drain()
        #expect(lit(rig)?.text == "Then [its caller](https://example.com/b).", "the last sentence is still playing")
        await rig.finishPlaying()
        // The pipeline reports the end after `play` returns, on its own task.
        try await rig.waitUntil("a finished reply's highlight to go", timeout: 2) { speakingChunk(rig) == nil }
        #expect(synthesizer.generated.map(\.text) == ["First, the parser.", "Then its caller."])
        _ = await rig.engine.stop()
    }

    @Test("a barge-in leaves the highlight on the sentence it cut off, until the next send")
    func bargeInLeavesIt() async throws {
        let synthesizer = ScriptedSynthesizer(gated: true)
        let rig = Rig(synthesizer: synthesizer, reply: { _, turn in
            turn == 0 ? [.delta("One thing first. Then a second thing. And a third.\n")] : []
        })
        try await rig.startTurn()
        defer { synthesizer.releaseAll() }

        try await play(1, synthesizer, rig)
        await rig.finishPlaying()
        try await play(2, synthesizer, rig)
        #expect(lit(rig)?.text == "Then a second thing.")

        rig.engine.interrupt()
        // The cut-off sentence's end has been handled once nothing is speaking.
        try await rig.waitUntil("the cut-off sentence to end", timeout: 2) {
            rig.engine.latestSnapshot.get()?.status != .speaking
        }
        // `interruptPlayback` drops `speaking` itself; the pipeline's cancelled end
        // comes after, on its own task.
        try await Task.sleep(for: .milliseconds(50))
        await rig.engine.drain()
        #expect(lit(rig)?.text == "Then a second thing.", "left where the speech stopped")

        rig.engine.sendText("something else")
        await rig.engine.drain()
        #expect(speakingChunk(rig) == nil, "the next send clears it")
        _ = await rig.engine.stop()
    }

    @Test("narration lights the code block it narrates, not its own hidden text")
    func narrationLightsItsBlock() async throws {
        let synthesizer = ScriptedSynthesizer(gated: true)
        let rig = Rig(synthesizer: synthesizer, reply: { _, _ in
            [.delta("Look:\n```sql\nSELECT 1;\n```\n<say>This selects one row.</say>\n"), .blockDone]
        })
        try await rig.startTurn()
        defer { synthesizer.releaseAll() }

        try await play(1, synthesizer, rig)
        #expect(lit(rig)?.text == "Look:")
        await rig.finishPlaying()
        try await play(2, synthesizer, rig)
        #expect(synthesizer.generated.last?.text == "This selects one row.")
        #expect(lit(rig)?.text == "```sql\nSELECT 1;\n```")
        _ = await rig.engine.stop()
    }

    @Test("the rest a block ends with, spoken at its end, lights too")
    func restOfABlock() async throws {
        let synthesizer = ScriptedSynthesizer(gated: true)
        let rig = Rig(synthesizer: synthesizer, reply: { _, _ in
            [.delta("Done. And no "), .delta("full stop at the end"), .blockDone]
        })
        try await rig.startTurn()
        defer { synthesizer.releaseAll() }

        try await play(1, synthesizer, rig)
        await rig.finishPlaying()
        try await play(2, synthesizer, rig)
        #expect(synthesizer.generated.last?.text == "And no full stop at the end")
        #expect(lit(rig)?.text == "And no full stop at the end")
        _ = await rig.engine.stop()
    }

    /// Lets one sentence through synthesis per `release()`, and then fails any line
    /// containing "cannot be spoken", so a drop can be made to land last.
    final class GatedFailingSynthesizer: Synthesizer {
        let inner = ScriptedSynthesizer(gated: true)
        struct Refused: Error {}
        func generate(text: String, voice: String?) async throws -> URL {
            let url = try await inner.generate(text: text, voice: voice)
            if text.contains("cannot be spoken") { throw Refused() }
            return url
        }
        func shutdown() {}
    }

    @Test("a dropped last sentence is what lets a finished reply's highlight go, when it lands after the rest has played")
    func droppedLast() async throws {
        let synthesizer = GatedFailingSynthesizer()
        let rig = Rig(synthesizer: synthesizer, reply: { _, _ in
            [.delta("The first is fine. This one cannot be spoken.\n"), .blockDone,
             .turnDone(isError: false, message: nil)]
        })
        try await rig.startTurn()
        defer { synthesizer.inner.releaseAll() }

        try await play(1, synthesizer.inner, rig)
        #expect(lit(rig)?.text == "The first is fine.")
        try await rig.waitUntil("the second to reach synthesis") { synthesizer.inner.generatedCount >= 2 }
        await rig.finishPlaying()
        try await Task.sleep(for: .milliseconds(50))
        await rig.engine.drain()
        #expect(lit(rig)?.text == "The first is fine.", "the second is still queued")
        synthesizer.inner.release()
        try await rig.waitUntil("the drop to clear it", timeout: 2) { speakingChunk(rig) == nil }
        _ = await rig.engine.stop()
    }

    @Test("a sentence the pipeline drops leaves the queue, so a finished reply's highlight still goes")
    func droppedSentence() async throws {
        let synthesizer = VoiceSessionPresentationTests.FailingSynthesizer()
        let rig = Rig(synthesizer: synthesizer, reply: { _, _ in
            [.delta("The first is fine. This one cannot be spoken.\n"), .blockDone,
             .turnDone(isError: false, message: nil)]
        })
        try await rig.startTurn()
        try await rig.waitForPlaying("the first sentence to play")
        #expect(lit(rig)?.text == "The first is fine.")
        // The second fails synthesis while the first plays, and is dropped.
        try await Task.sleep(for: .milliseconds(50))
        await rig.engine.drain()
        #expect(lit(rig)?.text == "The first is fine.")
        await rig.finishPlaying()
        try await rig.waitUntil("a finished reply's highlight to go", timeout: 2) { speakingChunk(rig) == nil }
        _ = await rig.engine.stop()
    }

    @Test("a present step is not in the transcript and lights nothing")
    func presentStepLightsNothing() async throws {
        let synthesizer = ScriptedSynthesizer(gated: true)
        let rig = Rig(synthesizer: synthesizer, reply: { _, _ in [.delta("A reply sentence.\n")] })
        try await rig.startTurn()
        defer { synthesizer.releaseAll() }

        try await play(1, synthesizer, rig)
        #expect(lit(rig)?.text == "A reply sentence.")
        rig.present(PresentationScript(file: "Sources/A.swift", steps: [
            PresentationStep(say: "First, the parser.", lines: LineRange(start: 1, end: 2)),
        ]))
        await rig.finishPlaying()
        try await play(2, synthesizer, rig)
        #expect(synthesizer.generated.last?.text == "First, the parser.")
        #expect(speakingChunk(rig) == nil, "a present step's start unlights the reply")
        await rig.finishPlaying()
        _ = try await rig.answer()
        _ = await rig.engine.stop()
    }
}
