import Foundation
import NatterClient
import NatterProtocol
import Testing

/// `ViewStatePublisher`: emit only when something moved, and never go backwards.
struct ViewStatePublisherTests {
    static let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func frame(_ seq: UInt64, status: ChatStatus = .listening) -> ClientViewState {
        ClientViewState(
            status: status, transcript: [], transcriptRevision: 0, structureRevision: 0,
            partialText: "", micOpen: true, bargeIn: .full,
            claudeSessionID: nil, activeModel: nil, pendingApprovals: [],
            pendingSpeechText: nil, seq: seq, emittedAt: Self.t0)
    }

    @Test("nothing is emitted until something is marked dirty")
    func cleanPublisherEmitsNothing() {
        let publisher = ViewStatePublisher()
        #expect(!publisher.isDirty)
        var built = 0
        #expect(publisher.flushIfDirty { seq in built += 1; return self.frame(seq) } == false)
        #expect(built == 0, "a clean flush must not even build a frame")
        #expect(publisher.latest.get() == nil)
    }

    @Test("a dirty flush emits once and goes clean again")
    func dirtyFlushEmitsOnce() {
        let publisher = ViewStatePublisher()
        publisher.markDirty()
        #expect(publisher.flushIfDirty { self.frame($0) })
        #expect(!publisher.isDirty)
        #expect(publisher.flushIfDirty { self.frame($0) } == false)
    }

    /// Seed 0, first emission 1 — which is what `ConversationViewModel.apply`'s seq
    /// guard is calibrated against (H9: a fresh engine's seeded view model must have
    /// its first re-publish suppressed).
    @Test("seq starts at 1 and is monotone across flushes")
    func seqIsMonotone() async {
        let publisher = ViewStatePublisher()
        var seqs: [UInt64] = []
        for _ in 0..<4 {
            publisher.markDirty()
            publisher.flushIfDirty { seq in
                seqs.append(seq)
                return self.frame(seq)
            }
        }
        #expect(seqs == [1, 2, 3, 4])
        #expect(publisher.latest.get()?.seq == 4)
    }

    /// Two destinations for one frame, and they are not redundant (H2/H8): the
    /// stream feeds the view model's queued-job pump, which starves exactly when the
    /// MainActor does; the box feeds the synchronous rescue drain.
    @Test("every frame reaches both the stream and the rescue box")
    func bothDestinations() async {
        let publisher = ViewStatePublisher()
        publisher.markDirty()
        publisher.flushIfDirty { self.frame($0, status: .thinking) }
        #expect(publisher.latest.get()?.status == .thinking)
        publisher.finish()
        var fromStream: [ClientViewState] = []
        for await frame in publisher.viewStates { fromStream.append(frame) }
        #expect(fromStream.map(\.seq) == [1])
        #expect(fromStream.first?.status == .thinking)
    }

    /// `.bufferingNewest(1)` — latest-wins coalescing drops intermediate frames,
    /// which is safe because every consumer is level-triggered (`ClientViewState`'s
    /// own doc comment says why).
    @Test("the stream keeps only the newest unread frame")
    func streamCoalesces() async {
        let publisher = ViewStatePublisher()
        for status in [ChatStatus.starting, .listening, .thinking, .speaking] {
            publisher.markDirty()
            publisher.flushIfDirty { self.frame($0, status: status) }
        }
        publisher.finish()
        var fromStream: [ClientViewState] = []
        for await frame in publisher.viewStates { fromStream.append(frame) }
        #expect(fromStream.count == 1, "four emissions, one buffered")
        #expect(fromStream.first?.seq == 4)
        // The box, unlike the stream, is a mirror rather than a queue: it holds the
        // newest too, which is what makes the rescue drain lossless for the thing
        // that matters (what the UI should look like NOW).
        #expect(publisher.latest.get()?.seq == 4)
    }

    /// H2: the runtime does not finish an `AsyncStream` when its continuation is
    /// released, so the stream has to be ended explicitly — and since the engine is
    /// an actor whose `deinit` should not reach isolated state, this object's own
    /// `deinit` is where it happens. A consumer parked here after the producer dies
    /// would otherwise wait forever, holding its last frame (a full transcript).
    @Test("releasing the publisher finishes its stream (H2)")
    func deinitFinishesTheStream() async {
        var stream: AsyncStream<ClientViewState>?
        do {
            let publisher = ViewStatePublisher()
            publisher.markDirty()
            publisher.flushIfDirty { self.frame($0, status: .speaking) }
            stream = publisher.viewStates
        }   // the publisher is released here and nothing else holds it
        var received: [ClientViewState] = []
        for await frame in stream! { received.append(frame) }
        #expect(received.map(\.seq) == [1], "the loop ended, so the stream was finished")
    }

    @Test("finish is idempotent")
    func finishTwice() async {
        let publisher = ViewStatePublisher()
        publisher.finish()
        publisher.finish()
        var count = 0
        for await _ in publisher.viewStates { count += 1 }
        #expect(count == 0)
    }
}
