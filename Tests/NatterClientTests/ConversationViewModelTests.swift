import Foundation
import NatterClient
import NatterProtocol
import NatterSupport
import Testing

/// `ConversationViewModel.apply` — H4's assignment order, the per-property
/// equality guards, and the rescue path's `seq` guard.
@MainActor
struct ConversationViewModelApplyTests {
    static let t0 = Date(timeIntervalSince1970: 1_000_000)

    static func frame(
        seq: UInt64,
        status: ChatStatus = .listening,
        transcript: [ChatTurn] = [],
        revision: UInt64 = 0,
        structureRevision: UInt64 = 0,
        partialText: String = "",
        micOpen: Bool = true,
        bargeIn: BargeInMode = .full,
        claudeSessionID: String? = nil,
        activeModel: String? = nil,
        pendingApprovals: [PermissionAsk] = [],
        pendingSpeechText: String? = nil
    ) -> ClientViewState {
        ClientViewState(
            status: status, transcript: transcript,
            transcriptRevision: revision, structureRevision: structureRevision,
            partialText: partialText, micOpen: micOpen, bargeIn: bargeIn,
            claudeSessionID: claudeSessionID, activeModel: activeModel,
            pendingApprovals: pendingApprovals, pendingSpeechText: pendingSpeechText,
            seq: seq, emittedAt: t0)
    }

    static let assistantID = UUID(uuidString: "a0000000-0000-4000-8000-000000000001")!

    /// H4, recorded as an incident rather than a preference: the CLI renderer
    /// APPENDS to the current terminal line for transcript growth and then blows
    /// the whole line away with `\r ESC[2K` for a partial. A coalesced frame can
    /// carry both — assistant text that grew AND a fresh partial — and the other
    /// order interleaves them and corrupts the output. `status` goes first so the
    /// CLI's quit sink runs before the renderer touches the terminal on a terminal
    /// `.failed` frame.
    ///
    /// Asserted by OBSERVING the assignments rather than by reading the source: the
    /// `@Published` projections fire `objectWillChange` in assignment order, so a
    /// sink that records which property changed records the order.
    @Test("apply assigns status, then transcript, then partialText (H4)")
    func applyOrderIsLoadBearing() {
        let viewModel = ConversationViewModel(seed: Self.frame(seq: 0, status: .idle))
        var order: [String] = []
        // One sink per property, each recording its own name when it fires. The
        // coalesced frame below changes all three, so what comes out is the order.
        let tokens = [
            viewModel.$status.dropFirst().sink { _ in order.append("status") },
            viewModel.$transcript.dropFirst().sink { _ in order.append("transcript") },
            viewModel.$partialText.dropFirst().sink { _ in order.append("partialText") },
        ]
        viewModel.apply(Self.frame(
            seq: 1,
            status: .speaking,
            transcript: [ChatTurn(
                id: Self.assistantID, role: .assistant, text: "It is half past",
                isComplete: false)],
            revision: 1,
            partialText: "and what about"), via: .pump)
        #expect(order == ["status", "transcript", "partialText"])
        #expect(viewModel.transcript.first?.text == "It is half past")
        #expect(viewModel.partialText == "and what about")
        _ = tokens
    }

    @Test("a property that did not change is not re-assigned")
    func equalityGuards() {
        let seed = Self.frame(seq: 0, status: .listening, partialText: "hello")
        let viewModel = ConversationViewModel(seed: seed)
        var fires = 0
        let token = viewModel.$status.dropFirst().sink { _ in fires += 1 }
        // Same status, new seq: @Published fires objectWillChange on EVERY
        // assignment, equal or not, and the sinks hanging off these publishers must
        // fire no more often than they did.
        viewModel.apply(Self.frame(seq: 1, status: .listening, partialText: "hello"), via: .pump)
        #expect(fires == 0)
        viewModel.apply(Self.frame(seq: 2, status: .thinking, partialText: "hello"), via: .pump)
        #expect(fires == 1)
        _ = token
    }

    /// The rescue can overtake a starved pump job that is holding an earlier frame;
    /// without the guard that job would roll the UI backward when a real keypress
    /// finally drains it.
    @Test("a frame older than the last applied one is dropped")
    func staleFramesAreDropped() {
        let viewModel = ConversationViewModel(seed: Self.frame(seq: 0, status: .idle))
        viewModel.apply(Self.frame(seq: 5, status: .speaking), via: .rescue)
        #expect(viewModel.status == .speaking)
        viewModel.apply(Self.frame(seq: 4, status: .idle), via: .pump)
        #expect(viewModel.status == .speaking, "seq 4 is older than 5 and must not apply")
        viewModel.apply(Self.frame(seq: 6, status: .listening), via: .pump)
        #expect(viewModel.status == .listening)
    }

    /// The rescue drain reads the engine's newest-frame box synchronously, from
    /// runloop event dispatch — main-thread code that demonstrably runs while
    /// queued MainActor jobs starve.
    @Test("drainLatest applies the newest frame in the rescue box")
    func drainLatestAppliesNewest() {
        let viewModel = ConversationViewModel(seed: Self.frame(seq: 0, status: .idle))
        let box = LockedBox<ClientViewState?>(nil)
        viewModel.attach(to: AsyncStream<ClientViewState>.makeStream().0, rescue: box)
        viewModel.drainLatest()
        #expect(viewModel.status == .idle, "an empty box applies nothing")
        box.set(Self.frame(seq: 1, status: .thinking, partialText: "wait"))
        box.set(Self.frame(seq: 2, status: .speaking, partialText: "no, this one"))
        viewModel.drainLatest()
        #expect(viewModel.status == .speaking)
        #expect(viewModel.partialText == "no, this one")
        // Re-reading the same box is a harmless no-op: the engine only emits when
        // UI state actually moved, so during a quiet stretch the box legitimately
        // holds a frame many seconds old.
        viewModel.drainLatest()
        #expect(viewModel.status == .speaking)
    }

    @Test("a stale frame in the rescue box cannot roll the mirror back")
    func drainLatestHonoursTheSeqGuard() {
        let viewModel = ConversationViewModel(seed: Self.frame(seq: 0, status: .idle))
        let box = LockedBox<ClientViewState?>(nil)
        viewModel.attach(to: AsyncStream<ClientViewState>.makeStream().0, rescue: box)
        viewModel.apply(Self.frame(seq: 9, status: .speaking), via: .pump)
        box.set(Self.frame(seq: 3, status: .idle, partialText: "older"))
        viewModel.drainLatest()
        #expect(viewModel.status == .speaking)
        #expect(viewModel.partialText.isEmpty)
    }

    /// `pendingSpeechText` is deliberately NOT `@Published`: nothing renders it, and
    /// publishing it would fire `objectWillChange` on every volatile STT update —
    /// SwiftUI invalidations that do not exist today.
    @Test("pendingSpeechText is mirrored but not published")
    func pendingSpeechIsNotPublished() {
        let viewModel = ConversationViewModel(seed: Self.frame(seq: 0))
        var fires = 0
        let token = viewModel.objectWillChange.sink { _ in fires += 1 }
        viewModel.apply(
            Self.frame(seq: 1, pendingSpeechText: "unsent words"), via: .pump)
        #expect(viewModel.pendingSpeechText == "unsent words")
        #expect(fires == 0, "only the published set may invalidate a view")
        _ = token
    }
}
