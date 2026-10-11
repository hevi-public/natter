import Foundation

// MARK: - the client-side projection (§B.5, §B.7)
//
// PR 6.1. A pure reducer from sequenced `ServerMessage`s to the three things a
// client displays: the transcript, the asks parked on the user, and the
// conversation's own phase. §B.7's mapping table, as code.
// Rows: a user row per `exchangeAccepted`, an assistant row per content block
// (opened by the first non-empty `replyDelta`, sealed by `replyBlockDone`/
// `toolActivity`/`notice`/`turnState(.done)`), a notice row per
// `toolActivity`/`notice` — #103.
//
// Each row is stamped when it is appended: `createdAt` from the envelope that
// carried the message, and the user row's `origin` from `ExchangeAccepted`
// (natter#243, natter#245). Nothing the fold does to a row afterwards — a delta,
// a seal — touches either.
//
// It lives in NatterProtocol rather than NatterClient for two reasons, one of
// them a test:
//   - §B.5's snapshot-fallback property is `Projection(from: snapshot) ==
//     Projection(replaying: history)`, and that is a property of the PROTOCOL:
//     it says the two ways the server can bring a client up to date agree. A
//     server test has to be able to assert it, and NatterServerTests may not
//     import NatterClient (§1.2 forbids the edge in the product and the test
//     targets mirror it).
//   - nothing here is client-specific. It reads no clock, plays no sound, owns
//     no device. A spoke, a CLI `trace` subcommand or a future web client all
//     want the same fold.
//
// What it deliberately does NOT reproduce: `partialText`, `micOpen`, `bargeIn`,
// `speaking` — the device facts §1.3 keeps off the wire. Those stay client-local
// and `ClientViewState` composes them alongside this.

/// Everything a client can know about a conversation from the wire alone.
public struct Projection: Sendable {
    /// The part two independently-caught-up clients must agree on, and therefore
    /// the part the snapshot-fallback equivalence compares. Separate from the
    /// cursor and the fold's own bookkeeping on purpose: a client that arrived by
    /// snapshot and one that replayed every event hold the same CONTENT at
    /// different `Seq`s, and `Equatable` over the whole type would make that
    /// property unstatable.
    public struct State: Sendable, Equatable {
        public var transcript: [TranscriptEntry] = []
        /// Oldest first, as the server parks them.
        public var pendingApprovals: [ApprovalRequest] = []
        /// nil until the first `stateCore` arrives.
        public var stateCore: StateCore?

        public init() {}
    }

