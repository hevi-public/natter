import Foundation
import NatterAgent
import NatterAudio
import NatterDisplay
import NatterProtocol
import NatterSpeech
import NatterSupport
import NatterTestSupport
import NatterTrace
import Synchronization
import Testing
@testable import NatterComposition

/// `present` through a real `VoiceSession` (natter#204, ADR 0018 decisions
/// 6–7): the scheduler fed by the real TTS pipeline's signals and the real
/// approval queue, the display action reaching the client, and every way the
/// waiting `present` call can end.
///
/// The playback timing is the replay harness's mechanism
/// (`NatterReplayTests/TraceReplayer`): `ScriptedAudioBackend` parks each
/// sentence in `play` until the test releases it, and a gated
/// `ScriptedSynthesizer` lets one sentence through synthesis per `release()`,
/// so "step 2 is queued but not playing" is a state the test can hold still
/// and look at. The clock is a `ManualClock` and the tick a `ManualTickSource`,
/// so the 120 s cap costs nothing.
struct VoiceSessionPresentationTests {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// Fails a synthesis for any line containing "cannot be spoken"; every
    /// other line renders instantly.
    final class FailingSynthesizer: Synthesizer {
        private let inner = ScriptedSynthesizer()
        struct Refused: Error {}
        func generate(text: String, voice: String?) async throws -> URL {
            if text.contains("cannot be spoken") { throw Refused() }
            return try await inner.generate(text: text, voice: voice)
        }
        func shutdown() {}
        var generated: [ScriptedSynthesizer.Request] { inner.generated }
    }

    final class Rig: Sendable {
        let clock = ManualClock()
        let ticks = ManualTickSource()
        let sink = InMemorySink()
        let audio = ScriptedAudioBackend()
        /// By default the turn stays open: `present` is mid-turn.
        let harness: ScriptedHarness
        let engine: VoiceSession
        let result = LockedBox<Result<String, DisplayError>?>(nil)

        init(
            synthesizer: any Synthesizer,
            configure: (inout ChatConfig) -> Void = { _ in },
            reply: @escaping @Sendable (_ text: String, _ turnIndex: Int) -> [HarnessEvent] = { _, _ in [] }
        ) {
            let audio = self.audio
            let harness = ScriptedHarness(reply: reply)
            self.harness = harness
            var config = ChatConfig()
            config.auditoryCues = false
            configure(&config)
            engine = VoiceSession(
                config: config, clock: clock, tickSource: ticks,
                backends: PipelineBackends(
                    microphoneAuthorization: {},
                    provisionsLocalVoices: false,
                    speechSource: { _ in ScriptedSpeechSource() },
                    audio: { audio },
                    harness: { _ in harness },
                    synthesizer: { _ in synthesizer }),
                traceSinks: [sink])
        }

        /// Starts the session and opens a turn, as the agent's `present` call
        /// always arrives inside one.
        func startTurn() async throws {
            await engine.start()
            engine.sendText("walk me through the change")
            await engine.drain()
            try await waitUntil("the turn to open") { harness.sent.count == 1 }
        }

        /// Makes the call the socket's presenter makes, on its own task, and
        /// records the answer so a test can wait for it without hanging.
        func present(_ script: PresentationScript) {
            let engine = self.engine
            let result = self.result
            Task { result.set(await engine.present(script)) }
        }

        func answer(_ context: String = "the present call to be answered") async throws -> Result<String, DisplayError> {
            try await waitUntil(context) { result.get() != nil }
            return try #require(result.get())
        }

        func waitUntil(_ context: String, timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition() {
                if Date() > deadline { throw Failure(description: "timed out waiting for \(context)") }
                try await Task.sleep(for: .milliseconds(2))
            }
            await engine.drain()
        }

        /// A sentence is in `play` and the engine has handled its start.
        func waitForPlaying(_ context: String) async throws {
            try await waitUntil(context) { audio.isPlaying }
        }

        func finishPlaying() async {
            audio.finishPlayback()
            await engine.drain()
        }

        var kinds: [EventKind] { sink.events.map(\.kind) }

