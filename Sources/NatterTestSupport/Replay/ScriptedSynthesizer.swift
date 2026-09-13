import Foundation
import NatterSpeech
import Synchronization

/// A `Synthesizer` that renders instantly: one short silent WAV per sentence,
/// with no latency model at all (plan §3 PR 3.1).
///
/// `NullSynthesizer` sleeps `secondsPerWord` per word to keep the pipeline's
/// shape (synthesis overlapping the previous sentence's playback). That shape is
/// worth having in a headless run against the real `claude`; in a replay it is
/// wall-clock time the `ManualClock` knows nothing about, so `play start` would
/// land at a stamp the script did not choose. Here the timing of speech is the
/// script's business — `.playbackStarted` / `.playbackFinished` — and this
/// records what it was asked to say so a test can assert the text too.
///
/// ## `gated:` — why rendering instantly is not enough (PR 5.0)
///
/// "The timing of speech is the script's business" was only half true while
/// `generate` returned immediately. The two pipeline stages are detached tasks,
/// so nothing stopped them from running the whole chain — synthesise, convert,
/// `.spokenStart` — between the input that produced the sentence and the
/// `.playbackStarted` the script uses to time it. When they won that race the
/// engine handled `.spokenStart` at the EARLIER input's stamp, and `play start`
/// landed in the trace at a time the script never chose. Measured at 4c52e6c:
/// the "typed turn" scenario lost the race in roughly 1 run in 10 under a
/// parallel suite — the larger half of the ~5% suite flake.
///
/// Gated, `generate` parks until `release()`, which the replayer calls for each
/// `.playbackStarted`. The chain then cannot reach `play start` before the
/// script says so, and the stamp is the script's by construction rather than by
/// luck. `releaseAll()` (teardown) unparks anything left so a cancelled
/// sentence cannot hold the pump.
public final class ScriptedSynthesizer: Synthesizer {
    public struct Request: Sendable, Equatable {
        public let text: String
        public let voice: String?
    }

    /// Permits handed out by `release()` and the synthesis calls waiting for
    /// one. A permit issued before the sentence exists is held for it, exactly
    /// as `ScriptedAudioBackend.pendingRelease` holds an early finish.
    private struct Gate {
        var permits = 0
        var waiters: [CheckedContinuation<Void, Never>] = []
        /// `releaseAll()`: no further call parks.
        var open = false
    }

    private let requests = Mutex<[Request]>([])
    private let shutdowns = Mutex(0)
    private let gate: Mutex<Gate>
    private let gated: Bool
    /// Length of the silent file. Short, and not zero: the playback pump runs
    /// it through `convertWavToBuffer`, which needs at least one frame.
    private let silentDuration: Double

    /// `gated: false` by default so a caller that does not drive playback at all
    /// cannot park on a permit it never issues; `TraceReplayer` opts in.
    public init(silentDuration: Double = 0.05, gated: Bool = false) {
        self.silentDuration = silentDuration
        self.gated = gated
        gate = Mutex(Gate(open: !gated))
    }

    public func generate(text: String, voice: String?) async throws -> URL {
        // Recorded BEFORE parking: what the pipeline asked for is a fact as soon
        // as it asks, and the assertions on `generated` are about the request,
        // not about when the script let it through.
        requests.withLock { $0.append(Request(text: text, voice: voice)) }
        await waitForPermit()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("natter-replay-\(UUID().uuidString).wav")
        try NullSynthesizer.silentWAV(seconds: silentDuration).write(to: url)
        return url
    }

    private func waitForPermit() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let proceed = gate.withLock { gate -> Bool in
                if gate.open { return true }
                if gate.permits > 0 {
                    gate.permits -= 1
                    return true
                }
                gate.waiters.append(continuation)
                return false
            }
            if proceed { continuation.resume() }
        }
    }

    /// Let one sentence through synthesis. Held as a permit when no synthesis is
    /// waiting yet.
    public func release() {
        let waiter = gate.withLock { gate -> CheckedContinuation<Void, Never>? in
            guard !gate.waiters.isEmpty else {
                gate.permits += 1
                return nil
            }
            return gate.waiters.removeFirst()
        }
        waiter?.resume()
    }

    /// Teardown: unpark everything and stop gating. A sentence the script never
    /// played (cancelled by a barge-in before its `.playbackStarted`) is parked
    /// here, and leaving it parked would leak a suspended pump task per run.
    public func releaseAll() {
        let waiters = gate.withLock { gate -> [CheckedContinuation<Void, Never>] in
            gate.open = true
            let pending = gate.waiters
            gate.waiters = []
            return pending
        }
        for waiter in waiters { waiter.resume() }
    }

    public func shutdown() {
        shutdowns.withLock { $0 += 1 }
    }

    /// Every sentence handed to synthesis, in order — including approval
    /// announcements, which go through the same pipeline.
    public var generated: [Request] { requests.withLock { $0 } }
    public var generatedCount: Int { requests.withLock { $0.count } }
    public var shutdownCount: Int { shutdowns.withLock { $0 } }
    /// Sentences parked on a permit right now.
    public var waitingCount: Int { gate.withLock { $0.waiters.count } }
}
