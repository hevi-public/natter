import Foundation

/// Local neural TTS via MLX models (mlx-audio in the project venv).
/// Heavier than AVSpeechSynthesizer (one-time model load + generation time)
/// but much more natural sounding.
public enum LocalTTS {
    struct Engine {
        let model: String
        let defaultVoice: String
    }

    static let engines: [String: Engine] = [
        // Expressive; supports --instruct for style directions.
        // Speakers: serena, vivian, uncle_fu, ryan, aiden, ono_anna, sohee, eric, dylan
        "qwen": Engine(model: "mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-6bit", defaultVoice: "vivian"),
        // Small and fast with smooth, stable narrator prosody.
        // Voices: af_heart, af_bella, af_nicole, bf_emma, bf_isabella (b = British), …
        "kokoro": Engine(model: "mlx-community/Kokoro-82M-bf16", defaultVoice: "af_heart"),
    ]

    public static func speak(engineName: String, text: String, voice: String?, instruct: String?, outPath: String?) async throws {
        let wav = try await generateWav(engineName: engineName, text: text, voice: voice, instruct: instruct)
        defer { try? FileManager.default.removeItem(at: wav) }
        if let outPath {
            let dest = URL(fileURLWithPath: outPath)
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: wav, to: dest)
            print("wrote \(dest.path)")
        } else {
            try run("/usr/bin/afplay", [wav.path])
        }
    }

    /// Generates speech to a temp wav file and returns its URL; caller deletes it.
    static func generateWav(engineName: String, text: String, voice: String?, instruct: String?) async throws -> URL {
        guard let engine = engines[engineName] else {
            throw CLIError("unknown engine '\(engineName)' (use apple, qwen, or kokoro)")
        }
        let python = try findPython()
        let outDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("speechtest-qwen-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outDir) }

        var args = [
            "-m", "mlx_audio.tts.generate",
            "--model", engine.model,
            "--voice", voice ?? engine.defaultVoice,
            "--text", text,
            "--output_path", outDir.path,
        ]
        // Qwen responds well to style directions; default to a calm narrator.
        let effectiveInstruct = instruct
            ?? (engineName == "qwen"
                ? "Speak calmly and naturally, like a professional audiobook narrator. Even, warm tone. No exaggerated emotion."
                : nil)
        if let effectiveInstruct {
            args += ["--instruct", effectiveInstruct]
        }
        try run(python, args, quiet: true)

        let wavs = try FileManager.default.contentsOfDirectory(at: outDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "wav" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard let wav = wavs.first else {
            throw CLIError("\(engineName): generation produced no audio (run with --engine apple as fallback)")
        }
        let stable = FileManager.default.temporaryDirectory
            .appendingPathComponent("speechtest-reply-\(UUID().uuidString).wav")
        try FileManager.default.moveItem(at: wav, to: stable)
        return stable
    }

    /// The venv lives next to Package.swift; walk up from the binary so the
    /// tool also works when invoked from another directory.
    static func findPython() throws -> String {
        guard let path = locate(".venv/bin/python", executable: true) else {
            throw CLIError(".venv/bin/python not found — run from the project root, or: uv venv .venv && uv pip install -p .venv/bin/python mlx-audio 'misaki[en]' soundfile")
        }
        return path
    }

    /// Finds a file from the project's Resources directory with the same
    /// walk-up search as findPython.
    static func findResource(_ name: String) throws -> String {
        guard let path = locate("Resources/\(name)", executable: false) else {
            throw CLIError("Resources/\(name) not found — run from the project root")
        }
        return path
    }

    private static func locate(_ relativePath: String, executable: Bool) -> String? {
        var candidates = [URL(fileURLWithPath: FileManager.default.currentDirectoryPath)]
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        for _ in 0..<5 {
            candidates.append(dir)
            dir.deleteLastPathComponent()
        }
        for base in candidates {
            let url = base.appendingPathComponent(relativePath)
            let found = executable
                ? FileManager.default.isExecutableFile(atPath: url.path)
                : FileManager.default.fileExists(atPath: url.path)
            if found { return url.path }
        }
        return nil
    }

    private static func run(_ launchPath: String, _ args: [String], quiet: Bool = false) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = args
        if quiet {
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
        }
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CLIError("\(URL(fileURLWithPath: launchPath).lastPathComponent) exited with status \(process.terminationStatus)")
        }
    }
}
