import Foundation
import NatterAgent
import NatterApprovals
import NatterAudio
import NatterProtocol
import NatterSpeech
import NatterSupport
import NatterTestSupport
import NatterTrace
import Synchronization
import Testing
@testable import NatterComposition

/// natter#81 / natter#46, against the guard that actually runs: a fragment of the
/// announcement THIS client spoke can never answer the ask it announced.
///
/// Why this test is here rather than in NatterApprovalsTests. The property used to
/// be asserted against `ApprovalQueue.voiceAnswer`, which PR 6.3 stopped calling —
/// classification moved to the client, where the utterance is heard, so the live
/// guard is `VoiceClient.approvalAnswer`'s `announcementEcho.contains(…)`. The old
/// test went on passing with the live guard removed (checked by mutation, PR #132),
/// which is the exact failure mode a security test exists to prevent. So this one
/// drives the real path end to end: the server composes and speaks the
/// announcement, the client opens its window over the line it actually spoke, and
/// the fragments arrive as recognizer FINALS through the same
/// `transcript(text:isFinal:)` a microphone would use.
///
/// The risk it stands for is the app approving itself: the announcement ends in
/// "Allow it?", "allow it" is on the affirmative table, and with AEC residue the
/// recognizer hands that phrase straight back.
struct AnnouncementEchoNeverAnswersTests {
    private final class RecordingRuleStore: @unchecked Sendable {
        private let state = Mutex<[NatterApprovals.ApprovalResolved]>([])
        func record(_ resolved: NatterApprovals.ApprovalResolved) { state.withLock { $0.append(resolved) } }
        var resolved: [NatterApprovals.ApprovalResolved] { state.withLock { $0 } }
    }

    private func lines(_ sink: InMemorySink) -> [String] {
        sink.events.compactMap { if case .raw(let line) = $0.kind { return line } else { return nil } }
    }

    private func waitUntil(_ seconds: Double, _ predicate: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !predicate(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private struct Fixture {
        let engine: VoiceSession
        let clock: ManualClock
        let speech: ScriptedSpeechSource
        let harness: ScriptedHarness
        let sink: InMemorySink
        let store: RecordingRuleStore
    }

    /// `announcementSeconds` is how long each spoken line plays: short for the
    /// echo sweep, which starts once the announcement has finished, and long for
    /// the test that answers while it is still playing.
    @MainActor
    private func fixture(announcementSeconds: Double = 0.05) -> Fixture {
        let clock = ManualClock()
        let sink = InMemorySink()
        let store = RecordingRuleStore()
        let speech = ScriptedSpeechSource()
        let harness = ScriptedHarness { _, _ in [] }     // parks: the ask is emitted out of band
        let backends = PipelineBackends(
            microphoneAuthorization: {},
            provisionsLocalVoices: false,
            speechSource: { _ in speech },
            audio: { NullAudioBackend() },
            harness: { _ in harness },
            synthesizer: { _ in NullSynthesizer(secondsPerWord: 0, silentDuration: announcementSeconds) }
        )
        var config = ChatConfig()
        config.auditoryCues = false        // no NSSound in a test process
        // With AEC on the post-playback echo cooldown is skipped, so a transcript
        // arriving straight after the announcement reaches the approval guard
        // instead of being dropped by a cooldown a ManualClock would never run out
        // of — the cooldown is a different rule and this test is not about it.
        config.echoCancellation = true
        let engine = VoiceSession(
            config: config, clock: clock, tickSource: ManualTickSource(),
            backends: backends, traceSinks: [sink],
            onApprovalResolved: { [store] resolved in store.record(resolved) }
        )
        return Fixture(engine: engine, clock: clock, speech: speech, harness: harness,
                       sink: sink, store: store)
    }

    /// Every window of consecutive words in the announcement, longest first is not
    /// needed — what matters is that ALL of them are tried, because the recognizer
    /// hands back fragments rather than the whole sentence.
    private func windows(of spoken: String) -> [String] {
        let words = spoken.split(separator: " ").map(String.init)
        var fragments: [String] = []
        for start in words.indices {
            for end in (start + 1)...words.count {
                fragments.append(words[start..<end].joined(separator: " "))
            }
        }
        return fragments
    }

    @Test("no fragment of the announcement this client spoke can answer its own ask",
          .tags(.security))
    func everyAnnouncementWindowIsRefusedOnTheLivePath() async throws {
        let fixture = await fixture()
        await fixture.engine.start()
        fixture.engine.sendText("tidy the build folder")
        fixture.harness.emit(.permissionAsk(PermissionAsk(
            requestID: "req_echo", toolName: "Bash", displayName: "Bash",
            inputSummary: "rm -rf build", rawArgument: "rm -rf build"
        )))
        // The window opens when the line is handed to the pipeline; the answer path
        // additionally requires `!speaking`, so the sweep starts once it has played.
        await waitUntil(10) { lines(fixture.sink).contains { $0.hasPrefix("play end announcement") } }
        await fixture.engine.drain()

        // The line that was actually spoken, read back out of the trace rather than
        // recomposed here: a second producer of the announcement is what #46 costs,
        // and a test that guessed the wording would pass against the wrong string.
        let narrate = try #require(lines(fixture.sink).first { $0.hasPrefix("perm narrate ") })
        let parts = narrate.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false)
        let spoken = try #require(parts.count == 4 ? String(parts[3]) : nil)
        let fragments = windows(of: spoken)
        #expect(spoken.split(separator: " ").count > 4)
        // The canary: both a genuine affirmative and the last two words of every
        // announcement there is.
        #expect(fragments.contains { $0.lowercased().hasPrefix("allow it") },
                "the corpus must contain the 'allow it' canary")
        #expect(fragments.contains { ApprovalVoiceAnswer.parse($0) != nil },
                "and at least one fragment must be a word the parser would accept")

