import Foundation
import NatterClient
import NatterProtocol
import Testing

/// `InProcessLink` — ADR 0003's reason for shipping it first: "two `AsyncStream`s
/// through the JSON codec, so a type that is not wire-safe fails here, today, not
/// when the socket transport arrives". So the test that matters is that EVERY
/// message case survives the round trip, not that one does.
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
            phase: .started)),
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
    ]

    static let clientMessages: [ClientMessage] = [
        .utterance(Utterance(
            conversationID: conversationID, exchangeID: exchangeID, text: "what time is it",
            source: .voice(segments: ["what time", "is it"]), capturedAt: t0)),
        .interrupt(Interrupt(
            conversationID: conversationID, reason: .continuation(reclaim: exchangeID))),
        .approvalDecision(ApprovalDecision(
            conversationID: conversationID, approvalID: approvalID, decision: .deny,
            via: .voice, heardAt: t0, capturedWhileSpeaking: false)),
        .subscribe(Subscribe(conversationID: conversationID, cursor: Seq(rawValue: 7))),
        .unsubscribe(conversationID),
        .leaseClaim(LeaseClaim(role: .audio, ttl: 15, takeover: true)),
        .leaseRenew(leaseToken),
        .leaseRelease(leaseToken),
    ]

    @Test("every ServerMessage survives the link's codec, in order")
    func serverToClient() async throws {
        let link = InProcessLink.pair()
        let sent = Self.serverMessages.enumerated().map { index, message in
            ServerEnvelope(
                seq: Seq(rawValue: UInt64(index + 1)), conversationID: Self.conversationID,
                at: Self.t0, body: message)
        }
        for envelope in sent { try await link.server.send(envelope) }
        await link.server.close()
        var received: [ServerEnvelope] = []
        for await envelope in link.client.inbound { received.append(envelope) }
        #expect(received == sent, "the codec, not just the stream, has to be lossless")
    }

    @Test("every ClientMessage survives the link's codec, in order")
    func clientToServer() async throws {
        let link = InProcessLink.pair()
        let sent = Self.clientMessages.map { message in
            ClientEnvelope(clientID: Self.clientID, sentAt: Self.t0, body: message)
        }
        for envelope in sent { try await link.client.send(envelope) }
        await link.client.close()
        var received: [ClientEnvelope] = []
        for await envelope in link.server.inbound { received.append(envelope) }
        #expect(received == sent)
    }

    /// The synchronous send is what keeps `ChatEngine.handle` free of `await`
    /// (hazard G2) while the envelope still goes through JSON. It must be the same
    /// round trip as the `async` one, or the in-process path would be testing
    /// something the socket path will not do.
    @Test("sendNow round-trips exactly as send does")
    func synchronousSendIsTheSameRoundTrip() async throws {
        let link = InProcessLink.pair()
        let envelope = ServerEnvelope(
            seq: Seq(rawValue: 1), conversationID: Self.conversationID, at: Self.t0,
            body: .replyDelta(ReplyDelta(
                exchangeID: Self.exchangeID, blockIndex: 0, text: "sub-second 𝄞 ünïcode")))
        try link.server.sendNow(envelope)
        await link.server.close()
        var received: [ServerEnvelope] = []
        for await received1 in link.client.inbound { received.append(received1) }
        #expect(received == [envelope])
    }

    /// A `Date` that is not a round number is the thing a lossy date strategy would
    /// quietly break, and the approval timestamps are exactly that.
    @Test("a sub-second timestamp survives the codec")
    func datesAreLossless() async throws {
        let link = InProcessLink.pair()
        let odd = Date(timeIntervalSince1970: 1_725_000_000.123_456)
        let envelope = ClientEnvelope(
            clientID: Self.clientID, sentAt: odd,
            body: .approvalDecision(ApprovalDecision(
                conversationID: Self.conversationID, approvalID: Self.approvalID,
                decision: .allowOnce, via: .voice, heardAt: odd,
                capturedWhileSpeaking: false)))
        try link.client.sendNow(envelope)
        await link.client.close()
        var received: [ClientEnvelope] = []
        for await one in link.server.inbound { received.append(one) }
        #expect(received.first?.sentAt == odd)
        #expect(received == [envelope])
    }

    @Test("the listener hands the server end of each connection over")
    func listenerAccepts() async throws {
        let listener = InProcessListener()
        let first = InProcessLink.connect(to: listener)
        let second = InProcessLink.connect(to: listener)
        listener.close()
        var connections: [any ServerConnection] = []
        for await connection in listener.connections { connections.append(connection) }
        #expect(connections.count == 2)
        #expect(Set(connections.map(\.id)).count == 2, "each connection has its own id")
        await first.close()
        await second.close()
    }

    @Test("the client reports `connected` as soon as the pair exists")
    func stateStream() async throws {
        let link = InProcessLink.pair()
        await link.client.close()
        var states: [ConnectionState] = []
        for await state in link.client.state { states.append(state) }
        #expect(states == [.connected, .disconnected(reason: "closed by the client")])
    }
}
