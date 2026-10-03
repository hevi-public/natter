import Foundation
import NatterSupport

/// A persistent MLX TTS process (Resources/tts_worker.py): the model loads
/// once at startup, then each request only pays generation time (~0.3s per
/// sentence for Kokoro on an M2, versus 2-4s when spawning per sentence).
///
/// One request is in flight at a time — the chat pipeline's generation stage
/// is serial by design.
///
/// Moved from SpeechChatCore/TTSWorker.swift in PR 4.1 (plan §3 Phase 4),
/// verbatim; `public` (and its `init`) since `PipelineBackends.live`
/// (`NatterClient.ClientBackends` since PR 8.1) constructs it by name. `CLIError` was the SpeechChatCore
/// re-export of `NatterSupport.CLIError`; now the real thing.
///
/// `@unchecked Sendable`: this is the budgeted NatterSpeech escape hatch (ADR
/// 0004 §Decision 4, extended in PR 4.1) — `Process` and `Pipe` are not
/// `Sendable`, and both are touched from the readability/termination
/// handlers (an arbitrary Dispatch thread) as well as from `generate`/
/// `shutdown` (the caller's thread).
public final class TTSWorker: @unchecked Sendable {
    private let process = Process()
    private let childStdin = ChildStdin()
    private let stdoutPipe = Pipe()
    private let lock = NSLock()
    /// FIFO of pending `generate` calls, oldest first. PR 4.3's fix (plan §3
    /// Phase 4) for the single-waiter bug: a bare `var waiter` meant a second
    /// concurrent `generate` overwrote the first caller's continuation before
    /// its response line arrived, leaking it forever (the first call hung;
    /// whichever response actually arrived resolved the second call instead,
    /// mismatched). The worker answers one request at a time, in the order
    /// received (see the type doc), so a FIFO queue — not a bigger structural
    /// change — is the correct fix: `generate` appends, `handle(line:)` pops
    /// the front, `fail(_:)` drains every pending waiter with the same error
    /// rather than leaving the rest to hang when the process dies.
    private var waiters: [CheckedContinuation<URL, Error>] = []
    private let defaultVoice: String
    /// The readability handler's line buffer, moved from a captured `var`
    /// (the pre-move shape, valid under SpeechChatCore's Swift 5 mode) to a
    /// `LockedBox` — a genuine Swift 6 concurrency finding surfaced by this
    /// move (CONVENTIONS.md §4), not silenced with `@unchecked`: Dispatch can
    /// invoke this handler on any thread, and a local var captured by an
    /// escaping closure stored on a property is exactly the race
    /// `NatterAgent.LineSplitter` exists to close for `ClaudeCLIHarness`
    /// (same shape, same incident). NatterSpeech cannot import NatterAgent —
    /// client/server module boundary (architecture/modules.json) — so this
    /// reuses `NatterSupport.LockedBox` inline instead of duplicating that
    /// type.
    private let lineBuffer = LockedBox<Data>(Data())

    /// `engine` is `TTSEngine` since PR 4.4 (plan §3 Phase 4) — was a bare
    /// `String`, so a caller could ask for anything and this threw at
    /// runtime; the enum now makes `.kokoro`/`.qwen` the only inputs the
    /// type system allows, and the guard below is defensive only (`.apple`
    /// is never in `LocalTTS.engines`, and `PipelineBackends.live` never
    /// constructs a `TTSWorker` for it).
    public convenience init(engine: TTSEngine) throws {
        guard let engine = LocalTTS.engines[engine] else {
            throw CLIError("unknown TTS engine '\(engine.rawValue)'")
        }
        let python = try LocalTTS.findPython()
        let script = try LocalTTS.findResource("tts_worker.py")
        try self.init(
            standIn: URL(fileURLWithPath: python),
            arguments: ["-u", script, engine.model, engine.defaultVoice],
            defaultVoice: engine.defaultVoice
        )
    }

