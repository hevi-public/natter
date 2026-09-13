import Foundation
import NatterProtocol
import NatterSupport

// ViewStatePublisher — the snapshot-publication machinery from
// `ChatEngine.flushSnapshotIfDirty` (the stream, its continuation, the
// newest-frame rescue box, the dirty flag and the monotonic `seq`), moved in
// PR 6.2 (plan §1.1: NatterClient produces `ClientViewState` "through the
// coalescing stream plus the `latestViewState` rescue box").
//
// What stayed in the engine: the DECISION to flush. That reads the transcript
// revision and `SessionServer.stateVersion`, which are the server's, and the
// check is self-verifying in a way worth keeping where the state is. So the
// engine still calls `flush(now:)` at the end of every handled event and this
// type owns everything about the frame leaving.

/// Two destinations for one frame, at most one frame per handled event.
///
/// The two destinations are not redundant (H2/H8, round-11 v3): the STREAM feeds
/// the view model's queued-job pump, which starves exactly when the MainActor
/// does; the BOX feeds the synchronous rescue drain from the view's own event
/// monitor, which is the only main-thread code that demonstrably runs during a
/// freeze. Removing either re-opens the freeze family.
public final class ViewStatePublisher {
    public nonisolated let viewStates: AsyncStream<ClientViewState>
    /// Newest emitted frame, for the rescue path
    /// (`ConversationViewModel.drainLatest`). Written on every emission. Cheap:
    /// one lock plus a COW struct copy.
    public nonisolated let latest: LockedBox<ClientViewState?>

    private nonisolated let out: AsyncStream<ClientViewState>.Continuation
    private var dirty = false
    /// Monotonic emission counter: seed 0, first emission 1 — which is what
    /// `ConversationViewModel.apply`'s `seq` guard is calibrated against (H9).
    private var seq: UInt64 = 0

    public init() {
        (viewStates, out) = AsyncStream<ClientViewState>.makeStream(
            bufferingPolicy: .bufferingNewest(1))
        latest = LockedBox<ClientViewState?>(nil)
    }

    /// Something UI-visible moved. Set from the property observers of every
    /// published client fact, and by the host for the server-side ones.
    public func markDirty() { dirty = true }

    public var isDirty: Bool { dirty }

    /// Emits one frame if anything moved. `build` is given the `seq` it must
    /// carry, so the counter cannot drift from what was published.
    ///
    /// Returns whether a frame went out, which is what lets the host's
    /// `flushSnapshotIfDirty` keep its own "what did I last publish" watermarks
    /// in step.
    @discardableResult
    public func flushIfDirty(_ build: (UInt64) -> ClientViewState) -> Bool {
        guard dirty else { return false }
        dirty = false
        seq &+= 1
        let frame = build(seq)
        latest.set(frame)
        out.yield(frame)
        return true
    }

    /// H2, and the whole reason this is a class rather than a struct: the runtime
    /// does NOT finish an `AsyncStream` when its continuation is released. A
    /// consumer parked on `viewStates` after the producer dies would wait forever,
    /// pinning the stream storage and its last buffered frame (a full transcript
    /// copy). Empirically verified on this toolchain.
    ///
    /// `deinit` and not the host's, because the host is an actor and reaching an
    /// isolated stored property from its own `deinit` is exactly the kind of access
    /// Swift 6 is narrowing. This object is owned by nothing else, so its `deinit`
    /// fires immediately after the host's — the same moment, with no second owner
    /// able to postpone it. `ConversationViewModel.attach` documents the other
    /// shutdown path (the VM cancels its own pump), and BOTH are still required.
    deinit { out.finish() }

    /// Ends the stream early, for a host that is finished with it before it is
    /// deallocated. Idempotent; `deinit` calls the same thing.
    public nonisolated func finish() { out.finish() }
}
