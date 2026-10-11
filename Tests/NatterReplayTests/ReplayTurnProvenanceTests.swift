import Foundation
import NatterAgent
import NatterAudio
import NatterProtocol
import NatterSpeech
import NatterSupport
import NatterTestSupport
import NatterTrace
import Testing
@testable import NatterComposition

/// natter#243 and natter#245 through the whole stack: the real `VoiceSession` —
/// client, link, server, reducer, the wire, the client's fold — under a
/// `ManualClock`, so the rows it hands back are the ones the app stores.
///
/// Not golden tests, and deliberately: a golden here would pin a decision line, and
/// none of the decisions changed. What these pin is the thing `TraceReplayer.run`
/// returns, the `EngineFinalState` the app persists, and that the strict wire/server
/// comparison stays silent while the clock reads fractions of a second — which is
/// what every other replay scenario already does, and why they would have been the
/// first to fail had a row's time been kept more exactly than the wire can carry it.
///
/// The replay clock starts at the reference date (a whole second since 1970) and
/// every input is stamped relative to it, so `stamp(_:)` below is the second the
/// clock read.
struct ReplayTurnProvenanceTests {
    /// The `ManualClock`'s second `seconds` after its start, cut to the whole second
    /// the way a row's time is.
    private func stamp(_ seconds: Double) -> Date {
        let start = Date(timeIntervalSinceReferenceDate: 0).timeIntervalSince1970
        return Date(timeIntervalSince1970: (start + seconds).rounded(.down))
    }

    private func mismatches(_ replayer: TraceReplayer) -> [String] {
        replayer.recordedLines.filter { $0.hasPrefix("app projection mismatch") }
    }

    /// The stamp of the `SEND` line in a replay's decisions (`    4.25 SEND …`).
    private func sendStamp(_ replayer: TraceReplayer) throws -> Double {
        let line = try #require(replayer.decisions.split(separator: "\n")
            .first { $0.contains("SEND ") })
        return try #require(Double(line.split(separator: " ")[0]))
    }

    @Test("a typed turn is a typed row, each row is stamped with the second it was appended in, and nothing is reported")
    func typedTurn() async throws {
        let replayer = TraceReplayer()
        let final = try await replayer.run(ReplayScript.withTickGrid(
            name: "provenance-typed", from: 0, to: 6,
            inputs: [
                .userText(t: 1.4, text: "what time is it"),
                .harness(1.6, .ready(session: "replay-session", model: "replay-model")),
                .harness(2.7, .delta("It is half past four.")),
                .harness(2.9, .blockDone),
                .playbackStarted(t: 3.0),
                .harness(3.2, .turnDone(isError: false, message: nil)),
                .playbackFinished(t: 3.9),
            ]))
        #expect(final.transcript.map(\.role) == [.user, .assistant])
        #expect(final.transcript.map(\.origin) == [.typed, nil])
        // The send was at 1.4 s and the reply opened at 2.7 s: the whole seconds 1 and 2.
        #expect(final.transcript.map(\.createdAt) == [stamp(1), stamp(2)])
        #expect(mismatches(replayer).isEmpty, "\(mismatches(replayer))")
    }

    @Test("an utterance that was spoken is a spoken row, stamped with the second it was sent in")
    func spokenTurn() async throws {
        let replayer = TraceReplayer()
        let final = try await replayer.run(ReplayScript.withTickGrid(
            name: "provenance-spoken", from: 0, to: 8,
            inputs: [
                .sttPartial(t: 1.3, text: "All"),
                .sttPartial(t: 1.5, text: "All right"),
                .sttPartial(t: 1.9, text: "All right testing"),
                .sttFinal(t: 2.7, text: "All right, testing."),
                .harness(5.1, .ready(session: "replay-session", model: nil)),
                .harness(5.4, .turnDone(isError: false, message: nil)),
            ]))
        let sentAt = try sendStamp(replayer)
        #expect(sentAt > 2.7, "the endpoint fires after the pause, not at the final")
        #expect(replayer.harness.sent == ["All right, testing."])
        #expect(final.transcript.map(\.role) == [.user])
        #expect(final.transcript.map(\.origin) == [.spoken])
        #expect(final.transcript.map(\.createdAt) == [stamp(sentAt)])
        #expect(mismatches(replayer).isEmpty, "\(mismatches(replayer))")
    }

    @Test("what a stopped session hands back, restored into a new one, comes back the same rows with the same ids")
    @MainActor
    func restartKeepsEverything() async throws {
        let replayer = TraceReplayer()
        let first = try await replayer.run(ReplayScript.withTickGrid(
            name: "provenance-restart", from: 0, to: 6,
            inputs: [
                .userText(t: 1.4, text: "what time is it"),
                .harness(1.6, .ready(session: "replay-session", model: "replay-model")),
                .harness(2.7, .delta("It is half past four.")),
                .harness(2.9, .blockDone),
                .playbackStarted(t: 3.0),
                .harness(3.2, .turnDone(isError: false, message: nil)),
                .playbackFinished(t: 3.9),
            ]))
        #expect(first.transcript.map(\.origin) == [.typed, nil])

        // A new session over the same rows, as `AppModel.select` builds one — on a
        // clock that reads a different fraction of a second.
        let sink = InMemorySink()
        let harness = ScriptedHarness { _, _ in [] }
        var config = ChatConfig()
        config.auditoryCues = false
        let (engine, viewModel) = InProcessComposition.make(
            config: config, restoredTranscript: first.transcript,
            clock: ManualClock(now: Date(timeIntervalSinceReferenceDate: 90_000.37)),
            tickSource: ManualTickSource(),
            backends: PipelineBackends(
                microphoneAuthorization: {},
                provisionsLocalVoices: false,
                speechSource: { _ in NullSpeechSource() },
                audio: { NullAudioBackend() },
                harness: { _ in harness },
                synthesizer: { _ in NullSynthesizer(secondsPerWord: 0, silentDuration: 0.05) }
            ),
            traceSinks: [sink])
        #expect(viewModel.transcript == first.transcript, "seeded with the stored rows, provenance and all")
        await engine.start()
        await engine.drain()
        viewModel.drainLatest()
        #expect(viewModel.transcript == first.transcript,
                "the snapshot the new session subscribes with is those rows coming back: same ids, nothing re-stamped")
        let second = await engine.stop()
        #expect(second.transcript == first.transcript)
        let lines = sink.events.compactMap { event -> String? in
            if case .raw(let line) = event.kind { return line }
            return nil
        }
        #expect(!lines.contains { $0.hasPrefix("app projection mismatch") })
    }
}