    /// What one folded message moved, so a client can keep O(1) change tokens
    /// without comparing transcripts (H7: the revision counters exist precisely
    /// because comparing or copying the transcript per delta is the cost to avoid).
    /// PR 6.3.
    public struct Change: OptionSet, Sendable, Equatable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        /// A row's text or completeness changed.
        public static let transcript = Change(rawValue: 1 << 0)
        /// Rows were added or removed (implies `.transcript`).
        public static let rows = Change(rawValue: 1 << 1)
        public static let approvals = Change(rawValue: 1 << 2)
        public static let stateCore = Change(rawValue: 1 << 3)
        /// A file edit was added to `fileEdits`.
        public static let fileEdits = Change(rawValue: 1 << 4)
        /// A new `displayRequest` arrived.
        public static let displayRequest = Change(rawValue: 1 << 5)
    }

    public private(set) var state = State()
    /// The highest `Seq` folded in; nil before the first sequenced envelope.
    public private(set) var cursor: Seq?
    /// One identity per transcript row, minted here and deliberately NOT on the
    /// wire (PR 6.3).
    ///
    /// `TranscriptEntry` carries no id because the server's transcript rows are
    /// keyed by a bare `UUID` that means nothing to anyone else (see that type),
    /// and two clients caught up by different routes must still compare equal —
    /// which they could not if identity travelled. But a VIEW diffs by identity:
    /// today's `ChatTurn.id` is what the app's list, its store record and its
    /// `Equatable` comparison are built on, so a client that re-identified its rows
    /// on every frame would rewrite the stored conversation on every frame. So the
    /// fold mints one id per row and keeps it for the row's life: append gives a
    /// new one, a withdrawal takes exactly the ids of the rows it removed, and a
    /// snapshot whose transcript is the one we already hold keeps the ids we gave
    /// it (which is the restore case — the snapshot is those very rows coming back).
    public private(set) var rowIDs: [UUID] = []
    /// Every file change the agent asked for, oldest first, one per call id —
    /// what the Changes window lists (ADR 0017).
    ///
    /// Outside `State` on purpose: `ConversationSnapshot` does not carry them,
    /// so a client that caught up by snapshot has none of the edits made before
    /// it subscribed, and putting them in `State` would make the
    /// snapshot-fallback equivalence false. They are a display convenience
    /// folded from `toolActivity`, not part of what two clients must agree on.
    public private(set) var fileEdits: [FileEdit] = []
    /// The latest thing the agent asked to have shown (ADR 0018, natter#202
    /// phase B), or nil before the first one. Outside `State` for the same
    /// reason as `fileEdits`: not part of `ConversationSnapshot`, so a
    /// client that caught up by snapshot has none of it, and it is a
    /// display convenience, not something two clients must agree on. Unlike
    /// `fileEdits` this is the LATEST request only, not a history — nothing
    /// today needs a list of every panel ever shown, and `ClientProjection`
    /// carries the revision counter that tells a view a new one arrived.
    public private(set) var displayRequest: DisplayRequest?

    /// The exchange in flight, as indices (the wire carries no row id — see
    /// `TranscriptEntry`): its user row, every assistant row its reply has opened
    /// (one per content block since #103, oldest first), and the one deltas land
    /// in — nil before the first text and between blocks. Rows are append-only
    /// until the exchange is withdrawn, which is the only thing that removes any.
    /// `userIndex`/`replyIndices` are cleared when the exchange ends (`.done`):
    /// the reducer emits `exchangeWithdrawn` only for a live exchange.
    private var userIndex: Int?
    private var replyIndices: [Int] = []
    private var openIndex: Int?

    public init() {}

    /// Catch up wholesale (§B.5: "clients apply a snapshot by replacing state
    /// wholesale"), then re-derive the exchange in flight from the rows alone —
    /// the snapshot carries no bookkeeping, and needs none (#103).
    ///
    /// The open row: a trailing assistant row that is not complete, in every
    /// phase. The exchange indices (`userIndex`: the last user row;
    /// `replyIndices`: every assistant row after it): only in `.working` and
    /// `.awaitingApproval`, the two phases an `exchangeWithdrawn` can follow.
    /// Without this, the deltas after a mid-reply snapshot would open a second row
    /// beside the server's partial one, and a withdrawal would remove nothing.
    public init(from snapshot: ConversationSnapshot) {
        state.transcript = snapshot.transcript
        state.pendingApprovals = snapshot.pendingApprovals
        state.stateCore = snapshot.stateCore
        cursor = snapshot.seq
        rowIDs = snapshot.transcript.map { _ in UUID() }

        // A snapshot says which row is open by construction: since #103 every
        // non-assistant append seals first, so an open assistant row is always the
        // LAST row. Adopt it — in EVERY phase, because a `.failed` snapshot (the
        // harness died mid-reply) still holds a row the stop's `.done(.interrupted)`
        // must seal — so the deltas that follow a mid-reply snapshot continue that
        // row rather than opening a second one beside the server's. The exchange
        // indices are derived only in the two phases a withdrawal can follow. (The
        // in-process app never subscribes mid-reply; a reconnecting remote client
        // would. A restored chat can never reach here with an open row:
        // `VoiceSession.normalizeRestored` completes every restored row first.)
        if let last = state.transcript.indices.last,
           state.transcript[last].role == .assistant, !state.transcript[last].isComplete {
            openIndex = last
        }
        let phase = snapshot.stateCore.phase
        if phase == .working || phase == .awaitingApproval,
           let user = state.transcript.lastIndex(where: { $0.role == .user }) {
            userIndex = user
            replyIndices = state.transcript.indices.filter {
                $0 > user && state.transcript[$0].role == .assistant
            }
        }
    }

    /// Seeds the fold with rows a client already holds and the identities it
    /// already gave them (PR 6.3).
    ///
    /// The app restores a conversation from disk and hands those rows to both
    /// halves: the server seeds its `TranscriptLog` with them, and the client shows
    /// them before it has subscribed to anything. The `snapshot` that arrives at
    /// subscribe time is therefore those same rows coming back — so seeding here
    /// lets `apply` recognise them and keep the ids, instead of re-identifying the
    /// whole transcript and making the app rewrite its stored record.
    public init(restored entries: [TranscriptEntry], rowIDs: [UUID]) {
        precondition(entries.count == rowIDs.count, "one id per restored row")
        state.transcript = entries
        self.rowIDs = rowIDs
    }

    /// Folds one envelope in, advancing the cursor. An envelope at or before the
    /// cursor is dropped: replay overlapping what a snapshot already carried is
    /// normal (§B.5), and applying it twice would duplicate a transcript row.
    @discardableResult
    public mutating func apply(_ envelope: ServerEnvelope) -> Change {
        if let seq = envelope.seq {
            if let cursor, seq <= cursor { return [] }
            cursor = seq
        }
        return apply(envelope.body, at: envelope.at)
    }

    /// `at` is when the server stamped the message — the envelope's `at` — and is
    /// the `createdAt` of any row this message appends (natter#245). The server
    /// appends every row with the same `now` it broadcasts the row's message
    /// with, so the two copies of a row are stamped by one reading. A message
    /// applied without its envelope has no time to give, and its rows have none.
    @discardableResult
    public mutating func apply(_ message: ServerMessage, at: Date? = nil) -> Change {
        switch message {
        case .snapshot(let snapshot):
            // A snapshot of the rows we already hold is the restore case (see
            // `init(restored:rowIDs:)`) and keeps their identities; anything else
            // replaces state wholesale, ids included.
            let same = snapshot.transcript == state.transcript
            let kept = rowIDs
            var change: Change = []
            if !same {
                change.insert(.transcript)
                if snapshot.transcript.count != state.transcript.count { change.insert(.rows) }
            }
            if snapshot.pendingApprovals != state.pendingApprovals { change.insert(.approvals) }
            if snapshot.stateCore != state.stateCore { change.insert(.stateCore) }
            self = Projection(from: snapshot)
            if same { rowIDs = kept }
            return change

        case .exchangeAccepted(let accepted):
            // Mirrors the reducer's `send`: seal whatever was open (a no-op on every
            // reachable path), then the user row; the reply bookkeeping starts empty.
            var change = seal()
            replyIndices = []
            appendRow(TranscriptEntry(
                role: .user, text: accepted.input, isComplete: true,
                origin: accepted.origin, createdAt: at))
            userIndex = state.transcript.count - 1
            change.formUnion([.transcript, .rows])
            return change

        case .turnState(let change):
            switch change.state {
            case .streaming:
                // A phase, not a row: since #103 assistant rows open on the first
                // non-empty `replyDelta` (the server opens them on text and nowhere
                // else), and `.streaming` is also re-emitted after an approval is
                // answered, where opening a row would invent one the server lacks.
                return []
            case .done:
                // The exchange is over: seal, and forget its rows the way the server
                // forgets `replyTurnIDs`. No `exchangeWithdrawn` can follow a `.done`
                // (the reducer emits it only for a live exchange), so a synthetic one
                // removes nothing. The server's `currentUserTurnID` surviving turnDone
                // is a pre-existing divergence with no wire form; it is not mirrored.
                let sealed = seal()
                userIndex = nil
                replyIndices = []
                return sealed
            case .queued, .sent, .awaitingApproval:
                return []
            }

        case .replyDelta(let delta):
            guard !delta.text.isEmpty else { return [] }   // same predicate as the server
            if let index = openIndex {
                state.transcript[index].text += delta.text
                return [.transcript]
            }
            appendRow(TranscriptEntry(
                role: .assistant, text: delta.text, isComplete: false, createdAt: at))
            let index = state.transcript.count - 1
            openIndex = index
            replyIndices.append(index)
            return [.transcript, .rows]

        case .replyBlockDone:
            // The seal (#103): the server marks its open row complete at this exact
            // point, inside its epoch guard, and emits this only then.
            return seal()

        case .toolActivity(let activity):
            var change = seal()
            appendRow(TranscriptEntry(
                role: .notice, text: activity.transcriptText, isComplete: true, createdAt: at))
            change.formUnion([.transcript, .rows])
            if let edit = activity.fileEdit, !fileEdits.contains(where: { $0.id == edit.id }) {
                fileEdits.append(edit)
                change.insert(.fileEdits)
            }
            return change

        case .notice(let notice):
            var change = seal()
            appendRow(TranscriptEntry(
                role: .notice, text: notice.text, isComplete: true, createdAt: at))
            change.formUnion([.transcript, .rows])
            return change

        case .exchangeWithdrawn:
            // The user row and EVERY reply bubble come out (no reply audio was heard,
            // so the merged re-send replaces them wholesale); highest index first so
            // the lower ones are still where they were, each id leaving with its row,
            // so a notice BETWEEN bubbles keeps the identity it had.
            let removing = ([userIndex].compactMap { $0 } + replyIndices).sorted(by: >)
            for index in removing {
                state.transcript.remove(at: index)
                rowIDs.remove(at: index)
            }
            userIndex = nil
            replyIndices = []
            openIndex = nil
            return removing.isEmpty ? [] : [.transcript, .rows]

        case .approvalRequested(let request):
            guard !state.pendingApprovals.contains(where: { $0.id == request.id }) else { return [] }
            state.pendingApprovals.append(request)
            return [.approvals]

        case .approvalPhrased:
            // The narrated upgrade changes what is SPOKEN, not what is displayed,
            // and `ApprovalRequest.spokenAnnouncement` is the deterministic line a
            // client that has started speaking must keep (ADR 0010 §1). Whoever
            // owns the speech tracks the upgrade; the projection does not rewrite
            // the request it already published.
            return []

        case .approvalCancelled(let id, _):
            return removeApproval { $0.id == id }

        case .approvalResolved(let resolved):
            return removeApproval { $0.id == resolved.id }

        case .stateCore(let core):
            guard state.stateCore != core else { return [] }
            state.stateCore = core
            return [.stateCore]

        case .conversationFailed:
            // The phase change arrives as its own `stateCore(phase: .failed)`;
            // this message carries the reason, which is a notice's job to show.
            return []

        case .ack, .leaseGranted, .leaseRevoked, .leaseHolderChanged:
            // Session-scoped: about this device, not about the conversation.
            return []

        case .display(let panel, let command):
            // ADR 0018, natter#202 phase B: SessionServer.showDisplay is the
            // one producer. Replaces whatever was showing — this is "what to
            // show NOW", not a log of every panel ever shown — and appends
            // no transcript row: a future renderer (the Changes window
            // today) is a client responsibility, not something the
            // transcript records.
            displayRequest = DisplayRequest(panel: panel, command: command)
            return [.displayRequest]
        }
    }

    /// The single place a row and its identity are appended together.
    private mutating func appendRow(_ entry: TranscriptEntry) {
        state.transcript.append(entry)
        rowIDs.append(UUID())
    }

    private mutating func removeApproval(
        where matches: (ApprovalRequest) -> Bool
    ) -> Change {
        let before = state.pendingApprovals.count
        state.pendingApprovals.removeAll(where: matches)
        return state.pendingApprovals.count == before ? [] : [.approvals]
    }

    /// The seal (#103): the open assistant row, if any, is complete and no longer
    /// the row deltas land in. Idempotent, like `TranscriptLog.markComplete`: a
    /// second completion must not report a change, or the client would publish a
    /// frame for nothing.
    private mutating func seal() -> Change {
        guard let index = openIndex else { return [] }
        openIndex = nil
        guard !state.transcript[index].isComplete else { return [] }
        state.transcript[index].isComplete = true
        return [.transcript]
    }
}
