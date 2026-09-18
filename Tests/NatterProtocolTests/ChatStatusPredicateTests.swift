import NatterProtocol
import Testing

/// `ChatStatus.isRunning` and `.canInterrupt`, every case, both answers (PR 7.2).
///
/// Until 7.2 three views each switched over every case to answer "is there a session
/// to stop?", and a fourth asked the narrower "is there something to interrupt?".
/// The copies were identical by hand, which is the kind of agreement that survives
/// until someone adds a case. These rows are what the copies asserted between them,
/// so a future `.reconnecting` (or a `.listening` quietly reclassified) has to change
/// a test rather than four views one at a time.
struct ChatStatusPredicateTests {
    @Test("every case that has a session to stop is running", arguments: [
        ChatStatus.starting,
        .installing(InstallProgress(stage: .starting, message: "downloading voice…")),
        .listening, .thinking, .speaking,
    ])
    func running(status: ChatStatus) {
        #expect(status.isRunning)
    }

    @Test("a stopped or failed engine is not running", arguments: [
        ChatStatus.idle, .failed(EngineFailure(kind: .harnessDied, message: "claude exited with status 1")),
    ])
    func notRunning(status: ChatStatus) {
        // `.failed` is the row that forbids `!= .idle`: a failed engine has nothing
        // left to stop, and describing it as running offers the user a Stop button
        // that does nothing and a deletion warning that lies.
        #expect(!status.isRunning)
    }

    @Test("only a reply in flight can be interrupted", arguments: [
        ChatStatus.thinking, .speaking,
    ])
    func interruptible(status: ChatStatus) {
        #expect(status.canInterrupt)
        #expect(status.isRunning)   // interruptible implies running
    }

    @Test("nothing else can be interrupted, running or not", arguments: [
        ChatStatus.idle, .starting,
        .installing(InstallProgress(stage: .starting, message: "downloading voice…")), .listening,
        .failed(EngineFailure(kind: .harnessDied, message: "claude exited with status 1")),
    ])
    func notInterruptible(status: ChatStatus) {
        // `.listening` is why this is a separate predicate and not `isRunning`: the
        // engine is up with nothing in flight, and an enabled Interrupt there is what
        // made the button read as dead.
        #expect(!status.canInterrupt)
    }
}
