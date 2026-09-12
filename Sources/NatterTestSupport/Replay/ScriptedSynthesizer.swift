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
public final class ScriptedSynthesizer: Synthesizer {
    public struct Request: Sendable, Equatable {
        public let text: String
        public let voice: String?
    }

    private let requests = Mutex<[Request]>([])
    private let shutdowns = Mutex(0)
    /// Length of the silent file. Short, and not zero: the playback pump runs
    /// it through `convertWavToBuffer`, which needs at least one frame.
    private let silentDuration: Double

    public init(silentDuration: Double = 0.05) {
        self.silentDuration = silentDuration
    }

    public func generate(text: String, voice: String?) async throws -> URL {
        requests.withLock { $0.append(Request(text: text, voice: voice)) }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("natter-replay-\(UUID().uuidString).wav")
        try NullSynthesizer.silentWAV(seconds: silentDuration).write(to: url)
        return url
    }

    public func shutdown() {
        shutdowns.withLock { $0 += 1 }
    }

    /// Every sentence handed to synthesis, in order — including approval
    /// announcements, which go through the same pipeline.
    public var generated: [Request] { requests.withLock { $0 } }
    public var generatedCount: Int { requests.withLock { $0.count } }
    public var shutdownCount: Int { shutdowns.withLock { $0 } }
}
