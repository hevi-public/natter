import AVFoundation
import Foundation
import NatterAudio
import NatterSupport

/// An `AudioBackend` the script drives: mic levels are injected by hand and
/// playback finishes when the script says so, not after a duration (plan §3
/// PR 3.1).
///
/// Why `NullAudioBackend` is not enough. It models a Mac with no devices
/// faithfully — the tap is never installed, so no level ever arrives — and its
/// `play` waits out the buffer's real duration in 100 ms `Task.sleep` steps.
/// Both are wrong for a replay: the energy path (calibration, the endpoint
/// arbiter's second signal, energy barge-in) is exactly what PRs 3.2/3.3 move
/// and must be exercised, and a sleep-timed playback makes `play end` land at a
/// wall-clock moment that has nothing to do with the `ManualClock` the rest of
/// the trace is stamped against.
///
/// So this one captures `installMicTap`'s `onLevel` and hands it the script's
/// samples — dropping them while the mic gate is shut, exactly as the real tap
/// does (`AVAudioBackend.installMicTap`: "level metering / calibration pause
/// while closed") — and parks `play` on a continuation the script releases.
///
/// `@unchecked Sendable`, like `AVAudioBackend`: the protocol is `Sendable` so
/// the playback pump can hold it from a detached task, and the state below is
/// lock-guarded.
public final class ScriptedAudioBackend: AudioBackend, @unchecked Sendable {
    /// What a recovery attempt does to this backend. `silent` is natter#49
    /// itself: the call RETURNS NORMALLY and the graph still passes no audio,
    /// so the counters stay frozen and only they can tell the two apart.
    public enum AttemptOutcome: Sendable, Equatable {
        case alive
        case throwsError(String)
        case silent
    }

    /// How a parked `play` call ended.
    public enum PlaybackRelease: Sendable, Equatable {
        /// The script let the sentence finish.
        case finished
        /// `stopPlayback()` arrived with the epoch already bumped — a barge-in,
        /// a continuation repair, or teardown. The engine's pump reports this
        /// as `play end <type> (cancelled)`.
        case cancelled
        /// natter#49: the buffer was purged before a frame of it rendered and
        /// NOBODY cancelled it — `dropNextPlayback()` scripted it. The pump
        /// replays the sentence once and, if that drops too, reports it unheard.
        case dropped
    }

    private struct State {
        var gate: (any MicGateReading)?
        var onLevel: (@Sendable (Float) -> Void)?
        var onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?
        var tapInstalls = 0
        var levelsDelivered = 0
        var levelsDropped = 0

        var playing: CheckedContinuation<Void, Never>?
        var isCurrent: (@Sendable () -> Bool)?
        var startWaiters: [CheckedContinuation<Void, Never>] = []
        /// A release that arrived between the pump's `.spokenStart` yield and
        /// its `play` call: the next `play` consumes it immediately rather than
        /// parking forever.
        var pendingRelease = false
        /// How many of the NEXT `play` calls return `.dropped` without ever
        /// parking. Zero by default, which is what keeps every golden replay
        /// exactly as it was: a scripted playback plays through unless the
        /// script says otherwise (natter#49).
        var dropsPending = 0
        var playCount = 0
        var releases: [PlaybackRelease] = []
        var configureCalls = 0
        var started = 0
        var stopped = 0

        var onChange: (@Sendable () -> Void)?
        var observerRegistrations = 0
        var restartCalls = 0
        var rebuildCalls = 0
        var restartOutcome = AttemptOutcome.alive
        var rebuildOutcome = AttemptOutcome.alive
        /// A live graph renders; `silent` and a thrown attempt leave it dead.
        var rendersArmed = true
        var inputRenders: UInt64 = 0
        var outputRenders: UInt64 = 0
    }

    private let lock = NSLock()
    private var state = State()

    public init() {}

