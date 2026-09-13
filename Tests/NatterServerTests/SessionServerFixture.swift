import Foundation
import NatterAgent
import NatterApprovals
import NatterConversation
import NatterProtocol
import NatterServer
import NatterTestSupport

/// One assembled server plus the handles the tests drive it by.
///
/// Held as a struct and built per test: `SessionServer` is a class on its
/// caller's executor (ADR 0003), so a test owns one outright for the length of
/// one function and nothing is shared.
struct ServerFixture {
    static let t0 = Date(timeIntervalSince1970: 1_000_000)
    static let conversationID = ConversationID(
        rawValue: UUID(uuidString: "c0000000-0000-4000-8000-000000000001")!)
    static let mac = ClientID(rawValue: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!)
    static let phone = ClientID(rawValue: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!)

    let server: SessionServer
    let harness: ScriptedHarness

    /// `replies` answers each `send`; the default produces nothing, so a test that
    /// only cares about the client→server direction sees no agent events at all.
    init(
        replyCapacity: Int = ReplayBuffer.defaultCapacity,
        alwaysAllowed: Set<String> = [],
        replies: @escaping @Sendable (String, Int) -> [HarnessEvent] = { _, _ in [] }
    ) {
        let harness = ScriptedHarness(reply: replies)
        self.harness = harness
        server = SessionServer(
            conversation: ConversationState(
                id: Self.conversationID, alwaysAllowedTools: alwaysAllowed),
            harnessFactory: { harness },
            options: SessionServer.Options(replayCapacity: replyCapacity))
    }

    /// Claims the audio lease for `client`, as the in-process client does at start.
    func claimAudio(_ client: ClientID = ServerFixture.mac, at now: Date = ServerFixture.t0) {
        server.claim(
            LeaseClaim(role: .audio, ttl: 3600), from: client, name: "test client", now: now)
    }

    func envelope(
        _ body: ClientMessage, from client: ClientID = ServerFixture.mac,
        messageID: MessageID = MessageID(), at now: Date = ServerFixture.t0
    ) -> ClientEnvelope {
        ClientEnvelope(messageID: messageID, clientID: client, sentAt: now, body: body)
    }

    func utterance(_ text: String, exchangeID: ExchangeID = ExchangeID()) -> ClientMessage {
        .utterance(Utterance(
            conversationID: Self.conversationID, exchangeID: exchangeID, text: text,
            source: .typed, capturedAt: Self.t0))
    }

    /// Nothing is speaking and the epoch is 0 — the in-process facts for a test
    /// that is not about playback. (`SpeechFacts` is the transitional parameter
    /// §1.3 keeps off the wire; see `SessionServer.receive`.)
    var quiet: SpeechFacts { SpeechFacts(epoch: 0, speaking: false) }

    /// Everything the server put in a subscription's stream, in order.
    ///
    /// It unsubscribes FIRST and then iterates: the server finishes the
    /// continuation on unsubscribe, so the `for await` ends on its own once the
    /// buffer is drained. A count-based `break` would hang the test suite the first
    /// time the server emitted one envelope fewer than the test expected, and a
    /// test that can hang is worse than one that fails.
    func collect(_ subscription: SessionServer.Subscription) async -> [ServerEnvelope] {
        server.unsubscribe(subscription.id)
        var collected: [ServerEnvelope] = []
        for await envelope in subscription.envelopes { collected.append(envelope) }
        return collected
    }
}