    /// Spawns an arbitrary executable under the same pipe plumbing. Internal:
    /// exists so a test can drive the single-waiter fix (PR 4.3) against a
    /// stand-in (`/bin/cat`, which echoes each request line straight back)
    /// instead of the real Python worker — mirrors
    /// `ClaudeCLIHarness.init(standIn:arguments:)`. No product code path can
    /// reach it.
    init(standIn executableURL: URL, arguments: [String] = [], defaultVoice: String) throws {
        self.defaultVoice = defaultVoice
        process.executableURL = executableURL
        process.arguments = arguments
        process.standardInput = childStdin.pipe
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let self else { return }
            let lines = self.lineBuffer.mutate { buffer -> [Data] in
                buffer.append(data)
                var lines: [Data] = []
                while let newline = buffer.firstIndex(of: 0x0A) {
                    lines.append(Data(buffer[buffer.startIndex..<newline]))
                    buffer = Data(buffer[buffer.index(after: newline)...])
                }
                return lines
            }
            for line in lines { self.handle(line: line) }
        }
        process.terminationHandler = { [weak self] process in
            self?.fail(CLIError("TTS worker exited with status \(process.terminationStatus)"))
        }
        try process.run()
    }

    public func generate(text: String, voice: String?) async throws -> URL {
        let request: [String: Any] = ["text": text, "voice": voice ?? defaultVoice]
        guard var line = try? JSONSerialization.data(withJSONObject: request) else {
            throw CLIError("TTS worker: unencodable request")
        }
        // One write, not two. A second concurrent `generate` writes its own
        // line right after this one, on another thread, with nothing
        // ordering the two calls relative to each other — only the FIFO
        // queue above orders their CONTINUATIONS. Two separate `write()`
        // calls (payload, then a lone newline) can interleave with another
        // call's two writes, so the line the worker actually reads is
        // corrupted (two JSON objects run together with no separator, or a
        // stray newline splits one JSON object in half) — `handle(line:)`'s
        // `try?` JSON parse then silently drops it, and whichever waiter it
        // was meant for hangs forever. Found via PR 4.3's own concurrency
        // test once the single-waiter fix made two calls actually overlap on
        // the wire for the first time. A single `write()` of the whole line
        // (payload + newline) is atomic for any write no larger than
        // `PIPE_BUF` (POSIX; 4096 bytes on Darwin) — comfortably true for a
        // spoken sentence — so concurrent writers can no longer interleave.
        line.append(0x0A)
        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            waiters.append(continuation)
            lock.unlock()
            // A request the worker cannot read fails every waiter, this one
            // included, rather than being dropped. If the worker died before
            // this call, the termination handler has already drained the
            // queue, and nothing would ever resume this waiter; the
            // pipeline's serial synthesis stage would wait on it for good
            // (ADR 0020). EPIPE means the worker cannot read the ones
            // queued ahead of it either.
            do {
                try childStdin.write(line)
            } catch {
                fail(CLIError("TTS worker is not reading requests: \(error)"))
            }
        }
    }

    private func handle(line: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            return  // stray non-protocol output
        }
        if json["ready"] != nil { return }
        lock.lock()
        let continuation = waiters.isEmpty ? nil : waiters.removeFirst()
        lock.unlock()
        guard let continuation else { return }
        if let path = json["path"] as? String {
            continuation.resume(returning: URL(fileURLWithPath: path))
        } else {
            continuation.resume(throwing: CLIError("TTS worker: \((json["error"] as? String) ?? "unknown error")"))
        }
    }

    private func fail(_ error: Error) {
        lock.lock()
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for continuation in pending {
            continuation.resume(throwing: error)
        }
    }

    public func shutdown() {
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        childStdin.close()
        process.terminate()
    }
}

/// `TTSWorker.generate(text:voice:)` and `shutdown()` already have the
/// protocol's exact shape. Moved from PipelineBackends.swift in PR 4.1.
extension TTSWorker: Synthesizer {
    /// `generate` sends `voice ?? defaultVoice`, so that is the voice heard.
    public func resolvedVoice(_ voice: String?) -> String? {
        voice ?? defaultVoice
    }
}