    private func withState<Result>(_ body: (inout State) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&state)
    }

    // MARK: graph

    /// 48 kHz mono, the same fixed playback format the live graph uses.
    public var playbackFormat: AVAudioFormat {
        AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    }

    /// AEC engages whenever it is requested: there is no echo to cancel, and
    /// the engine's mic handling should follow the working-device path (the
    /// same choice `NullAudioBackend` makes, and the reason `aecActive` is
    /// true in every replay unless a script asks otherwise).
    public func configure(echoCancellation: Bool) throws -> AudioGraphReport {
        withState { $0.configureCalls += 1 }
        return AudioGraphReport(aecActive: echoCancellation)
    }

    public func installMicTap(
        gate: any MicGateReading,
        analyzerFormat: AVAudioFormat,
        onLevel: @escaping @Sendable (Float) -> Void,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void
    ) throws {
        withState {
            $0.gate = gate
            $0.onLevel = onLevel
            $0.onBuffer = onBuffer
            $0.tapInstalls += 1
        }
    }

    public func observeConfigurationChanges(_ onChange: @escaping @Sendable () -> Void) {
        withState {
            $0.onChange = onChange
            $0.observerRegistrations += 1
        }
    }

    public func start() throws {
        withState { $0.started += 1 }
    }

    public var inputSampleRate: Double { 48_000 }

    // MARK: recovery

    public func restartAfterConfigChange() throws -> Double {
        let outcome = withState { state -> AttemptOutcome in
            state.restartCalls += 1
            return state.restartOutcome
        }
        try apply(outcome)
        return 48_000
    }

    public func rebuildAfterConfigChange() throws -> AudioGraphReport {
        let outcome = withState { state -> AttemptOutcome in
            state.rebuildCalls += 1
            return state.rebuildOutcome
        }
        try apply(outcome)
        return AudioGraphReport(aecActive: true)
    }

    private func apply(_ outcome: AttemptOutcome) throws {
        switch outcome {
        case .alive:
            withState { $0.rendersArmed = true }
        case .silent:
            withState { $0.rendersArmed = false }
        case .throwsError(let message):
            withState { $0.rendersArmed = false }
            throw CLIError(message)
        }
    }

    /// What the next `restartAfterConfigChange` / `rebuildAfterConfigChange`
    /// does. Both start `.alive`.
    public var restartOutcome: AttemptOutcome {
        get { withState { $0.restartOutcome } }
        set { withState { $0.restartOutcome = newValue } }
    }

    public var rebuildOutcome: AttemptOutcome {
        get { withState { $0.rebuildOutcome } }
        set { withState { $0.rebuildOutcome = newValue } }
    }

    public var restartCalls: Int { withState { $0.restartCalls } }
    public var rebuildCalls: Int { withState { $0.rebuildCalls } }

    /// Invokes the stored `onChange` synchronously on the caller's thread —
    /// what `NotificationCenter` does with an `AVAudioEngineConfigurationChange`.
    /// It also stops the graph rendering, as the real one does when it posts
    /// the notification: until some attempt revives it, `pulseRender()` moves
    /// nothing.
    public func fireConfigurationChange() {
        let onChange = withState { state -> (@Sendable () -> Void)? in
            state.rendersArmed = false
            return state.onChange
        }
        onChange?()
    }

    /// How many times the configuration-change observer has been registered: a
    /// rebuild has to re-register on the new engine or the next route change
    /// is never seen.
    public var observerRegistrations: Int { withState { $0.observerRegistrations } }

    /// One render cycle of a live graph. Moves both counters regardless of the
    /// mic gate (the real tap counts hardware buffers, open or shut); a graph
    /// left dead by a `silent` or thrown attempt moves neither.
    public func pulseRender() {
        withState { state in
            guard state.rendersArmed else { return }
            state.inputRenders += 1
            state.outputRenders += 1
        }
    }

    public var inputRenderCount: UInt64 { withState { $0.inputRenders } }
    public var outputRenderCount: UInt64 { withState { $0.outputRenders } }

    public func stop() {
        withState { $0.stopped += 1 }
    }

    public var tapInstallCount: Int { withState { $0.tapInstalls } }

    // MARK: the script's mic

    /// One level sample through the tap's `onLevel`, as the render thread would
    /// deliver it. Dropped while the gate is shut — the gate is the engine's to
    /// open, and a replay that fed levels through a closed gate would be
    /// testing a machine that does not exist.
    ///
    /// Returns true when the sample was delivered.
    @discardableResult
    public func injectLevel(_ level: Float) -> Bool {
        let (callback, open) = withState { state -> ((@Sendable (Float) -> Void)?, Bool) in
            let open = state.gate?.isOpen() ?? false
            if open { state.levelsDelivered += 1 } else { state.levelsDropped += 1 }
            return (state.onLevel, open)
        }
        guard open, let callback else { return false }
        callback(level)
        return true
    }

    public var levelsDeliveredCount: Int { withState { $0.levelsDelivered } }
    public var levelsDroppedCount: Int { withState { $0.levelsDropped } }

    // MARK: playback

    /// Parks until the script releases the sentence. The epoch check is the
    /// real backend's, kept: a sentence whose epoch has already moved on
    /// returns at once instead of waiting for a release that would never come.
    public func play(
        _ buffer: AVAudioPCMBuffer, whileCurrent isCurrent: @escaping @Sendable () -> Bool
    ) async -> PlaybackOutcome {
        guard isCurrent() else {
            withState {
                $0.playCount += 1
                $0.releases.append(.cancelled)
            }
            return .interrupted
        }
        // A scripted drop returns at once and parks nothing: the real backend
        // waits the buffer's duration out and only THEN discovers that no frame
        // rendered, and what a replay test needs is the discovery, not the wait.
        let dropped = withState { state -> Bool in
            guard state.dropsPending > 0 else { return false }
            state.dropsPending -= 1
            state.playCount += 1
            state.releases.append(.dropped)
            let waiters = state.startWaiters
            state.startWaiters = []
            for waiter in waiters { waiter.resume() }
            return true
        }
        if dropped { return .dropped }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow = withState { state -> Bool in
                state.playCount += 1
                state.isCurrent = isCurrent
                let waiters = state.startWaiters
                state.startWaiters = []
                for waiter in waiters { waiter.resume() }
                if state.pendingRelease {
                    state.pendingRelease = false
                    state.releases.append(.finished)
                    state.isCurrent = nil
                    return true
                }
                state.playing = continuation
                return false
            }
            if resumeNow { continuation.resume() }
        }
        // The script released it, one way or the other: `finishPlayback()`
        // means it was heard, `stopPlayback()` after an epoch bump means it was
        // cancelled. Reading the epoch is how the real backend tells them apart
        // too (`AVAudioBackend.play`'s `isCurrent()` guard).
        return isCurrent() ? .playedThrough : .interrupted
    }

    /// Script the next `count` playbacks to DROP: return `.dropped` without
    /// parking and without a release, as a buffer purged by an
    /// `AVAudioEngineConfigurationChange` does (natter#49). One call covers one
    /// sentence's first attempt; two cover a sentence whose replay drops too.
    public func dropNextPlayback(count: Int = 1) {
        withState { $0.dropsPending += count }
    }

    /// Let the sentence currently playing finish. Safe to call before the
    /// playback pump has reached `play` — the release is held for it.
    public func finishPlayback() {
        let waiting = withState { state -> CheckedContinuation<Void, Never>? in
            guard let playing = state.playing else {
                state.pendingRelease = true
                return nil
            }
            state.playing = nil
            state.isCurrent = nil
            state.releases.append(.finished)
            return playing
        }
        waiting?.resume()
    }

    /// The engine stopping the player: barge-in, continuation repair, teardown.
    ///
    /// Every caller bumps the interruption epoch FIRST (`interruptPlayback`,
    /// `stopInternal`), so a stale epoch here is how the fake recognises "this
    /// sentence was cancelled" — and releasing the parked `play` is what the
    /// real backend's wait loop does within one 100 ms step. A `stopPlayback`
    /// whose epoch still holds releases nothing, exactly as the real one
    /// stops the node but leaves the wait running.
    public func stopPlayback() {
        let waiting = withState { state -> CheckedContinuation<Void, Never>? in
            guard let playing = state.playing, state.isCurrent?() == false else { return nil }
            state.playing = nil
            state.isCurrent = nil
            state.releases.append(.cancelled)
            return playing
        }
        waiting?.resume()
    }

    /// Suspends until a sentence is playing. Returns immediately if one is.
    public func waitForPlaybackStart() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow = withState { state -> Bool in
                if state.playing != nil { return true }
                state.startWaiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    /// How many sentences have reached `play`, and how each finished playing.
    public var playCount: Int { withState { $0.playCount } }
    public var releases: [PlaybackRelease] { withState { $0.releases } }
    public var isPlaying: Bool { withState { $0.playing != nil } }
}
