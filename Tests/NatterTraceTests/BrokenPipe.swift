import Foundation

/// A path that opens for writing and then fails every write: `/dev/fd/N` on
/// the write end of a pipe whose read end is already closed, so each write
/// gets EPIPE. It stands in for a full disk (ENOSPC) or an I/O error (EIO),
/// which a test cannot produce on demand; the file sinks drop every write
/// error alike, so which errno it is does not matter. It ignores SIGPIPE for
/// the whole process, so call it only inside an exit test, whose child
/// process is its own to change.
enum BrokenPipe {
    static func url() -> URL {
        signal(SIGPIPE, SIG_IGN)
        var fds: [Int32] = [0, 0]
        precondition(pipe(&fds) == 0, "pipe() failed, errno \(errno)")
        close(fds[0])
        let url = URL(fileURLWithPath: "/dev/fd/\(fds[1])")
        // Fail loudly if the setup stops doing what it says, rather than
        // letting a sink that never reached its write pass vacuously.
        let probe: FileHandle
        do { probe = try FileHandle(forWritingTo: url) } catch {
            preconditionFailure("\(url.path) did not open for writing: \(error)")
        }
        precondition((try? probe.write(contentsOf: Data("x".utf8))) == nil,
                     "a write to the broken pipe succeeded")
        try? probe.close()
        return url
    }
}
