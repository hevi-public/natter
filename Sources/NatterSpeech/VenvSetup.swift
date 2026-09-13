import Foundation
import NatterSupport

/// Creates and locates the Python environment the local neural voices
/// (kokoro/qwen) run in.
///
/// A delivered `.app` has no project checkout under it, so it cannot rely on
/// the repo's `.venv` — and the setup cannot live in `make-app.sh` either,
/// because whoever receives the bundle never runs that script. So the app
/// provisions its own venv on demand, in Application Support next to
/// `preferences.json` and `conversations.json`.
///
/// A checkout's `.venv` still wins when there is one (see
/// `LocalTTS.findPython`), so the developer workflow is untouched: the 1.1 GB
/// of torch/mlx already on disk is not downloaded a second time.
///
/// Moved from SpeechChatCore/VenvSetup.swift in PR 4.1 (plan §3 Phase 4),
/// verbatim; `VoiceSession.ensureLocalVoicesInstalled` (NatterComposition) is now
/// this module's one cross-module caller (`findToolchain`/`Toolchain` made
/// `public` for it — everything else here already was).
public enum VenvSetup {
    public static let packages = ["mlx-audio", "misaki[en]", "soundfile"]

    /// misaki's English G2P calls `spacy.load("en_core_web_sm")`, and that
    /// model ships separately from every package above — pip cannot resolve
    /// it by name. Without it kokoro raises E050 on its first sentence and
    /// every one after; misaki's own runtime "download it now" fallback
    /// prints success and installs nothing, because it shells out to a pip
    /// that a uv-created venv does not have. So: seed pip, then fetch the
    /// model explicitly, and treat it as part of the install.
    static let spacyModel = "en_core_web_sm"

    /// What to run by hand to populate a venv this app does not own.
    /// Quoted: an unquoted misaki[en] is a glob to the shell this gets pasted into.
    public static func manualInstall(python: String) -> String {
        let quoted = packages.map { "'\($0)'" }.joined(separator: " ")
        return "uv pip install -p \(python) \(quoted) && \(python) -m spacy download \(spacyModel)"
    }

    /// mlx-audio and soundfile need >= 3.10; misaki caps at < 3.13. Only the
    /// intersection is worth building a venv from — and it rules out
    /// `/usr/bin/python3`, which is still 3.9.6 on macOS 26, so "there is a
    /// python3 on the machine" is never enough on its own.
    static let supportedPythons = ["3.12", "3.11", "3.10"]

    /// The venv this app owns, and the only one it ever writes to. The path is
    /// `NatterSupport.AppSupportLocator`'s since PR 7.4 — one owner of the
    /// Application Support folder, which is what made PR 8.3's move of this venv
    /// a change to one file.
    ///
    /// `fromProcessEnvironment()` since PR 8.3, not `AppSupportLocator(base:)`:
    /// that factory is what runs the 8.3 migration, and this accessor is the one
    /// that MUST see the result of it. Asking for `…/Natter/venv` before the
    /// ~1 GB directory has been moved out of `…/SpeechChat/` would report it
    /// missing and send `VenvSetup` off to provision a second copy.
    public static var managedVenv: URL {
        AppSupportLocator.fromProcessEnvironment().venvDirectory
    }

    public static func python(of venv: URL) -> String {
        venv.appendingPathComponent("bin/python").path
    }

    public static func isManaged(python path: String) -> Bool {
        path == python(of: managedVenv)
    }

    // MARK: - what is on disk

    public enum Resolution {
        /// A venv exists and can import the packages.
        case ready(python: String)
        /// A venv exists but the packages are not in it — a half-finished
        /// install, or a venv made by hand and never populated.
        case incomplete(python: String, isManaged: Bool)
        case missing
    }

    public static func resolve() -> Resolution {
        guard let python = LocalTTS.locatePython() else { return .missing }
        if isComplete(python: python) { return .ready(python: python) }
        return .incomplete(python: python, isManaged: isManaged(python: python))
    }

