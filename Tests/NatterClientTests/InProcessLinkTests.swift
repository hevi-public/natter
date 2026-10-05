import Foundation
import NatterClient
import NatterProtocol
import Testing

/// `InProcessLink` — ADR 0003's reason for shipping it first: "two `AsyncStream`s
/// through the JSON codec, so a type that is not wire-safe fails here, today, not
/// when the socket transport arrives". So the test that matters is that EVERY
/// message case survives the round trip, not that one does.
///
/// Retargeted at `SynchronousInProcessLink` 2026-09-17 (owner review of PR #130,
/// natter#TBD): the async `InProcessLink.pair()`/`.connect(to:)` family these
/// tests drove was removed as unreachable — `SynchronousInProcessLink` (PR 6.3)
/// is what actually runs. The four tests that only exercised the async family's
/// own shape (`sendNow`, the sub-second-date round trip through it,
/// `InProcessListener`, `ConnectionState`) went with it; the codec-losslessness
/// property they were guarding is still covered here, through the link that is
/// live.
struct InProcessLinkTests {
    static let t0 = Date(timeIntervalSince1970: 1_000_000)
    static let conversationID = ConversationID(
        rawValue: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!)
    static let exchangeID = ExchangeID(
        rawValue: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!)
    static let clientID = ClientID(
        rawValue: UUID(uuidString: "33333333-3333-4333-8333-333333333333")!)
    static let approvalID = ApprovalID(rawValue: "req-1")
    static let leaseToken = LeaseToken(
        rawValue: UUID(uuidString: "55555555-5555-4555-8555-555555555555")!)
    static let holder = LeaseHolder(clientID: clientID, displayName: "iPhone", since: t0)

    /// One sample per `ServerMessage` case. Kept exhaustive by `ServerMessage`'s own
    /// switch in `NatterProtocolTests`, which fails to compile when a case has no
    /// fixture; this list is the transport's half of the same obligation.
    static let serverMessages: [ServerMessage] = [
        .exchangeAccepted(ExchangeAccepted(
            exchangeID: exchangeID, input: "what time is it", queuePosition: 0, acceptedAt: t0)),
        .exchangeWithdrawn(exchangeID, reason: .continuation),
        .turnState(TurnStateChange(exchangeID: exchangeID, state: .done(.interrupted), at: t0)),
        .replyDelta(ReplyDelta(exchangeID: exchangeID, blockIndex: 0, text: "It is late.")),
        .replyBlockDone(exchangeID, blockIndex: 1),
        .toolActivity(ToolActivity(
            exchangeID: exchangeID, toolName: "Bash", friendlyName: "a shell command",
            summary: "run ls Sources", phase: .started)),
        .approvalRequested(ApprovalRequest(
            id: approvalID, conversationID: conversationID, exchangeID: exchangeID,
            toolName: "Bash", friendlyName: "a shell command", summary: "ls",
            rawArgument: "ls", rawArgumentIsStructured: false,
            spokenAnnouncement: "The agent wants to run ls. Allow it?", askedAt: t0)),
        .approvalPhrased(approvalID, spokenAnnouncement: "…list the folder. Allow it?"),
        .approvalCancelled(approvalID, reason: "the agent withdrew the request"),
        .approvalResolved(ApprovalResolved(
            id: approvalID, decision: .allowAlways, via: .voice, byClient: clientID, at: t0)),
        .notice(Notice(exchangeID: exchangeID, kind: .error, text: "claude error: (aborted)")),
        .stateCore(StateCore(
            phase: .awaitingApproval, queueDepth: 1, pendingApprovals: 2,
            harness: HarnessInfo(sessionID: "s-1", resolvedModel: "m-1"))),
        .conversationFailed(reason: .harnessDied("exit 1")),
        .ack(Ack(messageID: MessageID(), result: .rejected(Notice(
            exchangeID: nil, kind: .warning, text: "not the audio holder")))),
        .snapshot(ConversationSnapshot(
            conversationID: conversationID, seq: Seq(rawValue: 7),
            transcript: [TranscriptEntry(role: .user, text: "hello", isComplete: true)],
            pendingApprovals: [],
            stateCore: StateCore(
                phase: .idle, queueDepth: 0, pendingApprovals: 0, harness: nil),
            at: t0)),
        .leaseGranted(LeaseGrant(
            role: .audio, token: leaseToken, holder: clientID, grantedAt: t0,
            expiresAt: t0.addingTimeInterval(15), renewEvery: 5)),
        .leaseRevoked(role: .audio, reason: .takenOver(by: holder)),
        .leaseHolderChanged(role: .audio, holder: nil),
        // natter#202 phase A: no producer builds this yet.
        .display(PanelID(rawValue: "p1"), .showDiff(path: nil)),
    ]

    /// One sample per `ClientMessage` case actually sent — `subscribe`,
    /// `unsubscribe`, `leaseClaim`, `leaseRenew` and `leaseRelease` were removed
    /// (see `ConversationMessagesCodableTests`'s `ClientKind`).
    static let clientMessages: [ClientMessage] = [
        .utterance(Utterance(
            conversationID: conversationID, exchangeID: exchangeID, text: "what time is it",
            source: .voice(segments: ["what time", "is it"]), capturedAt: t0)),
        .interrupt(Interrupt(
            conversationID: conversationID, reason: .continuation(reclaim: exchangeID))),
        .approvalDecision(ApprovalDecision(
            conversationID: conversationID, approvalID: approvalID, decision: .deny,
            via: .voice, heardAt: t0, capturedWhileSpeaking: false)),
    ]

    @Test("every ServerMessage survives the link's codec, in order")
    func serverToClient() throws {
        let link = InProcessLink.synchronous()
        let sent = Self.serverMessages.enumerated().map { index, message in
            ServerEnvelope(
                seq: Seq(rawValue: UInt64(index + 1)), conversationID: Self.conversationID,
                at: Self.t0, body: message)
        }
        for envelope in sent { try link.deliverToClient(envelope) }
        #expect(link.takeToClient() == sent, "the codec, not just the queue, has to be lossless")
    }

    @Test("every ClientMessage survives the link's codec, in order")
    func clientToServer() throws {
        let link = InProcessLink.synchronous()
        let sent = Self.clientMessages.map { message in
            ClientEnvelope(clientID: Self.clientID, sentAt: Self.t0, body: message)
        }
        for envelope in sent { try link.deliverToServer(envelope) }
        #expect(link.takeToServer() == sent)
    }
}
