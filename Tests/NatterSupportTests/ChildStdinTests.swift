import Foundation
import NatterSupport
import Testing

/// A write to a child that has gone must be an error the caller can drop or
/// report, not the end of this process. A plain `Pipe` ends it twice over
/// (measured 2026-09-28, macOS 27 / Swift 6.4, ADR 0019): SIGPIPE under the
/// default disposition, which this runner, its exit-test children and the
/// app all have, and an uncaught Objective-C exception from `write(_:)` once
/// SIGPIPE is out of the way. Either would kill the whole test run, so these
/// rows are exit tests: a regression fails one named test, as
/// `.success → .signal(SIGPIPE)` or `.signal(SIGABRT)`.
struct ChildStdinDeadReaderTests {
    @Test("a write to a child that has exited throws EPIPE instead of killing the process")
    func writeAfterChildExitThrows() async {
        await #expect(processExitsWith: .success) {
            let stdin = ChildStdin()
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/usr/bin/true")
            child.standardInput = stdin.pipe
            try child.run()
            // Once the child has exited, nothing holds the read end: Process
            // closed this side's copy at launch.
            child.waitUntilExit()
            let error = #expect(throws: (any Error).self) {
                try stdin.write(Data("dropped\n".utf8))
            }
            let underlying = (error as NSError?)?.userInfo[NSUnderlyingErrorKey] as? NSError
            #expect(underlying?.domain == NSPOSIXErrorDomain)
            #expect(underlying?.code == Int(EPIPE))
        }
    }

    @Test("a write after close() throws instead of raising")
    func writeAfterCloseThrows() async {
        await #expect(processExitsWith: .success) {
            let stdin = ChildStdin()
            stdin.close()
            stdin.close()
            #expect(throws: (any Error).self) {
                try stdin.write(Data("dropped\n".utf8))
            }
        }
    }
}

/// What the SIGPIPE change must not cost: a live child still gets every byte.
struct ChildStdinDeliveryTests {
    @Test("a live child reads every byte written, then end-of-file after close()")
    func liveChildReadsEveryByte() throws {
        let stdin = ChildStdin()
        let stdout = Pipe()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/cat")
        child.standardInput = stdin.pipe
        child.standardOutput = stdout
        try child.run()
        try stdin.write(Data("one\n".utf8))
        try stdin.write(Data("two\n".utf8))
        stdin.close()
        // `cat` exits at end-of-file, so this read ends only if close() sent it.
        let echoed = try stdout.fileHandleForReading.readToEnd()
        child.waitUntilExit()
        #expect(echoed == Data("one\ntwo\n".utf8))
        #expect(child.terminationStatus == 0)
    }
}
