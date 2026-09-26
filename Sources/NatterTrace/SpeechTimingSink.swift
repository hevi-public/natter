import Foundation
import Synchronization

/// The speech-timing history (natter#191): every live session's `tts.synth`
/// and `tts.play` events, appended to one file that outlives the session, so
/// generation and playback averages can build up across months of use. The
/// per-session traces cannot do that. The prose log is deleted at 2 MB, and
/// JSONL is off unless a probe asks for it. This file holds the timing kinds
/// alone, with no transcript text (the events carry lengths, not words), so
/// keeping it indefinitely raises no privacy question. That was the reason
/// the owner chose it over turning on the full per-session JSONL (2026-09-26).
///
/// One line per event, in `JSONLSink`'s format plus a `run` field:
/// `{"at":"…","data":{…},"kind":"tts.synth","run":"<uuid>","t":12.5}`.
/// `run` is fixed for the sink's lifetime, one engine run, and is what joins
/// a sentence's `tts.synth` to its `tts.play`: `sentence` numbers and `t`
/// restart with every run. The run's `engine.start` is written too, so a
/// reader can tell which TTS engine the run used. It is held back until the
/// run's first timing event, so a run that never spoke leaves nothing behind.
/// A reader that ignores `run` can still decode each line as a
/// `RecordedEvent`.
///
/// Opened `O_APPEND`, and each line goes out in one `write`, so the GUI app
/// and a CLI session appending at once interleave whole lines rather than
/// overwriting each other at a stale offset. `JSONLSink`'s seek-to-end-on-open
/// would not survive that. Never rotated.
public final class SpeechTimingSink: TraceSink {
    /// The kinds this sink keeps, by `EventKind.name`.
    public static let keptKinds: Set<String> = ["engine.start", "tts.synth", "tts.play"]

    private struct State {
        var handle: FileHandle?
        /// The run's `engine.start`, until the first timing event lets it out.
        var pendingStart: RecordedEvent?
    }

    public let run: String
    private let state: Mutex<State>
    private let encoder = JSONLSink.makeEncoder()

    public init(url: URL, run: String = UUID().uuidString) {
        self.run = run
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        state = Mutex(State(handle: fd >= 0 ? FileHandle(fileDescriptor: fd, closeOnDealloc: true) : nil))
    }

    public func write(_ event: RecordedEvent) {
        guard Self.keptKinds.contains(event.kind.name) else { return }
        state.withLock { state in
            if case .engineStart = event.kind {
                state.pendingStart = event
                return
            }
            if let start = state.pendingStart {
                state.pendingStart = nil
                append(start, to: state.handle)
            }
            append(event, to: state.handle)
        }
    }

    public func close() {
        state.withLock { state in
            try? state.handle?.close()
            state.handle = nil
        }
    }

    private func append(_ event: RecordedEvent, to handle: FileHandle?) {
        guard var line = try? encoder.encode(RunStamped(run: run, event: event)) else { return }
        line.append(UInt8(ascii: "\n"))
        handle?.write(line)
    }

    /// `RecordedEvent`'s own layout with `run` beside it.
    struct RunStamped: Encodable {
        let run: String
        let event: RecordedEvent

        private enum CodingKeys: String, CodingKey {
            case run, t, at, kind, data
        }

        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(run, forKey: .run)
            try c.encode(event.t, forKey: .t)
            try c.encode(event.at, forKey: .at)
            try c.encode(event.kind.name, forKey: .kind)
            var data = c.nestedContainer(keyedBy: DataKey.self, forKey: .data)
            try event.kind.encodeData(into: &data)
        }
    }
}
