import AVFoundation
import CoreAudio
import Foundation
import NatterAudio
import Testing

/// The push-to-talk gate an open mic presents. `NatterSupport.GateFlag` is the
/// real one; declared here so this target keeps its two dependencies.
private struct AlwaysOpenGate: MicGateReading {
    func isOpen() -> Bool { true }
}

/// Is there a default input AND a default output device right now?
///
/// Asked of CoreAudio rather than of `AVAudioEngine`, because building an
/// engine to find out is the very thing the condition is meant to gate — and
/// because this needs no microphone permission to answer. Both development
/// machines (the Mac mini and this one) answer false; the MacBook Air answers
/// true.
private func hasMicrophoneAndSpeakers() -> Bool {
    func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioObjectID {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr ? device : AudioObjectID(kAudioObjectUnknown)
    }
    return defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
        != AudioObjectID(kAudioObjectUnknown)
        && defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
        != AudioObjectID(kAudioObjectUnknown)
}

/// The one thing about natter#49's fix that no scripted backend can establish:
/// that the liveness signal the whole recovery policy is judged by exists on
/// real hardware.
///
/// `AudioRecoveryPolicy` declares recovery only when `inputRenderCount` and
/// `outputRenderCount` have both moved (ADR 0014,
/// `INV-AUDIORECOVERY-single-writer`). Every other test in the tree drives
/// those counters through `ScriptedAudioBackend.pulseRender()`, which proves
/// the policy reads them correctly and nothing whatever about whether the mic
/// tap and the mixer tap actually fire. This test is the check the owner runs
/// on his MacBook Air; it skips everywhere else, which is the point.
struct RenderCountersLivenessTests {
    @Test(
        "on a Mac with real audio devices, both render counters advance within a second of start — the owner's MacBook Air check for natter#49",
        .tags(.needsAudio),
        .enabled(
            if: hasMicrophoneAndSpeakers(),
            "no default input and/or output device: this Mac cannot answer the question")
    )
    func bothCountersAdvanceOnALiveGraph() async throws {
        let backend = try AVAudioBackend()
        // AEC off deliberately: it is the weaker of the two configurations
        // (ADR 0014's last consequence — with voice processing ON the two halves
        // share one unit, so input-alive corroborates output-alive; with it off
        // they are independent). If the counters move here, they move either way.
        _ = try backend.configure(echoCancellation: false)
        guard let analyzerFormat = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)
        else {
            Issue.record("could not build the analyzer format")
            return
        }
        // Gate OPEN, but the input counter is incremented ahead of the gate check
        // anyway — the card says why (push-to-talk must not read as a dead graph).
        try backend.installMicTap(
            gate: AlwaysOpenGate(),
            analyzerFormat: analyzerFormat,
            onLevel: { _ in },
            onBuffer: { _ in })
        try backend.start()
        defer { backend.stop() }

        // Nothing is played: the mixer renders every cycle the output pulls it,
        // silence included, which is exactly the claim being checked.
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline,
              backend.inputRenderCount == 0 || backend.outputRenderCount == 0 {
            try? await Task.sleep(for: .milliseconds(25))
        }
        // A zero INPUT count on a Mac that has a microphone most likely means
        // this process has not been granted microphone access, not that the tap
        // is wrong — check System Settings › Privacy & Security › Microphone.
        #expect(backend.inputRenderCount > 0, "the mic tap never fired")
        #expect(backend.outputRenderCount > 0, "the main mixer tap never fired")
    }

    @Test(
        "on a Mac with real audio devices, a short buffer reports .playedThrough — the callback natter#49's drop detection rests on",
        .tags(.needsAudio),
        .enabled(
            if: hasMicrophoneAndSpeakers(),
            "no default input and/or output device: this Mac cannot answer the question")
    )
    func aRealBufferPlaysThrough() async throws {
        // The riskiest assumption in natter#49's fourth commit, and the one no
        // scripted backend can test: that `scheduleBuffer`'s `.dataPlayedBack`
        // callback actually arrives within the buffer's duration plus the
        // 300 ms grace. If it does not, EVERY sentence reads as `.dropped` and
        // every sentence is replayed — the fix would be worse than the bug.
        // `ScriptedAudioBackend` and `NullAudioBackend` both answer
        // `.playedThrough` by construction, so only this can find that out.
        let backend = try AVAudioBackend()
        _ = try backend.configure(echoCancellation: false)
        try backend.start()
        defer { backend.stop() }

        let format = backend.playbackFormat
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format, frameCapacity: AVAudioFrameCount(0.2 * format.sampleRate))
        else {
            Issue.record("could not build a playback buffer")
            return
        }
        // Silence: audible output is not the claim, a rendered frame is.
        buffer.frameLength = buffer.frameCapacity

        let outcome = await backend.play(buffer) { true }
        #expect(outcome == .playedThrough,
                "a buffer nobody cancelled, on a graph nobody disturbed, must not read as dropped")
    }
}
