import Foundation
import NatterSupport

/// Local neural TTS via MLX models (mlx-audio in the project venv).
/// Heavier than AVSpeechSynthesizer (one-time model load + generation time)
/// but much more natural sounding.
///
/// Moved from SpeechChatCore/LocalTTS.swift in PR 4.1 (plan §3 Phase 4),
/// verbatim. `CLIError` was the SpeechChatCore re-export of
/// `NatterSupport.CLIError`; now the real thing, via `import NatterSupport`.
public enum LocalTTS {
    struct Engine {
        let model: String
        let defaultVoice: String
    }

    // Keyed by `TTSEngine` since PR 4.4 (plan §3 Phase 4) — `.apple` is
    // deliberately absent, exactly as the old String-keyed table never had
    // an "apple" entry (it isn't an MLX engine; see `SpeechType.voice` and
    // `PipelineBackends.live`, which both branch on `.apple` before this
    // table is ever consulted).
    static let engines: [TTSEngine: Engine] = [
        // Expressive; supports --instruct for style directions.
        // Speakers: serena, vivian, uncle_fu, ryan, aiden, ono_anna, sohee, eric, dylan
        .qwen: Engine(model: "mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-6bit", defaultVoice: "vivian"),
        // Small and fast with smooth, stable narrator prosody.
        // Voices: af_heart, af_bella, af_nicole, bf_emma, bf_isabella (b = British), …
        .kokoro: Engine(model: "mlx-community/Kokoro-82M-bf16", defaultVoice: "af_heart"),
    ]

    /// `engineName` stays a raw `String` here: this is the CLI-facing
    /// `natter speak --engine` path (TTS.swift), which validates the
    /// argument (`TTSEngine(rawValue:)`) itself before ever reaching this
    /// call — unrecognised strings never get this far.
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
        guard let parsedEngine = TTSEngine(rawValue: engineName), let engine = engines[parsedEngine] else {
            throw CLIError("unknown engine '\(engineName)' (use apple, qwen, or kokoro)")
        }
        let python = try findPython()
        let outDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("natter-qwen-\(UUID().uuidString)")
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
            .appendingPathComponent("natter-reply-\(UUID().uuidString).wav")
        try FileManager.default.moveItem(at: wav, to: stable)
        return stable
    }

    /// `NATTER_VENV` (`SPEECHCHAT_VENV` for one release after PR 8.2) points at
    /// a venv directory the walk-up below would not find.
    static let venvOverrideKey = ProcessEnvironment.keyPrefix + "VENV"

    /// The venv lives next to Package.swift; walk up from the binary so the
    /// tool also works when invoked from another directory.
    static func findPython() throws -> String {
        // Overridable so a venv that does not sit next to Package.swift can
        // still be used — a shared one, or a checkout whose layout the walk
        // below does not anticipate (parity with NATTER_PREFERENCES_FILE
        // / NATTER_PERMISSIONS_FILE).
        //
        // `NatterSupport.ProcessEnvironment`, not the raw process environment,
        // directly, since this file crossed into `Sources/Natter*` in PR 4.1 —
        // `scripts/check-architecture.py` rule 6 allows the raw read only in
        // NatterSupport (TraceConfig.swift, ProcessEnvironment.swift).
        // `renamed`, so `SPEECHCHAT_VENV` keeps working for one release after
        // the PR 8.2 rename (ADR 0004).
        if let override = ProcessEnvironment.renamed(venvOverrideKey),
           !override.isEmpty {
            let python = URL(fileURLWithPath: override, isDirectory: true)
                .appendingPathComponent("bin/python").path
            guard FileManager.default.isExecutableFile(atPath: python) else {
                throw CLIError("\(venvOverrideKey)=\(override) has no executable bin/python")
            }
            return python
        }
        if let path = locate(".venv/bin/python", executable: true) { return path }
        // Last, the venv the app builds for itself (VenvSetup): a bundle
        // handed to someone else has no checkout under it, so this is the
        // only candidate that exists there. A checkout's own .venv still
        // wins above — a developer's environment is not second-guessed.
        let managed = VenvSetup.python(of: VenvSetup.managedVenv)
        if FileManager.default.isExecutableFile(atPath: managed) { return managed }
        throw CLIError("local voices are not set up — start a conversation in Natter and it installs them, or, from a checkout: uv venv .venv && uv pip install -p .venv/bin/python mlx-audio 'misaki[en]' soundfile")
    }

    /// `findPython` as a question rather than an error — the app asks before
    /// deciding whether it needs to run setup.
    public static func locatePython() -> String? {
        try? findPython()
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
        // 5 levels is exactly the deepest supported layout —
        // dist/Natter.app/Contents/MacOS/Natter → project root.
        for _ in 0..<5 {
            candidates.append(dir)
            dir.deleteLastPathComponent()
        }
        // A git worktree (.claude/worktrees/<name>/) is a full checkout, so it
        // has its own Resources/ — but .venv is gitignored, which means it
        // exists only in the main clone, three levels further up and out of
        // the walk's reach. Fall back to the main clone instead of simply
        // walking further: it lands on the right directory whatever the
        // worktree's depth, and never on an unrelated .venv that happens to
        // sit above the project. Worktree-local files still win — the main
        // clone is appended last.
        if let mainClone = candidates.lazy.compactMap(mainCheckout(of:)).first {
            candidates.append(mainClone)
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

    /// The main clone behind a git worktree, or nil if `dir` is not one.
    /// A worktree's `.git` is a *file* reading
    /// `gitdir: <main>/.git/worktrees/<name>`; a plain checkout has a `.git`
    /// directory, which reads as nil here and needs no fallback anyway.
    private static func mainCheckout(of dir: URL) -> URL? {
        guard let contents = try? String(contentsOf: dir.appendingPathComponent(".git"), encoding: .utf8),
              let line = contents.split(whereSeparator: \.isNewline).first,
              line.hasPrefix("gitdir:")
        else { return nil }
        let gitDir = URL(
            fileURLWithPath: String(line.dropFirst("gitdir:".count)).trimmingCharacters(in: .whitespaces),
            relativeTo: dir
        ).standardizedFileURL
        let worktrees = gitDir.deletingLastPathComponent()
        guard worktrees.lastPathComponent == "worktrees" else { return nil }
        // <main>/.git/worktrees/<name> → <main>
        return worktrees.deletingLastPathComponent().deletingLastPathComponent()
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
