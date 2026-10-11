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
            harnessFactory: { _ in harness },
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

    func utterance(
        _ text: String, exchangeID: ExchangeID = ExchangeID(), source: Utterance.Source = .typed
    ) -> ClientMessage {
        .utterance(Utterance(
            conversationID: Self.conversationID, exchangeID: exchangeID, text: text,
            source: source, capturedAt: Self.t0))
    }

    /// Nothing is speaking and the epoch is 0 — the in-process facts for a test
    /// that is not about playback. (`SpeechFacts` is the transitional parameter
    /// §1.3 keeps off the wire; see `SessionServer.receive`.)
    var quiet: SpeechFacts { SpeechFacts(epoch: 0, speaking: false) }

    /// Attaches a `.direct` subscriber (the only sink `SessionServer` has since
    /// 2026-09-17 — the `.stream` sink and its `AsyncStream`-returning overload
    /// were removed as unreachable, owner review of PR #130, natter#TBD) and
    /// hands back its id plus the collector every envelope it is given lands in.
    /// Delivery is synchronous and in order, so by the time a caller has run
    /// whatever it wants observed, `collector.envelopes` already holds
    /// everything — nothing to await.
    func subscribeDirect(
        cursor: Seq?, from client: ClientID = ServerFixture.mac, at now: Date = ServerFixture.t0
    ) -> (id: SessionServer.SubscriberID, collector: EnvelopeCollector) {
        let collector = EnvelopeCollector()
        let id = server.subscribe(
            Subscribe(conversationID: Self.conversationID, cursor: cursor), from: client, now: now,
            deliver: { collector.append($0) })
        return (id, collector)
    }
}

/// Collects every envelope a `.direct` subscription delivers, in order.
///
/// `.direct` hands each envelope over synchronously and on the caller's own
/// executor (ADR 0003), but `SessionServer.subscribe`'s `deliver` parameter is
/// still typed `@Sendable` to match what a future socket-fed sink will need, so
/// the array this appends to lives behind a lock — the same reason every other
/// state a `@Sendable` closure reaches into in this package does.
final class EnvelopeCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var envelopes: [ServerEnvelope] = []

    func append(_ envelope: ServerEnvelope) {
        lock.lock()
        defer { lock.unlock() }
        envelopes.append(envelope)
    }

    var collected: [ServerEnvelope] {
        lock.lock()
        defer { lock.unlock() }
        return envelopes
    }
}
