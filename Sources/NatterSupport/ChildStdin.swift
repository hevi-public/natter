import Foundation

/// A child process's stdin that can be written after the child has gone
/// without taking this process down.
///
/// A plain `Pipe` fails that twice over (measured 2026-09-28, macOS 27 /
/// Swift 6.4, ADR 0020): its write end leaves SIGPIPE armed, so a write
/// whose reader has exited kills this process before `FileHandle` sees an
/// error; and with SIGPIPE out of the way, the Objective-C `write(_:)` raises
/// an exception Swift cannot catch. So `init` turns SIGPIPE off for this one
/// descriptor (`F_SETNOSIGPIPE`, not a process-wide ignore) and `write`
/// uses the throwing `write(contentsOf:)`. What a failed write means is the
/// caller's decision; each caller's doc says which it made.
public final class ChildStdin {
    /// Hand this to `Process.standardInput`.
    public let pipe = Pipe()

    public init() {
        let status = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        // Fails only on a bad descriptor. Carrying on would bring SIGPIPE back
        // silently, so fail here, where the cause is visible.
        precondition(status == 0, "F_SETNOSIGPIPE failed, errno \(errno)")
    }

    /// Writes all of `data`, blocking while the pipe is full. Throws when
    /// nothing can read it any more (the child exited: EPIPE) or after
    /// `close()`.
    public func write(_ data: Data) throws {
        try pipe.fileHandleForWriting.write(contentsOf: data)
    }

    /// Closes the write end, so the child reads end-of-file. A second close
    /// does nothing.
    public func close() {
        try? pipe.fileHandleForWriting.close()
    }
}