        // Several instants inside the window, all before `AnnouncementEcho.window`
        // elapses. The clock is manual, so these are exact.
        let instants: [TimeInterval] = [0, 1.0, 2.5, 5.9]
        var elapsed: TimeInterval = 0
        for instant in instants {
            fixture.clock.advance(by: instant - elapsed)
            elapsed = instant
            for fragment in fragments {
                await fixture.speech.emit(fragment, isFinal: true)
            }
            await fixture.engine.drain()
            // The agent is still parked: not one fragment became an answer.
            #expect(fixture.harness.responses.isEmpty,
                    "a fragment of our own announcement answered the ask at t+\(instant)")
            #expect(fixture.store.resolved.isEmpty,
                    "a decision was recorded at t+\(instant) that nobody gave")
        }
        let duringWindow = lines(fixture.sink)
        // The guard fired, rather than the fragments having been swallowed by some
        // other rule that might move: without this the test would still pass if the
        // whole approval interception disappeared.
        #expect(duringWindow.contains { $0.hasPrefix("perm own-announcement echo dropped:") })
        #expect(!duringWindow.contains { $0.hasPrefix("perm allowOnce") })
        #expect(!duringWindow.contains { $0.hasPrefix("perm allowAlways") })
        #expect(!duringWindow.contains { $0.hasPrefix("perm deny ") })
        // The question is still in front of the user, because it is still unanswered.
        #expect(fixture.engine.latestSnapshot.get()?.pendingApprovals.map(\.requestID)
                == ["req_echo"])

        // Past the window, the very same words are an answer again: the window is
        // the guard, not the word list (security checklist question 7). A user who
        // says "allow it" after the announcement has finished echoing must be heard.
        fixture.clock.advance(by: AnnouncementEcho.window - elapsed + 0.001)
        await fixture.speech.emit("allow it", isFinal: true)
        await fixture.engine.drain()
        _ = await fixture.engine.stop()
        let recorded = lines(fixture.sink)
        #expect(recorded.contains("perm allowOnce Bash via=voice"))
        #expect(fixture.store.resolved.map(\.source) == [.voice])
        #expect(fixture.harness.responses.map(\.allow) == [true],
                "and the tool ran, on the answer the user actually gave")
    }

    /// natter#83: while the announcement is still playing, not even a real
    /// affirmative answers the ask. Someone who answers before the question has
    /// finished is answering a question they have not heard, and every candidate
    /// cause of natter#81 (a television, our own voice coming back, a stray word)
    /// needs this window to be open.
    ///
    /// Two layers enforce it, and this test pins the property rather than either
    /// one: the client does not treat a final heard while it is speaking as an
    /// answer (`VoiceClient.approvalAnswer`'s `!speaking`), and the server refuses a
    /// spoken decision flagged `capturedWhileSpeaking` (`SessionServer`,
    /// `SessionServerRoutingTests.echoIsNotAnAnswer`). Checked by mutation on
    /// 2026-09-26: removing either layer alone leaves this green, and removing both
    /// makes it fail with the ask approved.
    ///
    /// "yes" is used rather than a fragment of the announcement, and the clock is
    /// moved past `AnnouncementEcho.window`, so the echo rule the test above covers
    /// cannot be what refuses it.
    @Test("a yes heard while the announcement is still playing never answers the ask",
          .tags(.security))
    func anAnswerUnderTheAnnouncementIsNotAnAnswer() async throws {
        #expect(ApprovalVoiceAnswer.parse("yes") != nil,
                "the word must be one the parser accepts, or this tests nothing")
        // 30 s of announcement: far longer than the test, so it is still playing
        // when the answer arrives however slow the machine is, and `stop` cuts it
        // short at the end.
        let fixture = await fixture(announcementSeconds: 30)
        await fixture.engine.start()
        fixture.engine.sendText("tidy the build folder")
        fixture.harness.emit(.permissionAsk(PermissionAsk(
            requestID: "req_speaking", toolName: "Bash", displayName: "Bash",
            inputSummary: "rm -rf build", rawArgument: "rm -rf build"
        )))
        await waitUntil(10) { lines(fixture.sink).contains { $0.hasPrefix("play start") } }
        await fixture.engine.drain()
        fixture.clock.advance(by: AnnouncementEcho.window + 0.001)

        await fixture.speech.emit("yes", isFinal: true)
        await fixture.engine.drain()

        let heard = lines(fixture.sink)
        #expect(!heard.contains { $0.hasPrefix("play end") },
                "the announcement must still be playing when the answer lands")
        #expect(heard.contains { $0.hasPrefix("stt FINAL") && $0.hasSuffix(" yes") },
                "the answer must have reached the client, not been dropped upstream")
        #expect(fixture.harness.responses.isEmpty, "a yes under the announcement answered the ask")
        #expect(fixture.store.resolved.isEmpty, "a decision was recorded that nobody could have given")
        #expect(!heard.contains { $0.hasPrefix("perm allowOnce") || $0.hasPrefix("perm allowAlways") })
        #expect(fixture.engine.latestSnapshot.get()?.pendingApprovals.map(\.requestID)
                == ["req_speaking"], "the question is still in front of the user")

        _ = await fixture.engine.stop()
        #expect(fixture.harness.responses.map(\.allow) == [false],
                "teardown refuses the ask; nothing ever allowed it")
    }
}
