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
/// (SpeechChatCore) constructs it by name. `CLIError` was the SpeechChatCore
/// re-export of `NatterSupport.CLIError`; now the real thing.
///
/// `@unchecked Sendable`: this is the budgeted NatterSpeech escape hatch (ADR
/// 0004 §Decision 4, extended in this PR) — `Process`, `Pipe` and the
/// readability-handler-mutated `buffer`/`waiter` are not `Sendable`, and the
/// single `NSLock` around `waiter` is exactly the pre-existing single-waiter
/// bug PR 4.3 fixes (a second concurrent `generate` overwrites the first's
/// continuation and leaks it). Left as `@unchecked Sendable` here rather than
/// converted to an actor now, so this PR stays a pure move; PR 4.3 is the
/// behavioural fix.
public final class TTSWorker: @unchecked Sendable {
    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let lock = NSLock()
    private var waiter: CheckedContinuation<URL, Error>?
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

    public init(engineName: String) throws {
        guard let engine = LocalTTS.engines[engineName] else {
            throw CLIError("unknown TTS engine '\(engineName)'")
        }
        defaultVoice = engine.defaultVoice
        let python = try LocalTTS.findPython()
        let script = try LocalTTS.findResource("tts_worker.py")

        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = ["-u", script, engine.model, engine.defaultVoice]
        process.standardInput = stdinPipe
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
        guard let data = try? JSONSerialization.data(withJSONObject: request) else {
            throw CLIError("TTS worker: unencodable request")
        }
        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            waiter = continuation
            lock.unlock()
            stdinPipe.fileHandleForWriting.write(data)
            stdinPipe.fileHandleForWriting.write(Data([0x0A]))
        }
    }

    private func handle(line: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            return  // stray non-protocol output
        }
        if json["ready"] != nil { return }
        lock.lock()
        let continuation = waiter
        waiter = nil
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
        let continuation = waiter
        waiter = nil
        lock.unlock()
        continuation?.resume(throwing: error)
    }

    public func shutdown() {
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        try? stdinPipe.fileHandleForWriting.close()
        process.terminate()
    }
}

/// `TTSWorker.generate(text:voice:)` and `shutdown()` already have the
/// protocol's exact shape. Moved from PipelineBackends.swift in PR 4.1.
extension TTSWorker: Synthesizer {}
