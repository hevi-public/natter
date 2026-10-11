import Foundation
import NatterAgent
import NatterAudio
import NatterDisplay
import NatterProtocol
import NatterSpeech
import NatterSupport
import NatterTestSupport
import NatterTrace
import Testing
import NatterApprovals
@testable import NatterComposition

/// The spoken-reply filter through a real `VoiceSession` (ADR 0021, part A): the
/// reply text the agent streams, the text the speech pipeline is asked to
/// synthesize, and the one place the two differ.
///
/// `ScriptedSynthesizer.generated` is what the pipeline asked for, in order — the
/// same observation point `VoiceSessionPresentationTests` uses for what `present`
/// says.
struct VoiceSessionReplyFilterTests {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private final class Rig: Sendable {
        let synthesizer = ScriptedSynthesizer()
        let harness: ScriptedHarness
        let engine: VoiceSession

        init(reply: @escaping @Sendable (_ text: String, _ turnIndex: Int) -> [HarnessEvent]) {
            let synthesizer = self.synthesizer
            let harness = ScriptedHarness(reply: reply)
            self.harness = harness
            var config = ChatConfig()
            config.auditoryCues = false        // no NSSound in a test process
            engine = VoiceSession(
                config: config, clock: ManualClock(), tickSource: ManualTickSource(),
                backends: PipelineBackends(
                    microphoneAuthorization: {},
                    provisionsLocalVoices: false,
                    speechSource: { _ in ScriptedSpeechSource() },
                    audio: { NullAudioBackend() },
                    harness: { _ in harness },
                    synthesizer: { _ in synthesizer }),
                traceSinks: [InMemorySink()])
        }

        var spoken: [String] { synthesizer.generated.map(\.text) }

        func waitUntil(_ context: String, timeout: TimeInterval = 10, _ condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition() {
                if Date() > deadline { throw Failure(description: "timed out waiting for \(context)") }
                try await Task.sleep(for: .milliseconds(5))
            }
            await engine.drain()
        }
    }

    @Test("a code block in a reply is not spoken, its narration is, and the transcript keeps the lot")
    func codeBlockIsSilentAndItsNarrationIsSpoken() async throws {
        let reply = "Here is the query:\n```sql\nSELECT 1;\n```\n<say>This selects one row.</say>\n"
        let rig = Rig { _, _ in
            [.delta("Here is the query:\n"), .delta("```sql\nSELE"), .delta("CT 1;\n```\n<sa"),
             .delta("y>This selects one row.</say>\n"), .blockDone,
             .turnDone(isError: false, message: nil)]
        }
        await rig.engine.start()
        rig.engine.sendText("show me")
        try await rig.waitUntil("both sentences to be asked for") { rig.synthesizer.generatedCount >= 2 }
        try await Task.sleep(for: .milliseconds(100))
        await rig.engine.drain()

        #expect(rig.spoken == ["Here is the query:", "This selects one row."])
        // The conversation keeps every character of what was streamed: what the
        // bubble shows is not the filter's business.
        let final = await rig.engine.stop()
        #expect(final.transcript.last?.text == reply)
    }

    @Test("a reply with no Markdown is spoken as it was before the filter: a sentence at a time")
    func plainReplyIsUnchanged() async throws {
        let rig = Rig { _, _ in
            [.delta("It is half "), .delta("past four. You have a meeting"), .delta(" at five."), .blockDone,
             .turnDone(isError: false, message: nil)]
        }
        await rig.engine.start()
        rig.engine.sendText("what time is it")
        try await rig.waitUntil("both sentences") { rig.synthesizer.generatedCount >= 2 }
        #expect(rig.spoken == ["It is half past four.", "You have a meeting at five."])
        _ = await rig.engine.stop()
    }

    /// ADR 0021 decision 5. The agent writes the reply, and an approval announcement
    /// is the one line natter says that the agent must not be able to shape (natter#46,
    /// #81): it is composed from the ask alone, on the server's side. A reply that
    /// has opened a fence and never closed it is what agent-controlled reply text
    /// doing its worst to the filter looks like, and the announcement must come out
    /// with the ask's own words, markup and all.
    @Test("an approval announcement keeps the ask's own words, markup included, while a reply's fence is open",
          .tags(.security))
    func announcementIsUntouchedByAnOpenFence() async throws {
        let command = "echo **bold** _under_ more"
        let ask = PermissionAsk(
            requestID: "req_fence", toolName: "Bash", displayName: "Bash",
            inputSummary: command, rawArgument: command)
        let announcement = SentenceChunker.cleanForSpeech(ask.spokenAnnouncement)
        // The underscores are what the filter would take out of that line, were it
        // ever applied to it (`cleanForSpeech` leaves them, and strips the stars).
        #expect(announcement.contains("_under_"), Comment(rawValue: announcement))

        let rig = Rig { _, _ in [.delta("Looking at it.\n"), .delta("```sh\nrm -rf .build\n")] }
        await rig.engine.start()
        rig.engine.sendText("tidy the build folder")
        try await rig.waitUntil("the opening sentence") { rig.synthesizer.generatedCount >= 1 }
        rig.harness.emit(.permissionAsk(ask))
        try await rig.waitUntil("the announcement") { rig.synthesizer.generatedCount >= 2 }
        try await Task.sleep(for: .milliseconds(100))

        // On a Mac with Apple Intelligence the on-device narrator may add a phrase after the
        // anchor, so the line is told by what the ask alone fixes: its first words, with the
        // markup the filter would have removed, and the question. On the Mac this was written
        // on the line was `announcement` exactly; that is not asserted, so that the test does
        // not depend on the Mac.
        #expect(rig.spoken.count == 2 && rig.spoken[0] == "Looking at it.", Comment(rawValue: "\(rig.spoken)"))
        let spoken = try #require(rig.spoken.last)
        #expect(spoken.hasPrefix("The agent wants to run echo bold _under_"), Comment(rawValue: spoken))
        #expect(spoken.hasSuffix("Allow it?"), Comment(rawValue: spoken))
        _ = await rig.engine.stop()
    }

    @Test("a present step is spoken whole and as written, whatever markup it holds")
    func presentStepIsNotFiltered() async throws {
        let step = "Look at ```this``` first, then <say>that</say>: [docs](https://example.com/x) and https://example.com/y."
        let synthesizer = ScriptedSynthesizer(gated: true)
        let rig = VoiceSessionPresentationTests.Rig(synthesizer: synthesizer)
        try await rig.startTurn()
        defer { synthesizer.releaseAll() }

        rig.present(PresentationScript(file: "Sources/A.swift", steps: [
            PresentationStep(say: step, lines: LineRange(start: 1, end: 2)),
        ]))
        try await rig.waitUntil("the step to be queued") { synthesizer.generatedCount == 1 }
        #expect(synthesizer.generated.map(\.text) == [SentenceChunker.cleanForSpeech(step)])
        _ = await rig.engine.stop()
    }
}
