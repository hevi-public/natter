import AVFoundation
import Foundation
import NatterProtocol
import NatterSupport
import Testing
@testable import NatterSpeech

/// The first direct tests of `SpeechPipeline` (natter#191; its README noted it
/// had none). Both stages run for real, over a stub synthesizer and a stub
/// `play` rather than an audio device, on a `ManualClock` so every duration
/// is exact.
private enum PipelineHarness {
    /// Rendering "takes" whatever `render` does to the clock, and fails if it
    /// throws. The file it returns is empty: `convert` below ignores it.
    final class StubSynthesizer: Synthesizer {
        private let render: @Sendable (String) throws -> Void
        /// What nil resolves to; nil keeps the protocol's pass-through.
        private let defaultVoice: String?

        init(defaultVoice: String? = nil, _ render: @escaping @Sendable (String) throws -> Void) {
            self.defaultVoice = defaultVoice
            self.render = render
        }

        func resolvedVoice(_ voice: String?) -> String? {
            voice ?? defaultVoice
        }

        func generate(text: String, voice: String?) async throws -> URL {
            try render(text)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("natter-timing-\(UUID().uuidString).wav")
            try Data().write(to: url)
            return url
        }

        func shutdown() {}
    }

    struct RenderFailed: Error {}

    /// What the pipeline told its host, in the order it said it.
    enum Hook: Equatable {
        case spokenStart
        case spokenEnd(cancelled: Bool)
        case timing(SpeechTiming)
    }

    static let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!

    /// Every sentence converts to 1.5 s of audio, whatever its wav holds.
    static let audioSeconds = 1.5

    static func buffer() -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(audioSeconds * format.sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)
        buffer?.frameLength = frames
        return buffer
    }

    /// Runs one pipeline over `requests` to completion and returns every hook
    /// it fired. Both stages end once the queue is finished and drained, so
    /// awaiting their tasks is what "done" means — no hook can arrive later.
    static func run(
        _ requests: [SpeechRequest],
        epoch: Epoch,
        clock: ManualClock,
        synthesizer: StubSynthesizer,
        convert: @escaping @Sendable () -> AVAudioPCMBuffer? = { PipelineHarness.buffer() },
        play: @escaping @Sendable (AVAudioPCMBuffer, @escaping @Sendable () -> Bool) async -> Void
    ) async -> [Hook] {
        let (hooks, record) = AsyncStream<Hook>.makeStream()
        let (pipeline, tasks) = SpeechPipeline.start(
            synthesizer: synthesizer, epoch: epoch, clock: clock,
            playbackFormat: Self.format,
            convert: { _, _ in convert() },
            play: play,
            onSpokenStart: { _ in record.yield(.spokenStart) },
            onSpokenEnd: { _, cancelled, _ in record.yield(.spokenEnd(cancelled: cancelled)) },
            // Drops are `SpeechPipelineSignalTests`' subject (natter#204); these
            // tests pin timing and its order among start and end only.
            onSpeechDropped: { _ in },
            onTiming: { record.yield(.timing($0)) })
        for request in requests { pipeline.enqueue(request) }
        pipeline.finish()
        for task in tasks { await task.value }
        record.finish()
        var seen: [Hook] = []
        for await hook in hooks { seen.append(hook) }
        return seen
    }
}