        var steps: [EventKind] {
            kinds.filter { if case .presentStep = $0 { true } else { false } }
        }

        var finishes: [String] {
            kinds.compactMap { if case .presentFinish(_, let result) = $0 { result } else { nil } }
        }

        func has(_ name: String) -> Bool { kinds.contains { $0.name == name } }

        var displayed: DisplayRequest? { engine.latestSnapshot.get()?.displayRequest }
    }

    /// Step 3 repeats step 2's file and lines, so it fires no display.
    static let script = PresentationScript(file: "Sources/A.swift", steps: [
        PresentationStep(say: "First, the parser.", lines: LineRange(start: 12, end: 18)),
        PresentationStep(say: "Then its caller.", file: "Sources/B.swift", lines: LineRange(start: 40, end: 40)),
        PresentationStep(
            say: "And that is why the tests pass.", file: "Sources/B.swift", lines: LineRange(start: 40, end: 40)),
    ])

    @Test("a presentation completes, and each step's display arrives in order, only once that step has started playing")
    func completesWithDisplaysInOrder() async throws {
        let synthesizer = ScriptedSynthesizer(gated: true)
        let rig = Rig(synthesizer: synthesizer)
        try await rig.startTurn()
        defer { synthesizer.releaseAll() }

        rig.present(Self.script)
        try await rig.waitUntil("step 1 to be queued") { synthesizer.generatedCount == 1 }
        #expect(rig.displayed == nil, "step 1 is queued, not playing: nothing is shown yet")

        synthesizer.release()
        try await rig.waitForPlaying("step 1 to play")
        #expect(rig.displayed == DisplayRequest(
            panel: .changes, command: .showDiff(path: "Sources/A.swift", lines: LineRange(start: 12, end: 18))))
        // Step 2 went to synthesis when step 1 STARTED, and is now fully
        // rendered and waiting behind it — still not shown.
        try await rig.waitUntil("step 2 to be queued") { synthesizer.generatedCount == 2 }
        synthesizer.release()
        try await Task.sleep(for: .milliseconds(50))
        await rig.engine.drain()
        #expect(rig.displayed?.command == .showDiff(path: "Sources/A.swift", lines: LineRange(start: 12, end: 18)))

        await rig.finishPlaying()
        try await rig.waitForPlaying("step 2 to play")
        #expect(rig.displayed == DisplayRequest(
            panel: .changes, command: .showDiff(path: "Sources/B.swift", lines: LineRange(start: 40, end: 40))))

        try await rig.waitUntil("step 3 to be queued") { synthesizer.generatedCount == 3 }
        synthesizer.release()
        await rig.finishPlaying()
        try await rig.waitForPlaying("step 3 to play")
        // Step 3 repeats step 2's file and lines: nothing is fired again.
        #expect(rig.displayed?.command == .showDiff(path: "Sources/B.swift", lines: LineRange(start: 40, end: 40)))
        #expect(rig.result.get() == nil, "not finished while the last step plays")

        await rig.finishPlaying()
        #expect(try await rig.answer() == .success("completed: spoke all 3 steps"))
        #expect(synthesizer.generated.map(\.text) == Self.script.steps.map(\.say))
        #expect(rig.steps == [
            .presentStep(step: 1, of: 3, file: "Sources/A.swift", lines: "12-18"),
            .presentStep(step: 2, of: 3, file: "Sources/B.swift", lines: "40"),
            .presentStep(step: 3, of: 3, file: nil, lines: nil),
        ])
        #expect(rig.finishes == ["completed: spoke all 3 steps"])
        _ = await rig.engine.stop()
    }

    @Test("a barge-in mid-presentation answers the call as stopped, before the agent is interrupted, and enqueues nothing more")
    func bargeInStops() async throws {
        let synthesizer = ScriptedSynthesizer(gated: true)
        let rig = Rig(synthesizer: synthesizer)
        try await rig.startTurn()

        rig.present(Self.script)
        synthesizer.release()
        try await rig.waitForPlaying("step 1 to play")
        try await rig.waitUntil("step 2 to be queued") { synthesizer.generatedCount == 2 }

        rig.engine.interrupt()
        #expect(try await rig.answer() == .success("stopped during step 1 of 3 (barge-in)"))

        // The finish is recorded before the reducer's BARGE-IN line, and the
        // agent's interrupt follows it.
        let events = rig.sink.events
        let finish = try #require(events.firstIndex { $0.kind.name == "present.finish" })
        let bargeIn = try #require(events.firstIndex {
            if case .raw(let line) = $0.kind { line.hasPrefix("BARGE-IN") } else { false }
        })
        #expect(finish < bargeIn)
        #expect(rig.harness.interruptCount == 1)

        // Step 2, queued before the barge-in, is dropped by the epoch; nothing
        // else is ever asked for, and nothing finishes twice.
        synthesizer.releaseAll()
        try await Task.sleep(for: .milliseconds(100))
        await rig.engine.drain()
        #expect(synthesizer.generatedCount == 2)
        #expect(rig.finishes.count == 1)
        _ = await rig.engine.stop()
    }

    /// A push-to-talk press while the first step plays, with nothing of the
    /// reply heard yet, is a continuation, not a barge-in (the client's
    /// `isContinuation`): the presentation stops with that reason, and before
    /// the continuation's own interrupt reaches the agent.
    @Test("a continuation mid-presentation answers the call as stopped, before the agent is interrupted")
    func continuationStops() async throws {
        let rig = Rig(synthesizer: ScriptedSynthesizer()) { $0.micMode = .pushToTalk }
        try await rig.startTurn()
        rig.present(Self.script)
        try await rig.waitForPlaying("step 1 to play")

        rig.engine.micPress()
        #expect(try await rig.answer() == .success("stopped during step 1 of 3 (continuation)"))
        let events = rig.sink.events
        let finish = try #require(events.firstIndex { $0.kind.name == "present.finish" })
        let continuation = try #require(events.firstIndex {
            if case .raw(let line) = $0.kind { line.hasPrefix("CONTINUE") } else { false }
        })
        #expect(finish < continuation)
        #expect(rig.harness.interruptCount == 1)
        _ = await rig.engine.stop()
    }

    /// INV-PRESENT-no-step-enqueued-during-approval, through the real approval
    /// queue: step 1 plays, step 2 is already queued when the ask lands, so step
    /// 2 plays — and step 3 is held from step 2's start until the decision.
    @Test("with an approval pending no step is enqueued; the presentation resumes after the decision",
          .tags(.security))
    func approvalHoldsTheNextStep() async throws {
        let synthesizer = ScriptedSynthesizer()          // instant: generated == enqueued
        let rig = Rig(synthesizer: synthesizer)
        try await rig.startTurn()
        let texts = { synthesizer.generated.map(\.text) }

        rig.present(Self.script)
        try await rig.waitForPlaying("step 1 to play")
        try await rig.waitUntil("step 2 to be queued") { texts().contains(Self.script.steps[1].say) }

        rig.harness.emit(.permissionAsk(PermissionAsk(
            requestID: "req_present", toolName: "Bash", displayName: "Bash",
            inputSummary: "swift test", rawArgument: "swift test")))
        try await rig.waitUntil("the ask to park") {
            rig.kinds.contains { if case .raw(let line) = $0 { line.hasPrefix("perm ASK Bash") } else { false } }
        }

        await rig.finishPlaying()                        // step 1 ends; step 2 starts with the ask parked
        try await rig.waitUntil("step 2 to start and the hold") { rig.has("present.pause") }
        #expect(rig.steps.count == 2)
        // Held: give a wrongly-enqueued step 3 every chance to show up.
        try await Task.sleep(for: .milliseconds(300))
        await rig.engine.drain()
        #expect(!texts().contains(Self.script.steps[2].say), "step 3 must not be enqueued while the ask is pending")
        #expect(!rig.has("present.resume"))

        rig.engine.decidePermission(requestID: "req_present", .allowOnce)
        try await rig.waitUntil("step 3 to be enqueued after the decision") {
            texts().contains(Self.script.steps[2].say)
        }
        #expect(rig.has("present.resume"))

        // Play out whatever is queued — step 2, the announcement, step 3.
        let deadline = Date().addingTimeInterval(5)
        while rig.result.get() == nil, Date() < deadline {
            if rig.audio.isPlaying { await rig.finishPlaying() }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(try await rig.answer() == .success("completed: spoke all 3 steps, paused once for an approval"))
        _ = await rig.engine.stop()
    }

    @Test("a step the pipeline drops finishes the presentation, and the call does not hang")
    func droppedStepFinishes() async throws {
        let synthesizer = FailingSynthesizer()
        let rig = Rig(synthesizer: synthesizer)
        try await rig.startTurn()

        rig.present(PresentationScript(steps: [
            PresentationStep(say: "This one plays."),
            PresentationStep(say: "This one cannot be spoken."),
        ]))
        #expect(try await rig.answer() == .success("stopped during step 2 of 2 (step 2 could not be spoken)"))
        _ = await rig.engine.stop()
    }

    @Test("stop() answers a waiting present call, and the finish is in the trace")
    func stopAnswersTheCall() async throws {
        let rig = Rig(synthesizer: ScriptedSynthesizer())
        try await rig.startTurn()
        rig.present(Self.script)
        try await rig.waitForPlaying("step 1 to play")

        _ = await rig.engine.stop()
        #expect(try await rig.answer() == .success("stopped during step 1 of 3 (session ended)"))
        #expect(rig.finishes == ["stopped during step 1 of 3 (session ended)"])
        // Recorded before the recorder closed: it precedes the engine-stop line.
        let names = rig.kinds.map(\.name)
        #expect(names.firstIndex(of: "present.finish")! < names.firstIndex(of: "engine.stop")!)
    }

    @Test("a second present while one is running is refused, and the first carries on")
    func secondPresentRefused() async throws {
        let rig = Rig(synthesizer: ScriptedSynthesizer())
        try await rig.startTurn()
        rig.present(Self.script)
        try await rig.waitForPlaying("step 1 to play")

        #expect(await rig.engine.present(Self.script) == .failure(.failed("already presenting")))
        #expect(rig.result.get() == nil)
        await rig.finishPlaying()
        try await rig.waitForPlaying("step 2 to play")
        #expect(rig.steps.count == 2)
        _ = await rig.engine.stop()
        #expect(try await rig.answer() == .success("stopped during step 2 of 3 (session ended)"))
    }

    @Test("the 120 s wall-clock cap finishes a presentation that is still running")
    func capFinishes() async throws {
        let rig = Rig(synthesizer: ScriptedSynthesizer())
        try await rig.startTurn()
        rig.present(Self.script)
        try await rig.waitForPlaying("step 1 to play")

        rig.clock.advance(by: 119)
        rig.ticks.fire(at: rig.clock.now)
        await rig.engine.drain()
        #expect(rig.result.get() == nil, "still inside the cap")

        rig.clock.advance(by: 1)
        rig.ticks.fire(at: rig.clock.now)
        await rig.engine.drain()
        #expect(try await rig.answer() == .success("stopped during step 1 of 3 (timed out)"))
        _ = await rig.engine.stop()
    }

    @Test("the turn ending under a presentation finishes it")
    func turnEndFinishes() async throws {
        let rig = Rig(synthesizer: ScriptedSynthesizer())
        try await rig.startTurn()
        rig.present(Self.script)
        try await rig.waitForPlaying("step 1 to play")

        rig.harness.emit(.turnDone(isError: true, message: nil))
        #expect(try await rig.answer() == .success("stopped during step 1 of 3 (turn ended)"))
        _ = await rig.engine.stop()
    }

    @Test("a present call on a session that is not running is refused at once")
    func notRunningRefused() async {
        let rig = Rig(synthesizer: ScriptedSynthesizer())
        #expect(await rig.engine.present(Self.script)
            == .failure(.failed("display unavailable: session ended")))
    }
}
