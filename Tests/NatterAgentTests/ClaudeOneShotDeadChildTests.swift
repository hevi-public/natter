import Foundation
import Testing
@testable import NatterAgent

/// `ClaudeOneShot` writes its prompt to a child that may already have exited
/// (a bad install, a crash at startup). Before ADR 0019 that write killed the
/// whole process with SIGPIPE. Now the prompt is dropped and the child's exit
/// is what `complete` reports, since it says why. This is an exit test, so a
/// regression fails the named test instead of the run.
struct ClaudeOneShotDeadChildTests {
    @Test("a prompt the child never reads is dropped, and complete() reports the child's exit status")
    func unreadPromptReportsTheExit() async {
        await #expect(processExitsWith: .success) {
            // Exits 3 without reading stdin, whatever argv it is given.
            let script = FileManager.default.temporaryDirectory
                .appendingPathComponent("natter-oneshot-\(UUID().uuidString).sh")
            defer { try? FileManager.default.removeItem(at: script) }
            try Data("#!/bin/sh\nexit 3\n".utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            // Far more than a pipe holds, so the write is still blocked when the
            // child exits and gets EPIPE, whichever of the two starts first.
            let prompt = String(repeating: "x", count: 1 << 20)
            let failure = await #expect(throws: ClaudeOneShot.Failure.self) {
                try await ClaudeOneShot(standIn: script).complete(system: "", user: prompt)
            }
            guard case .exited(let status) = failure else {
                Issue.record("expected .exited, got \(String(describing: failure))")
                return
            }
            #expect(status == 3)
        }
    }
}
