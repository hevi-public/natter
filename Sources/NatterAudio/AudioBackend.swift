import AVFoundation
import Foundation
import NatterSupport

/// What the mic tap reads, per buffer, on the audio render thread: is the mic
/// open right now. The engine's `GateFlag` conforms; the gate stays ground
/// truth and its single writer stays in the engine (ChatEngineAPI.md rule 8b).
public protocol MicGateReading: Sendable {
    func isOpen() -> Bool
}

/// What `configure(echoCancellation:)` found out. The engine writes the log
/// lines (`AEC enable FAILED: …`, `aec active=… requested=…`) from this so the
/// trace stays byte-identical; the backend itself never logs.
public struct AudioGraphReport: Sendable {
    /// Whether voice processing actually engaged (not merely requested).
    public var aecActive: Bool
    /// `localizedDescription` of the enable failure, when AEC was requested
    /// and the input node refused it.
    public var aecFailure: String?

    public init(aecActive: Bool, aecFailure: String? = nil) {
        self.aecActive = aecActive
        self.aecFailure = aecFailure
    }
}

/// The engine's audio edge, shaped by exactly what `ChatEngine.startPipeline`,
/// `handleAudioConfigChange` and `stopInternal` do with an `AVAudioEngine`
/// (plan §3 PR 0.6; the real implementation is `AVAudioBackend`, which moved
/// here from SpeechChatCore in PR 1.4). Call order in a session: `configure`
/// → `installMicTap` → `observeConfigurationChanges` → `start`; on a device
/// change, `restartAfterConfigChange`; teardown is `stopPlayback` then
/// `stop`. All graph mutation is driven from the engine actor, so the
/// serialisation rule L3 is unchanged by this seam.
public protocol AudioBackend: AnyObject, Sendable {
    /// The fixed format every reply buffer is converted to before `play`.
    var playbackFormat: AVAudioFormat { get }

    /// Builds the graph (input node, player, fixed playback connection) and
    /// tries to enable voice processing when asked. Does not start it.
    func configure(echoCancellation: Bool) throws -> AudioGraphReport

    /// Installs (or reinstalls) the mic tap for the input node's CURRENT
    /// format. `onLevel` gets the cheap sampled level estimate per buffer
    /// while the gate is open; `onBuffer` gets mono audio resampled to
    /// `analyzerFormat` (silence while the gate is closed). Both are called
    /// on the audio render thread and must not touch an actor.
    func installMicTap(
        gate: any MicGateReading,
        analyzerFormat: AVAudioFormat,
        onLevel: @escaping @Sendable (Float) -> Void,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void
    ) throws

    /// `onChange` fires when the default device or route changes and the
    /// graph has stopped itself; the engine reinstalls the tap and restarts.
    func observeConfigurationChanges(_ onChange: @escaping @Sendable () -> Void)

    /// Prepares and starts the graph. Also the restart after a device change.
    func start() throws

    /// The input node's current sample rate, for the restart log line.
    var inputSampleRate: Double { get }

    // INV-AUDIORECOVERY-single-writer: see
    // docs/invariants/INV-AUDIORECOVERY-single-writer.md — the engine's own
    // `isRunning`/`isPlaying` keep reporting true on a dead graph, so recovery
    // is judged by these two counters instead.
    /// Buffers the mic tap has seen since the backend was built. Counted gate
    /// open or shut, so it still ticks in push-to-talk mode (`onLevel` does
    /// not: it is suppressed while gated). Monotonic across restarts and
    /// rebuilds; readable from any thread.
    var inputRenderCount: UInt64 { get }
    /// Renders the main mixer has produced, silence included — the only
    /// liveness signal available about the OUTPUT half.
    var outputRenderCount: UInt64 { get }

    /// Reinstalls the mic tap (using the gate/analyzer-format/callbacks from
    /// the most recent `installMicTap` call) and restarts the graph, after a
    /// device/route change. The first rung of `AudioRecoveryPolicy`'s ladder.
    /// Returning does NOT mean the graph passes audio — that is what the
    /// render counters are for (natter#49, ADR 0014) — so the caller's
    /// calibration reset and `.session(.recovered)` cue now wait for the
    /// policy's `.recovered` verdict. The returned rate is reported on that
    /// verdict's typed event.
    func restartAfterConfigChange() throws -> Double

    /// Throws the graph away and builds a new one against the device that is
    /// there now: the second rung of `AudioRecoveryPolicy`'s ladder, for the
    /// case where the cheap restart above returns without throwing and still
    /// passes no audio (natter#49). Re-registers the configuration-change
    /// observer on the new engine object and re-enables voice processing, so
    /// the returned `AudioGraphReport` records an AEC that failed to
    /// re-engage — the caller logs it exactly as it logs `configure`'s.
    func rebuildAfterConfigChange() throws -> AudioGraphReport

    /// Schedules the buffer and waits out its duration in 100 ms steps while
    /// `isCurrent()` holds (the TTS epoch check). Returns when the buffer has
    /// played through or the epoch moved on.
    ///
    /// The return value is what changed in natter#49's fourth commit: waiting
    /// out a duration says nothing about whether a frame was rendered, and a
    /// configuration change purges every scheduled buffer while the wait sleeps
    /// on regardless. `.dropped` is that case, and it is the caller's cue to
    /// replay the sentence rather than report it spoken — see `PlaybackOutcome`
    /// (declared in NatterSupport, because `NatterSpeech` must be able to name
    /// it without importing this module).
    func play(
        _ buffer: AVAudioPCMBuffer, whileCurrent isCurrent: @escaping @Sendable () -> Bool
    ) async -> PlaybackOutcome

    /// Stops the player node (the first teardown step; also barge-in's).
    func stopPlayback()

    /// Removes the tap and the configuration-change observer and stops the
    /// graph. Idempotent.
    func stop()
}

/// The push-to-talk gate is what the tap reads (ChatEngineAPI.md 8b). Declared
/// here, in the module that owns `MicGateReading`, since PR 6.2: it used to be in
/// `SpeechChatCore` next to the `installMicTap` call, and that call is
/// `NatterClient.VoiceClient`'s now — a client module may not declare a
/// conformance on another module's behalf.
extension GateFlag: MicGateReading {}
