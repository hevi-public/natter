import Foundation

/// A persistent MLX TTS process (Resources/tts_worker.py): the model loads
/// once at startup, then each request only pays generation time (~0.3s per
/// sentence for Kokoro on an M2, versus 2-4s when spawning per sentence).
///
/// One request is in flight at a time — the chat pipeline's generation stage
/// is serial by design.
final class TTSWorker: @unchecked Sendable {
    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let lock = NSLock()
    private var waiter: CheckedContinuation<URL, Error>?
    private let defaultVoice: String

    init(engineName: String) throws {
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

        var buffer = Data()
        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer = Data(buffer[buffer.index(after: newline)...])
                self?.handle(line: line)
            }
        }
        process.terminationHandler = { [weak self] process in
            self?.fail(CLIError("TTS worker exited with status \(process.terminationStatus)"))
        }
        try process.run()
    }

    func generate(text: String, voice: String?) async throws -> URL {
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

    func shutdown() {
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        try? stdinPipe.fileHandleForWriting.close()
        process.terminate()
    }
}
