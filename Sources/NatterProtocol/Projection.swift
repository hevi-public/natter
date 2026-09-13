import Foundation

// MARK: - the client-side projection (§B.5, §B.7)
//
// PR 6.1. A pure reducer from sequenced `ServerMessage`s to the three things a
// client displays: the transcript, the asks parked on the user, and the
// conversation's own phase. §B.7's mapping table, as code.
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

    public private(set) var state = State()
    /// The highest `Seq` folded in; nil before the first sequenced envelope.
    public private(set) var cursor: Seq?

    /// Where the exchange in flight keeps its two transcript rows. Indices and
    /// not ids because the wire carries no transcript row id — `TranscriptEntry`'s
    /// doc says why — and the rows are append-only until the exchange is
    /// withdrawn, which is the only thing that removes any.
    private var userIndex: Int?
    private var assistantIndex: Int?
    private var exchange: ExchangeID?

    public init() {}

    /// Catch up wholesale (§B.5: "clients apply a snapshot by replacing state
    /// wholesale"). The exchange in flight is not re-derived: a snapshot says
    /// nothing about which transcript row the next delta appends to, so the first
    /// `turnState(.streaming)` after it opens a fresh row — which is also what a
    /// client that reconnects mid-reply wants, the partial row being already in
    /// the snapshot's transcript.
    public init(from snapshot: ConversationSnapshot) {
        state.transcript = snapshot.transcript
        state.pendingApprovals = snapshot.pendingApprovals
        state.stateCore = snapshot.stateCore
        cursor = snapshot.seq
    }

    /// Folds one envelope in, advancing the cursor. An envelope at or before the
    /// cursor is dropped: replay overlapping what a snapshot already carried is
    /// normal (§B.5), and applying it twice would duplicate a transcript row.
    public mutating func apply(_ envelope: ServerEnvelope) {
        if let seq = envelope.seq {
            if let cursor, seq <= cursor { return }
            cursor = seq
        }
        apply(envelope.body)
    }

    public mutating func apply(_ message: ServerMessage) {
        switch message {
        case .snapshot(let snapshot):
            self = Projection(from: snapshot)

        case .exchangeAccepted(let accepted):
            exchange = accepted.exchangeID
            assistantIndex = nil
            state.transcript.append(
                TranscriptEntry(role: .user, text: accepted.input, isComplete: true))
            userIndex = state.transcript.count - 1

        case .turnState(let change):
            switch change.state {
            case .streaming:
                // `sent → streaming` is emitted by the server exactly where it
                // opens the assistant row (first delta or first tool use), and
                // again when the last parked ask is answered — the guard is the
                // wire's form of `turnsAppended`.
                guard assistantIndex == nil else { return }
                state.transcript.append(
                    TranscriptEntry(role: .assistant, text: "", isComplete: false))
                assistantIndex = state.transcript.count - 1
            case .done:
                markAssistantComplete()
            case .queued, .sent, .awaitingApproval:
                break
            }

        case .replyDelta(let delta):
            guard let index = assistantIndex, !delta.text.isEmpty else { return }
            state.transcript[index].text += delta.text

        case .replyBlockDone:
            break

        case .toolActivity(let activity):
            state.transcript.append(
                TranscriptEntry(role: .notice, text: "[\(activity.toolName)…]", isComplete: true))

        case .notice(let notice):
            state.transcript.append(
                TranscriptEntry(role: .notice, text: notice.text, isComplete: true))

        case .exchangeWithdrawn:
            // Both rows come out: no reply audio was heard, so the merged re-send
            // replaces the pair wholesale. Highest index first, so the lower one
            // is still where it was.
            for index in [userIndex, assistantIndex].compactMap({ $0 }).sorted(by: >) {
                state.transcript.remove(at: index)
            }
            userIndex = nil
            assistantIndex = nil
            exchange = nil

        case .approvalRequested(let request):
            guard !state.pendingApprovals.contains(where: { $0.id == request.id }) else { return }
            state.pendingApprovals.append(request)

        case .approvalPhrased:
            // The narrated upgrade changes what is SPOKEN, not what is displayed,
            // and `ApprovalRequest.spokenAnnouncement` is the deterministic line a
            // client that has started speaking must keep (ADR 0010 §1). Whoever
            // owns the speech tracks the upgrade; the projection does not rewrite
            // the request it already published.
            break

        case .approvalCancelled(let id, _):
            state.pendingApprovals.removeAll { $0.id == id }

        case .approvalResolved(let resolved):
            state.pendingApprovals.removeAll { $0.id == resolved.id }

        case .stateCore(let core):
            state.stateCore = core

        case .conversationFailed:
            // The phase change arrives as its own `stateCore(phase: .failed)`;
            // this message carries the reason, which is a notice's job to show.
            break

        case .ack, .leaseGranted, .leaseRevoked, .leaseHolderChanged:
            // Session-scoped: about this device, not about the conversation.
            break
        }
    }

    private mutating func markAssistantComplete() {
        guard let index = assistantIndex else { return }
        state.transcript[index].isComplete = true
        assistantIndex = nil
    }
}
