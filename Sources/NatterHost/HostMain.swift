import Foundation
import NatterHostProtocol
import NatterSupport

/// `NatterHost`: one conversation's engine, headless, driven by another
/// process over a pair of pipes (ADR 0015). The frontend under `gpui/` spawns
/// it; `scripts/verify-host.sh` drives it the same way.
///
/// The protocol moves off fds 0 and 1 before anything else runs, because code
/// below the host prints to stdout (the speech-model download, store
/// diagnostics) and a subprocess would otherwise inherit the command pipe.
@main
struct HostMain {
    static func main() async {
        guard let channel = ProtocolChannel.claim() else {
            FileHandle.standardError.write(Data("NatterHost: could not claim the protocol pipes\n".utf8))
            exit(70)
        }
        // A frontend that died mid-write must end in `outputClosed`, which
        // stops the engine and refuses every parked ask — not in a SIGPIPE
        // that kills the process with the harness still waiting on an answer.
        signal(SIGPIPE, SIG_IGN)
        let options: HostOptions
        do {
            options = try HostOptions(Array(CommandLine.arguments.dropFirst()))
        } catch {
            FileHandle.standardError.write(Data("NatterHost: \(error.localizedDescription)\n\(HostOptions.usage)\n".utf8))
            exit(64)
        }
        guard DataDirectoryLock.acquire() else { exit(75) }
        let session = HostSession(options: options, channel: channel)
        await session.run()
    }
}

/// One host per data directory. `AppModel` debounces its store writes, so a
/// second host started on the same `conversations.json` — a quick relaunch
/// while the first is still flushing — would overwrite it with an older list.
/// The lock is held for the life of the process and released by the kernel
/// when it exits, however it exits.
enum DataDirectoryLock {
    static func acquire() -> Bool {
        let directory = AppSupportLocator.fromProcessEnvironment().conversationsFile.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent(".natter-host.lock").path
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            FileHandle.standardError.write(Data("NatterHost: another NatterHost is using \(directory.path)\n".utf8))
            return false
        }
        return true   // fd deliberately never closed: closing releases the lock
    }
}
