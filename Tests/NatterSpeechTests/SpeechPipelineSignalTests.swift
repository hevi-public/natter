import AVFoundation
import Foundation
import NatterProtocol
import NatterSpeech
import NatterSupport
import Synchronization
import Testing

/// `SpeechPipeline`'s three signals and the id each carries (natter#204,
/// 2026-09-28). The pipeline used to `continue` past a request in six places
/// without telling anyone; a presentation waiting for its step's start or end
/// would then wait forever. Each of those places now reports the request as
/// dropped, and these tests reach all six, one at a time, with stand-ins for
/// the synthesizer, the wav→buffer conversion and the player — no audio
/// device.
///
/// They are also the first direct test of `INV-EPOCH-double-check`: the last
/// one bumps the epoch inside the conversion and shows the line is dropped at
/// the re-check rather than played. The card's end-to-end verifier
/// (`ReplayScenarioTests.speechBargeIn`) is unchanged.
struct SpeechPipelineSignalTests {
    enum Signal: Equatable {
        case started(SpeechID)
        case ended(SpeechID, cancelled: Bool, type: SpeechType)
        case dropped(SpeechID)
    }

    /// Records the signals in order and lets a test wait for a count of them.
    final class Recorder: Sendable {
        private let signals = Mutex<[Signal]>([])
        func record(_ signal: Signal) { signals.withLock { $0.append(signal) } }
        var all: [Signal] { signals.withLock { $0 } }

        func waitFor(count: Int, timeout: TimeInterval = 5) async -> [Signal] {
            let deadline = Date().addingTimeInterval(timeout)
            while all.count < count, Date() < deadline {
                try? await Task.sleep(for: .milliseconds(5))
            }
            return all
        }
    }

    /// A synthesizer that renders instantly, and fails or bumps the epoch for
    /// lines whose text says so.
    final class StubSynthesizer: Synthesizer {
        let epoch: Epoch
        private let generated = Mutex<[String]>([])
        init(epoch: Epoch) { self.epoch = epoch }

        struct Failure: Error {}

        func generate(text: String, voice: String?) async throws -> URL {
            generated.withLock { $0.append(text) }
            if text == "fail synthesis" { throw Failure() }
            if text == "bump during synthesis" { _ = epoch.bump() }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("natter-pipeline-test-\(UUID().uuidString)-\(text.replacingOccurrences(of: " ", with: "_")).wav")
            try Data([0]).write(to: url)
            return url
        }

        func shutdown() {}
        var texts: [String] { generated.withLock { $0 } }
    }

    /// Parks the FIRST `play` until `release()`, so a second line can be
    /// synthesized and left waiting at the playback stage's door.
    final class FirstPlayGate: Sendable {
        private struct State {
            var plays = 0
            var parked: CheckedContinuation<Void, Never>?
            var released = false
        }
        private let state = Mutex(State())

        func play() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = state.withLock { state -> Bool in
                    state.plays += 1
                    guard state.plays == 1, !state.released else { return true }
                    state.parked = continuation
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }

        func release() {
            let parked = state.withLock { state -> CheckedContinuation<Void, Never>? in
                state.released = true
                defer { state.parked = nil }
                return state.parked
            }
            parked?.resume()
        }
    }

    private struct Running {
        let pipeline: SpeechPipeline
        let tasks: [Task<Void, Never>]
        let epoch: Epoch
        let synthesizer: StubSynthesizer
        let recorder: Recorder

        func stop() {
            pipeline.finish()
            for task in tasks { task.cancel() }
        }
    }

