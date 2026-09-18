import AVFoundation
import Foundation
import NatterSupport

/// An audio backend for machines with no microphone and no speakers (CI, a
/// Mac mini in a cupboard, the headless probes). No `AVAudioEngine` is ever
/// created: the tap is never installed so no level or buffer is ever
/// delivered, and `play` only waits out the buffer's duration — in the same
/// 100 ms steps and under the same epoch check as the real player, so a
/// barge-in test sees the same early return a user would hear.
///
/// `configure` reports AEC as active whenever it was requested: there is no
/// echo to cancel, and the engine's mic handling (ignore-while-speaking,
/// energy barge-in) should follow the working-device path in headless runs.
public final class NullAudioBackend: AudioBackend {
    public init() {}

    /// Same fixed format the live graph uses (48 kHz mono), built per read
    /// because `AVAudioFormat` is not `Sendable` and this class is.
    public var playbackFormat: AVAudioFormat {
        AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    }

    public func configure(echoCancellation: Bool) throws -> AudioGraphReport {
        AudioGraphReport(aecActive: echoCancellation)
    }

    public func installMicTap(
        gate: any MicGateReading,
        analyzerFormat: AVAudioFormat,
        onLevel: @escaping @Sendable (Float) -> Void,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void
    ) throws {
        // No device: nothing ever arrives. The gate is still the engine's to
        // open and close; there is simply no content behind it.
    }

    public func observeConfigurationChanges(_ onChange: @escaping @Sendable () -> Void) {
        // A machine without audio devices has no device changes to report.
    }

    public func start() throws {}

    public var inputSampleRate: Double { 0 }

    /// Nothing ever renders here, so both counters stay 0 forever — and
    /// `AudioRecoveryPolicy` never runs on this backend anyway, because
    /// `observeConfigurationChanges` never calls its `onChange`.
    public var inputRenderCount: UInt64 { 0 }
    public var outputRenderCount: UInt64 { 0 }

    public func restartAfterConfigChange() throws -> Double {
        // No device: `installMicTap` and `start` are already no-ops on this
        // backend, so there is nothing to redo. Present for protocol
        // conformance so the caller treats both backends identically.
        0
    }

    public func rebuildAfterConfigChange() throws -> AudioGraphReport {
        // Same no-op, and the same AEC answer `configure` gives when it is
        // asked for: on a machine with no echo the working-device path is the
        // one the engine should follow.
        AudioGraphReport(aecActive: true)
    }

    public func play(
        _ buffer: AVAudioPCMBuffer, whileCurrent isCurrent: @escaping @Sendable () -> Bool
    ) async -> PlaybackOutcome {
        // Mirrors AVAudioBackend.play without the player: the wait loop is the
        // behaviour under test (the epoch check bounds a cancelled sentence
        // to one 100 ms step), so it is kept identical rather than collapsed
        // into a single sleep.
        var remaining = Double(buffer.frameLength) / buffer.format.sampleRate
        var interrupted = false
        while remaining > 0 {
            // `if` rather than a second `while` condition so the outcome is
            // read off the loop's exit rather than by asking `isCurrent()` one
            // more time afterwards: the number of epoch checks per sentence is
            // itself pinned (`honoursEpochBump`, `INV-EPOCH-double-check`).
            if !isCurrent() { interrupted = true; break }
            try? await Task.sleep(for: .milliseconds(100))
            remaining -= 0.1
        }
        // Never `.dropped`. There is no device here, so there is no purge to
        // detect and nothing a replay could rescue; a headless run must see
        // exactly the behaviour it saw before natter#49, which is what keeps
        // every golden replay byte-identical.
        return interrupted ? .interrupted : .playedThrough
    }

    public func stopPlayback() {}

    public func stop() {}
}
