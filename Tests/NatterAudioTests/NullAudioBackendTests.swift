import AVFoundation
import Foundation
import NatterAudio
import Synchronization
import Testing

struct NullAudioBackendPlaybackTests {
    private func silence(seconds: Double, in backend: NullAudioBackend) -> AVAudioPCMBuffer {
        let format = backend.playbackFormat
        let frames = AVAudioFrameCount(seconds * format.sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        return buffer
    }

    @Test("play waits out the buffer's duration when the epoch holds")
    func playsThrough() async {
        let backend = NullAudioBackend()
        let buffer = silence(seconds: 0.25, in: backend)
        let started = Date()
        await backend.play(buffer) { true }
        let elapsed = Date().timeIntervalSince(started)
        // Three 100 ms steps cover 0.25 s; allow scheduler slack above, and
        // nothing below the two full steps that must have happened.
        #expect(elapsed >= 0.2)
        #expect(elapsed < 2.0)
    }

    @Test("play returns within one step once the epoch moves on")
    func honoursEpochBump() async {
        let backend = NullAudioBackend()
        let buffer = silence(seconds: 5, in: backend)
        // Current for the first check (the sentence starts), gone by the second:
        // exactly what a barge-in during the first 100 ms looks like to the loop.
        let checks = Mutex(0)
        let started = Date()
        await backend.play(buffer) {
            checks.withLock { $0 += 1; return $0 == 1 }
        }
        let elapsed = Date().timeIntervalSince(started)
        #expect(elapsed < 1.0, "a 5 s buffer must not be waited out after the epoch bumped")
        #expect(checks.withLock { $0 } == 2)
    }

    @Test("the graph reports AEC as active exactly when it was requested")
    func aecFollowsRequest() throws {
        let backend = NullAudioBackend()
        #expect(try backend.configure(echoCancellation: true).aecActive)
        #expect(try !backend.configure(echoCancellation: false).aecActive)
        #expect(try backend.configure(echoCancellation: true).aecFailure == nil)
    }

    @Test("restartAfterConfigChange never throws and reports the (zero) input rate")
    func restartAfterConfigChangeSucceeds() throws {
        // No device to restart, so this is a no-op mirroring the live
        // backend's call shape for the caller (PR 1.4).
        let backend = NullAudioBackend()
        #expect(try backend.restartAfterConfigChange() == 0)
    }
}