    /// Whether the packages are actually importable. Presence of `bin/python`
    /// is not enough: an install interrupted halfway leaves the interpreter
    /// behind with an empty site-packages, and that used to surface much later
    /// as an unexplained TTS-worker exit rather than as "setup did not finish".
    /// `find_spec` rather than a real import — this runs on every start, and
    /// importing mlx_audio drags in torch (seconds).
    public static func isComplete(python: String) -> Bool {
        guard FileManager.default.isExecutableFile(atPath: python) else { return false }
        let modules = ["mlx_audio", "misaki", "soundfile", spacyModel]
            .map { "'\($0)'" }.joined(separator: ", ")
        let probe = "import importlib.util as u, sys;"
            + "sys.exit(0 if all(u.find_spec(m) for m in (\(modules))) else 1)"
        return runQuiet(python, ["-c", probe]) == 0
    }

    // MARK: - provisioning

    /// Builds `managedVenv`, yielding progress lines as it goes; finishes when
    /// the environment is usable, throws otherwise. Cancelling the iteration
    /// kills the child process (the engine does this when the user presses
    /// Stop mid-download).
    public static func provision() -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let work = Task.detached {
                do {
                    try await install { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    /// Shown when there is nothing on the machine to build a venv with.
    public static let toolchainGuidance =
        "local voices need uv or Python 3.10–3.12, and neither was found. "
        + "Install one (brew install uv), then start again — or point NATTER_VENV "
        + "at a venv that already has the voice packages."

    private static func install(progress: @escaping @Sendable (String) -> Void) async throws {
        guard let toolchain = findToolchain() else { throw CLIError(toolchainGuidance) }
        let venv = managedVenv
        let interpreter = python(of: venv)
        try FileManager.default.createDirectory(
            at: venv.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        do {
            switch toolchain {
            case .uv(let uv):
                progress("creating the environment")
                // uv fetches a managed CPython when the machine has no
                // suitable one — the reason it is preferred over a bare
                // python3, which on a stock Mac is too old to use at all.
                // --seed because `spacy download`, below, is a pip front end.
                try await runStreaming(
                    uv, ["venv", "--seed", "--python", supportedPythons[0], venv.path], progress
                )
                progress("downloading packages")
                try await runStreaming(uv, ["pip", "install", "--python", interpreter] + packages, progress)
            case .python(let python3):
                progress("creating the environment")
                try await runStreaming(python3, ["-m", "venv", venv.path], progress)
                progress("downloading packages")
                try await runStreaming(interpreter, ["-m", "pip", "install", "--upgrade", "pip"], progress)
                try await runStreaming(interpreter, ["-m", "pip", "install"] + packages, progress)
            }
            progress("installing the text analyzer")
            try await runStreaming(interpreter, ["-m", "spacy", "download", spacyModel], progress)
            guard isComplete(python: interpreter) else {
                throw CLIError("the voice packages installed but cannot be imported")
            }
        } catch {
            // Leave nothing half-built: a venv with bin/python and no packages
            // would be found on the next start, skip setup, and fail deep
            // inside the TTS worker instead of here.
            try? FileManager.default.removeItem(at: venv)
            throw error
        }
    }

    // `public` since PR 4.1 (plan §3 Phase 4): moved from SpeechChatCore,
    // where `ChatEngine.ensureLocalVoicesInstalled` called this in the same
    // module; the call is now cross-module and needs the signature it always
    // effectively had.
    public enum Toolchain {
        case uv(String)
        case python(String)
    }

    public static func findToolchain() -> Toolchain? {
        if let uv = findUV() { return .uv(uv) }
        if let python = findInterpreter() { return .python(python) }
        return nil
    }

    /// Candidates are *verified by running them*, not just by existing: a
    /// GUI app inherits a stripped PATH, and the shims that show up in these
    /// directories (pyenv's, in particular) do not all survive that.
    static func findUV() -> String? {
        var candidates = ["/opt/homebrew/bin/uv", "/usr/local/bin/uv"]
        candidates += [".local/bin/uv", ".cargo/bin/uv", ".pyenv/shims/uv"].map(inHome)
        candidates += pathEntries.map { $0 + "/uv" }
        return candidates.first { runQuiet($0, ["--version"]) == 0 }
    }

    static func findInterpreter() -> String? {
        var candidates: [String] = []
        for version in supportedPythons {
            candidates += [
                "/opt/homebrew/bin/python\(version)",
                "/usr/local/bin/python\(version)",
                "/Library/Frameworks/Python.framework/Versions/\(version)/bin/python\(version)",
            ]
            candidates += pathEntries.map { "\($0)/python\(version)" }
        }
        // pyenv's interpreters live outside every standard bin directory.
        let versionsDir = URL(fileURLWithPath: inHome(".pyenv/versions"), isDirectory: true)
        let installed = (try? FileManager.default.contentsOfDirectory(atPath: versionsDir.path)) ?? []
        candidates += installed.sorted(by: >).map {
            versionsDir.appendingPathComponent("\($0)/bin/python3").path
        }
        candidates += pathEntries.map { "\($0)/python3" }
        return candidates.first(where: isSupportedPython)
    }

    private static func isSupportedPython(_ path: String) -> Bool {
        guard FileManager.default.isExecutableFile(atPath: path) else { return false }
        let probe = "import sys; print('%d.%d' % sys.version_info[:2])"
        guard let (status, output) = runCapturing(path, ["-c", probe]), status == 0 else { return false }
        return supportedPythons.contains(output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: - subprocess plumbing

    private static func inHome(_ relative: String) -> String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(relative).path
    }

    // `NatterSupport.ProcessEnvironment`, not the raw process environment,
    // directly, since this file crossed into `Sources/Natter*` in PR 4.1 —
    // `scripts/check-architecture.py` rule 6 allows the raw read only in
    // NatterSupport (TraceConfig.swift, ProcessEnvironment.swift).
    private static var pathEntries: [String] {
        (ProcessEnvironment.inherited["PATH"] ?? "")
            .split(separator: ":").map(String.init).filter { !$0.isEmpty }
    }

    /// A Finder-launched app gets `/usr/bin:/bin:/usr/sbin:/sbin` and nothing
    /// else, so uv would not find the tools it shells out to. Put the usual
    /// install prefixes back before handing the environment to a child.
    private static var childEnvironment: [String: String] {
        var environment = ProcessEnvironment.inherited
        let prefixes = ["/opt/homebrew/bin", "/usr/local/bin", inHome(".local/bin"), inHome(".cargo/bin")]
        let existing = pathEntries
        environment["PATH"] = (prefixes.filter { !existing.contains($0) } + existing).joined(separator: ":")
        return environment
    }

    @discardableResult
    private static func runQuiet(_ launchPath: String, _ arguments: [String]) -> Int32? {
        runCapturing(launchPath, arguments)?.status
    }

    private static func runCapturing(_ launchPath: String, _ arguments: [String]) -> (status: Int32, output: String)? {
        guard FileManager.default.isExecutableFile(atPath: launchPath) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        process.environment = childEnvironment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private static func runStreaming(
        _ launchPath: String, _ arguments: [String], _ progress: @escaping @Sendable (String) -> Void
    ) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        process.environment = childEnvironment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let pending = LockedBox(Data())
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            var buffer = pending.get()
            buffer.append(data)
            // Split on \r as well as \n: pip and uv draw download progress
            // with carriage returns, and a newline-only splitter would grow
            // one line to megabytes before ever reporting anything.
            while let end = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                let line = String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self)
                buffer = Data(buffer[buffer.index(after: end)...])
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { progress(trimmed) }
            }
            pending.set(buffer)
        }

        try process.run()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // waitUntilExit blocks; keep it off the cooperative pool —
                // this wait is minutes long on a first install.
                DispatchQueue.global().async {
                    process.waitUntilExit()
                    continuation.resume()
                }
            }
        } onCancel: {
            process.terminate()
        }
        pipe.fileHandleForReading.readabilityHandler = nil

        try Task.checkCancellation()
        guard process.terminationStatus == 0 else {
            let tool = URL(fileURLWithPath: launchPath).lastPathComponent
            throw CLIError("\(tool) \(arguments.first ?? "") failed (status \(process.terminationStatus))")
        }
    }
}
