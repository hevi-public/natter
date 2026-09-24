import Foundation
import NatterAgent
import NatterAudio
import NatterSpeech
import NatterSupport
import NatterTestSupport
import NatterTrace
import Testing
@testable import NatterComposition
import NatterProtocol

/// The whole `VoiceSession` over null audio/STT/TTS and a scripted harness: the
/// Swift twin of `scripts/verify-typed.sh --headless`. One typed turn, and
/// the recorder must show the same stages the probe greps for, in order.
struct HeadlessEngineTypedTurnTests {
    private func lines(_ sink: InMemorySink) -> [String] {
        sink.events.compactMap { event in
            if case .raw(let line) = event.kind { return line }
            return nil
        }
    }

    /// Polls the recorder until `predicate` holds or `seconds` pass. The
    /// pumps are real detached tasks, so wall time is unavoidable here; the
    /// bound is generous and the normal path finishes in well under a second.
    private func waitUntil(_ seconds: Double, _ predicate: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !predicate(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test("a typed turn records SEND, clde ready, clde turnDone, play start, play end in order")
    func typedTurnStages() async throws {
        let clock = ManualClock()
        let ticks = ManualTickSource()
        let sink = InMemorySink()
        let harness = ScriptedHarness { _, turn in
            // The CLI's init event arrives with the first turn, so `ready`
            // follows SEND exactly as it does in a live trace.
            (turn == 0 ? [.ready(session: "scripted-session", model: "scripted-model")] : [])
                + [.delta("Hello there."), .blockDone, .turnDone(isError: false, message: nil)]
        }
        let backends = PipelineBackends(
            microphoneAuthorization: {},
            provisionsLocalVoices: false,
            speechSource: { _ in NullSpeechSource() },
            audio: { NullAudioBackend() },
            harness: { _ in harness },
            synthesizer: { _ in NullSynthesizer(secondsPerWord: 0, silentDuration: 0.05) }
        )
        var config = ChatConfig()
        config.auditoryCues = false        // no NSSound in a test process
        let engine = VoiceSession(
            config: config, clock: clock, tickSource: ticks,
            backends: backends, traceSinks: [sink]
        )

        await engine.start()
        #expect(await engine.status == .listening)
        #expect(ticks.listenerCount == 1)

        engine.sendText("hi")
        await waitUntil(10) { lines(sink).contains { $0.hasPrefix("play end") } }

        // 40 ticks: the 40th carries the `tick alive` heartbeat (it counts
        // ticks, not seconds). The clock is deliberately NOT advanced between
        // fires: the lag watchdog measures `clock.now − produced` when the
        // actor gets to the tick, so moving the clock ahead of consumption
        // would fabricate a `tick consumer lag` line — the very regression
        // metric this test asserts stays at zero.
        for _ in 0..<40 {
            ticks.fire(at: clock.now)
        }
        await waitUntil(5) { lines(sink).contains { $0.hasPrefix("tick alive") } }

        let final = await engine.stop()
        #expect(final.claudeSessionID == "scripted-session")
        #expect(harness.sent == ["hi"])
        #expect(harness.shutdownCount == 1)
        #expect(sink.isClosed)

        let recorded = lines(sink)
        let wanted = ["text hi", "SEND hi", "clde ready scripted", "clde turnDone err=false",
                      "play start", "play end reply", "tick alive"]
        let positions = wanted.map { prefix in recorded.firstIndex { $0.hasPrefix(prefix) } }
        #expect(positions.allSatisfy { $0 != nil }, "missing stages in \(recorded)")
        let found = positions.compactMap { $0 }
        #expect(found == found.sorted(), "stages out of order: \(zip(wanted, positions).map { "\($0)@\(String(describing: $1))" })")
        // "app projection mismatch" is the PR 6.3 check: the client's wire-derived
        // view of the transcript against the server's own copy, compared on every
        // published frame (DEBUG, report-only — so nothing but an assertion like this
        // notices).
        for bad in ["EVENT LOOP STALL", "tick consumer lag", "FAILED",
                    "app projection mismatch"] {
            #expect(!recorded.contains { $0.contains(bad) }, "\(bad) must not appear in \(recorded)")
        }
        #expect(sink.events.first?.kind.name == "engine.start")
        #expect(sink.events.last?.kind == .engineStop)
        #expect(final.transcript.map(\.role) == [.user, .assistant])
        #expect(final.transcript.last?.text == "Hello there.")
    }

    /// The finding PR 6.2 ended on, as a regression test.
    ///
    /// Until 6.3 the server's fan-out reached the client through two detached pumps,
    /// so the client's view of the conversation lagged it by one event: the frame
    /// published at the end of handling an event described the state BEFORE that
    /// event. Harmless while the frame was built from the engine's own copy; fatal
    /// once it is built from the wire. The link hands envelopes over synchronously
    /// now, and what that means is exactly this: after one `sendText` has been
    /// handled, the newest frame already has the user's turn in it — no sleeping, no
    /// polling, no second event.
    @Test("the frame published for an event already reflects that event's server messages")
    func frameReflectsItsOwnEvent() async throws {
        let clock = ManualClock()
        let sink = InMemorySink()
        // The harness produces nothing: the only thing that can put a row in the
        // transcript is the send itself, which is the point.
        let harness = ScriptedHarness { _, _ in [] }
        let backends = PipelineBackends(
            microphoneAuthorization: {},
            provisionsLocalVoices: false,
            speechSource: { _ in NullSpeechSource() },
            audio: { NullAudioBackend() },
            harness: { _ in harness },
            synthesizer: { _ in NullSynthesizer(secondsPerWord: 0, silentDuration: 0.05) }
        )
        var config = ChatConfig()
        config.auditoryCues = false
        let engine = VoiceSession(
            config: config, clock: clock, tickSource: ManualTickSource(),
            backends: backends, traceSinks: [sink]
        )
        await engine.start()
        let before = engine.latestSnapshot.get()
        engine.sendText("what time is it")
        // `drain()` returns once the event has been HANDLED — and the frame is
        // published inside that handling, on the way out.
        await engine.drain()
        let frame = try #require(engine.latestSnapshot.get())
        #expect(frame.seq > (before?.seq ?? 0))
        #expect(frame.transcript.map(\.text) == ["what time is it"],
                "the send's own exchangeAccepted is in the frame the send produced")
        #expect(frame.transcript.map(\.role) == [.user])
        #expect(frame.status == .thinking, "and so is the phase that send moved it to")
        let final = await engine.stop()
        #expect(final.transcript.map(\.text) == ["what time is it"])
        #expect(!lines(sink).contains { $0.hasPrefix("app projection mismatch") })
    }

    /// natter#103 end to end: the real engine, server, wire and client fold, with
    /// the DEBUG strict check (`app projection mismatch`) comparing the fold with
    /// the server's own transcript on every published frame. The reply is the
    /// shape a real CLI stream has — the text block's stop BEFORE the tool
    /// call (since natter#167 its `assistant` line, which carries the input),
    /// and the tool block's own stop after it.
    @Test("a reply split by a tool call is two bubbles with the tool line between, and the wire agrees with the server")
    func splitReplyIsTwoBubbles() async throws {
        let sink = InMemorySink()
        let harness = ScriptedHarness { _, turn in
            (turn == 0 ? [.ready(session: "scripted-session", model: "scripted-model")] : [])
                + [.delta("I'll read the notes file."), .blockDone,
                   .toolUse(name: "Read", rawArgument: "/Users/hevi/notes.md", rawArgumentIsStructured: false), .blockDone,
                   .delta("It says the kettle gets descaled every Tuesday."), .blockDone,
                   .turnDone(isError: false, message: nil)]
        }
        let backends = PipelineBackends(
            microphoneAuthorization: {},
            provisionsLocalVoices: false,
            speechSource: { _ in NullSpeechSource() },
            audio: { NullAudioBackend() },
            harness: { _ in harness },
            synthesizer: { _ in NullSynthesizer(secondsPerWord: 0, silentDuration: 0.05) }
        )
        var config = ChatConfig()
        config.auditoryCues = false
        let engine = VoiceSession(
            config: config, clock: ManualClock(), tickSource: ManualTickSource(),
            backends: backends, traceSinks: [sink]
        )
        await engine.start()
        engine.sendText("read notes")
        await waitUntil(10) { lines(sink).contains { $0.hasPrefix("clde turnDone err=false") } }
        await engine.drain()

        let final = await engine.stop()
        let recorded = lines(sink)
        #expect(recorded.contains { $0.hasPrefix("clde turnDone err=false") },
                "the scripted turn must have finished: \(recorded)")
        #expect(final.transcript.map(\.role) == [.user, .assistant, .notice, .assistant])
        #expect(final.transcript.map(\.text) == [
            "read notes", "I'll read the notes file.", "[read notes.md…]",
            "It says the kettle gets descaled every Tuesday.",
        ])
        #expect(final.transcript.allSatisfy { $0.isComplete })
        #expect(!recorded.contains { $0.contains("app projection mismatch") },
                "the client's fold must match the server's transcript on every frame")
    }
}