/// natter#191: what the pipeline reports about each sentence — how long it
/// took to render and to play. Also pins where the reports sit among the hooks
/// the host already relies on: a sentence's synthesis report before its
/// `onSpokenStart`, its playback report before its `onSpokenEnd`.
@Suite(.timeLimit(.minutes(1)))
struct SpeechPipelineTimingTests {
    @Test("a sentence heard to the end reports its render time, its length, and both playback durations")
    func heardToTheEnd() async {
        let clock = ManualClock()
        let epoch = Epoch()
        let hooks = await PipelineHarness.run(
            [SpeechRequest(text: "Hello there, how are you?", type: .reply, voice: "af_heart", epoch: 0)],
            epoch: epoch, clock: clock,
            synthesizer: PipelineHarness.StubSynthesizer { _ in clock.advance(by: 0.75) },
            play: { _, _ in clock.advance(by: 1.5) })
        #expect(hooks == [
            .timing(.synthesized(SpeechTiming.Synthesis(
                sentence: 1, type: .reply, voice: "af_heart",
                characters: 25, words: 5, seconds: 0.75, outcome: .rendered))),
            .spokenStart,
            .timing(.played(SpeechTiming.Playback(
                sentence: 1, type: .reply, audioSeconds: 1.5, playedSeconds: 1.5, cancelled: false))),
            .spokenEnd(cancelled: false),
        ])
    }

    @Test("a barge-in mid-sentence reports how far playback got, against the audio's full length, as cancelled")
    func cutOffByBargeIn() async {
        let clock = ManualClock()
        let epoch = Epoch()
        let hooks = await PipelineHarness.run(
            [SpeechRequest(text: "Allow the edit?", type: .announcement, voice: nil, epoch: 0)],
            epoch: epoch, clock: clock,
            synthesizer: PipelineHarness.StubSynthesizer { _ in clock.advance(by: 0.5) },
            play: { _, _ in
                clock.advance(by: 0.5)
                _ = epoch.bump()
            })
        #expect(hooks == [
            .timing(.synthesized(SpeechTiming.Synthesis(
                sentence: 1, type: .announcement, voice: nil,
                characters: 15, words: 3, seconds: 0.5, outcome: .rendered))),
            .spokenStart,
            .timing(.played(SpeechTiming.Playback(
                sentence: 1, type: .announcement, audioSeconds: 1.5, playedSeconds: 0.5, cancelled: true))),
            .spokenEnd(cancelled: true),
        ])
    }

    @Test("a failed render is reported as failed and never played, and the next sentence is numbered after it")
    func failedRender() async {
        let clock = ManualClock()
        let epoch = Epoch()
        let hooks = await PipelineHarness.run(
            [
                SpeechRequest(text: "Broken.", type: .reply, voice: nil, epoch: 0),
                SpeechRequest(text: "Fine now.", type: .reply, voice: nil, epoch: 0),
            ],
            epoch: epoch, clock: clock,
            synthesizer: PipelineHarness.StubSynthesizer { text in
                clock.advance(by: 0.25)
                if text == "Broken." { throw PipelineHarness.RenderFailed() }
            },
            play: { _, _ in clock.advance(by: 1.5) })
        #expect(hooks == [
            .timing(.synthesized(SpeechTiming.Synthesis(
                sentence: 1, type: .reply, voice: nil,
                characters: 7, words: 1, seconds: 0.25, outcome: .failed))),
            .timing(.synthesized(SpeechTiming.Synthesis(
                sentence: 2, type: .reply, voice: nil,
                characters: 9, words: 2, seconds: 0.25, outcome: .rendered))),
            .spokenStart,
            .timing(.played(SpeechTiming.Playback(
                sentence: 2, type: .reply, audioSeconds: 1.5, playedSeconds: 1.5, cancelled: false))),
            .spokenEnd(cancelled: false),
        ])
    }

    @Test("a render the epoch overtook is reported as superseded and not played; a request already stale is not counted")
    func supersededRender() async {
        let clock = ManualClock()
        let epoch = Epoch()
        let hooks = await PipelineHarness.run(
            [
                SpeechRequest(text: "Interrupted here.", type: .reply, voice: nil, epoch: 0),
                SpeechRequest(text: "Never rendered.", type: .reply, voice: nil, epoch: 0),
                SpeechRequest(text: "After the barge-in.", type: .reply, voice: nil, epoch: 1),
            ],
            epoch: epoch, clock: clock,
            synthesizer: PipelineHarness.StubSynthesizer { text in
                clock.advance(by: 0.5)
                if text == "Interrupted here." { _ = epoch.bump() }
            },
            play: { _, _ in clock.advance(by: 1.5) })
        #expect(hooks == [
            .timing(.synthesized(SpeechTiming.Synthesis(
                sentence: 1, type: .reply, voice: nil,
                characters: 17, words: 2, seconds: 0.5, outcome: .superseded))),
            .timing(.synthesized(SpeechTiming.Synthesis(
                sentence: 2, type: .reply, voice: nil,
                characters: 19, words: 3, seconds: 0.5, outcome: .rendered))),
            .spokenStart,
            .timing(.played(SpeechTiming.Playback(
                sentence: 2, type: .reply, audioSeconds: 1.5, playedSeconds: 1.5, cancelled: false))),
            .spokenEnd(cancelled: false),
        ])
    }

    @Test("a sentence asked for in the default voice is recorded in the voice the synthesizer resolved it to")
    func defaultVoiceIsNamed() async {
        let clock = ManualClock()
        let epoch = Epoch()
        let hooks = await PipelineHarness.run(
            [
                SpeechRequest(text: "Default voice.", type: .reply, voice: nil, epoch: 0),
                SpeechRequest(text: "Chosen voice.", type: .reply, voice: "bf_emma", epoch: 0),
            ],
            epoch: epoch, clock: clock,
            synthesizer: PipelineHarness.StubSynthesizer(defaultVoice: "af_heart") { _ in },
            play: { _, _ in })
        let voices = hooks.compactMap { hook -> String?? in
            guard case .timing(.synthesized(let s)) = hook else { return nil }
            return s.voice
        }
        #expect(voices == ["af_heart", "bf_emma"])
    }
}

@Suite(.timeLimit(.minutes(1)))
struct SpeechPipelineEpochTests {
    /// INV-EPOCH-double-check, tested directly for the first time: the card
    /// named the gap (only `ReplayScenarioTests.speechBargeIn` covered it, end
    /// to end), and this harness is what made a narrower test cheap.
    @Test("a barge-in landing during the wav conversion stops the sentence before it starts (INV-EPOCH-double-check)")
    func bargeInDuringConversion() async {
        let clock = ManualClock()
        let epoch = Epoch()
        let hooks = await PipelineHarness.run(
            [SpeechRequest(text: "Too late.", type: .reply, voice: nil, epoch: 0)],
            epoch: epoch, clock: clock,
            synthesizer: PipelineHarness.StubSynthesizer { _ in clock.advance(by: 0.5) },
            convert: {
                _ = epoch.bump()
                return PipelineHarness.buffer()
            },
            play: { _, _ in Issue.record("a cancelled sentence reached play") })
        #expect(hooks == [
            .timing(.synthesized(SpeechTiming.Synthesis(
                sentence: 1, type: .reply, voice: nil,
                characters: 9, words: 2, seconds: 0.5, outcome: .rendered))),
        ])
    }
}
