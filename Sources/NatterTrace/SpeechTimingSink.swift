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
/// run's first timing event, so a run that never spoke leaves nothing behind:
/// the file itself is only created by the first line. A reader that ignores
/// `run` can still decode each line as a `RecordedEvent`, so `natter trace
/// query` and `stats` read the file. `natter trace validate` rejects it by
/// design: `t` restarts with every run, and validate checks a single run's
/// trace.
///
/// Opened `O_APPEND`, and each line goes out in one `write`, so the GUI app
/// and a CLI session appending at once interleave whole lines rather than
/// overwriting each other at a stale offset. `JSONLSink`'s seek-to-end-on-open
/// would not survive that. A failed write (a full disk) is dropped, not
/// raised: `FileHandle.write(_:)` would throw an Objective-C exception there
/// and take the app down mid-conversation. Never rotated.
public final class SpeechTimingSink: TraceSink {
    /// The kinds this sink keeps, by `EventKind.name`.
    public static let keptKinds: Set<String> = ["engine.start", "tts.synth", "tts.play"]

    private struct State {
        var handle: FileHandle?
        /// The file is opened by the first line, and only tried once: a
        /// failed open is not retried for every sentence.
        var opened = false
        /// The run's `engine.start`, until the first timing event lets it out.
        var pendingStart: RecordedEvent?
    }

    public let run: String
    private let url: URL
    private let state = Mutex(State())
    private let encoder = JSONLSink.makeEncoder()

    public init(url: URL, run: String = UUID().uuidString) {
        self.url = url
        self.run = run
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
                append(start, to: &state)
            }
            append(event, to: &state)
        }
    }

    public func close() {
        state.withLock { state in
            try? state.handle?.close()
            state.handle = nil
            state.opened = true        // closed for good: no reopen on a late write
        }
    }

    private func append(_ event: RecordedEvent, to state: inout State) {
        if !state.opened {
            state.opened = true
            state.handle = Self.openForAppend(url)
        }
        guard let handle = state.handle,
              var line = try? encoder.encode(RunStamped(run: run, event: event))
        else { return }
        line.append(UInt8(ascii: "\n"))
        try? handle.write(contentsOf: line)
    }

    private static func openForAppend(_ url: URL) -> FileHandle? {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        return fd >= 0 ? FileHandle(fileDescriptor: fd, closeOnDealloc: true) : nil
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