/// The composition function (PR 6.4): one call, a correctly paired engine and view
/// model, and the three things pairing them by hand gets wrong (N3).
@MainActor
struct InProcessCompositionTests {
    @Test("the pair is built seeded, attached, and wired to one recorder")
    func pairIsBuiltCorrectly() async throws {
        let sink = InMemorySink()
        let restored = [
            ChatTurn(id: UUID(), role: .user, text: "earlier", isComplete: true),
            ChatTurn(id: UUID(), role: .assistant, text: "answer", isComplete: true),
        ]
        let harness = ScriptedHarness { _, _ in [] }
        let backends = PipelineBackends(
            microphoneAuthorization: {},
            provisionsLocalVoices: false,
            speechSource: { _ in NullSpeechSource() },
            audio: { NullAudioBackend() },
            harness: { _ in harness },
            synthesizer: { _ in NullSynthesizer(secondsPerWord: 0, silentDuration: 0.05) }
        )
        var config = ChatConfig()
        config.auditoryCues = false
        let (engine, viewModel) = InProcessComposition.make(
            config: config, restoredTranscript: restored,
            restoredPendingSpeech: "  half a sentence  ",
            clock: ManualClock(), tickSource: ManualTickSource(),
            backends: backends, traceSinks: [sink])
        // H9: seeded at construction, with the engine's own normalisation — so a
        // restored conversation never renders blank and selecting it does not bump
        // `updatedAt`. The trimmed pending speech is on the preview line, ready to send.
        #expect(viewModel.transcript == restored)
        #expect(viewModel.partialText == "half a sentence")
        #expect(viewModel.status == .idle, "the seed's status, before anything is published")

        // Attached to both destinations (H2/H8): the stream feeds the pump, the rescue
        // box the synchronous drain. The drain is the one that can be observed
        // without waiting on the MainActor's queue.
        await engine.start()
        engine.sendText("now")
        await engine.drain()
        viewModel.drainLatest()
        // "half a sentence now": the restored pending speech is an unsent utterance,
        // so typing merges with it rather than discarding it — which is what carrying
        // it across an engine swap is for.
        #expect(viewModel.transcript.map(\.text) == ["earlier", "answer", "half a sentence now"])
        #expect(viewModel.transcript.prefix(2).map(\.id) == restored.map(\.id),
                "the restored rows keep the ids the app stored them under")

        // The view model's diagnostics land in the engine's recorder, not a second one.
        viewModel.diagnostics?("ui rescue test")
        await engine.drain()
        _ = await engine.stop()
        let lines = sink.events.compactMap { event -> String? in
            if case .raw(let line) = event.kind { return line } else { return nil }
        }
        #expect(lines.contains("app  ui rescue test"))
        #expect(!lines.contains { $0.hasPrefix("app projection mismatch") })
    }
}