    private func start(gate: FirstPlayGate? = nil) -> Running {
        let epoch = Epoch()
        let synthesizer = StubSynthesizer(epoch: epoch)
        let recorder = Recorder()
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let (pipeline, tasks) = SpeechPipeline.start(
            synthesizer: synthesizer,
            epoch: epoch,
            // Timing is `SpeechPipelineTimingTests`' subject (natter#191); a
            // clock nobody advances is enough here.
            clock: ManualClock(),
            playbackFormat: format,
            convert: { wav, format in
                if wav.lastPathComponent.hasSuffix("fail_conversion.wav") { return nil }
                if wav.lastPathComponent.hasSuffix("bump_during_conversion.wav") { _ = epoch.bump() }
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16)
                buffer?.frameLength = 16
                return buffer
            },
            play: { _, _ in await gate?.play() },
            onSpokenStart: { recorder.record(.started($0)) },
            onSpokenEnd: { id, cancelled, type in
                recorder.record(.ended(id, cancelled: cancelled, type: type))
            },
            onSpeechDropped: { recorder.record(.dropped($0)) },
            onTiming: { _ in })
        return Running(
            pipeline: pipeline, tasks: tasks, epoch: epoch, synthesizer: synthesizer,
            recorder: recorder)
    }

    private func request(_ text: String, epoch: Int = 0, id: SpeechID = SpeechID()) -> SpeechRequest {
        SpeechRequest(text: text, type: .reply, voice: nil, epoch: epoch, id: id)
    }

    @Test("a line that plays reports its own id on start and on end")
    func playedLineCarriesItsID() async {
        let running = start()
        defer { running.stop() }
        let id = SpeechID()
        running.pipeline.enqueue(SpeechRequest(text: "hello", type: .announcement, voice: nil, epoch: 0, id: id))
        let signals = await running.recorder.waitFor(count: 2)
        #expect(signals == [.started(id), .ended(id, cancelled: false, type: .announcement)])
    }

    @Test("a synthesis failure reports the line as dropped, and the next line still plays")
    func synthesisFailureIsDropped() async {
        let running = start()
        defer { running.stop() }
        let failing = SpeechID()
        let next = SpeechID()
        running.pipeline.enqueue(request("fail synthesis", id: failing))
        running.pipeline.enqueue(request("after it", id: next))
        let signals = await running.recorder.waitFor(count: 3)
        #expect(signals == [
            .dropped(failing), .started(next), .ended(next, cancelled: false, type: .reply),
        ])
    }

    @Test("a line queued under a stale epoch is dropped before it is synthesized")
    func staleBeforeSynthesisIsDropped() async {
        let running = start()
        defer { running.stop() }
        _ = running.epoch.bump()
        let stale = SpeechID()
        running.pipeline.enqueue(request("too late", epoch: 0, id: stale))
        let signals = await running.recorder.waitFor(count: 1)
        #expect(signals == [.dropped(stale)])
        #expect(running.synthesizer.texts.isEmpty)
    }

    @Test("an epoch bump during synthesis drops the line instead of handing it to playback")
    func staleAfterSynthesisIsDropped() async {
        let running = start()
        defer { running.stop() }
        let id = SpeechID()
        running.pipeline.enqueue(request("bump during synthesis", id: id))
        let signals = await running.recorder.waitFor(count: 1)
        #expect(signals == [.dropped(id)])
    }

    /// The playback stage's first check. Line A plays (parked), line B is
    /// synthesized under a live epoch and handed to the playback stage, which
    /// is busy with A. Line C is enqueued only once A has started, and its
    /// synthesis — which runs only after B has passed the synthesis stage's
    /// own re-check, the stage being sequential — bumps the epoch. So when A
    /// is let go, B is refused at the playback stage's door, before any
    /// conversion: no timing assumption, the order is the stages' own.
    ///
    /// (The first version enqueued C together with A and B, which under a
    /// loaded full-suite run let C's bump land before the slower playback
    /// stage had started A — seen once, 2026-09-28.)
    @Test("an epoch bump while an earlier line plays drops the queued line at the playback stage's first check")
    func staleAtPlaybackEntryIsDropped() async throws {
        let gate = FirstPlayGate()
        let running = start(gate: gate)
        defer {
            gate.release()
            running.stop()
        }
        let playing = SpeechID()
        let queued = SpeechID()
        let bumping = SpeechID()
        running.pipeline.enqueue(request("playing", id: playing))
        running.pipeline.enqueue(request("queued behind it", id: queued))
        #expect(await running.recorder.waitFor(count: 1) == [.started(playing)])
        running.pipeline.enqueue(request("bump during synthesis", id: bumping))
        let before = await running.recorder.waitFor(count: 2)
        #expect(before == [.started(playing), .dropped(bumping)])
        gate.release()
        let signals = await running.recorder.waitFor(count: 4)
        #expect(signals == [
            .started(playing), .dropped(bumping), .ended(playing, cancelled: true, type: .reply),
            .dropped(queued),
        ])
    }

    @Test("a conversion failure reports the line as dropped")
    func conversionFailureIsDropped() async {
        let running = start()
        defer { running.stop() }
        let id = SpeechID()
        running.pipeline.enqueue(request("fail conversion", id: id))
        let signals = await running.recorder.waitFor(count: 1)
        #expect(signals == [.dropped(id)])
    }

    /// `INV-EPOCH-double-check` at the unit level: the epoch matches before the
    /// conversion and moves during it, so only the re-check after it can stop
    /// the line — and it does, without a start.
    @Test("an epoch bump during conversion is caught by the re-check: dropped, never started")
    func staleAfterConversionIsDropped() async {
        let running = start()
        defer { running.stop() }
        let id = SpeechID()
        running.pipeline.enqueue(request("bump during conversion", id: id))
        let signals = await running.recorder.waitFor(count: 1)
        // A little longer, so a start that the re-check failed to stop would
        // have had time to arrive.
        try? await Task.sleep(for: .milliseconds(50))
        #expect(running.recorder.all == [.dropped(id)])
        #expect(signals == [.dropped(id)])
    }

    @Test("a request built without an id gets a fresh one, so existing callers need not name one")
    func defaultIDsAreDistinct() {
        let first = SpeechRequest(text: "a", type: .reply, voice: nil, epoch: 0)
        let second = SpeechRequest(text: "a", type: .reply, voice: nil, epoch: 0)
        #expect(first.id != second.id)
    }
}
