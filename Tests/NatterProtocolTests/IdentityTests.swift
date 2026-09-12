import Foundation
import NatterProtocol
import Testing

/// Codable/Hashable round trips for every identity newtype added in PR 2.1
/// (plan §1.3, target-architecture §B.1). Nothing in the product constructs
/// these yet — this only pins the shape so a later phase can rely on it.
struct IdentityNewtypeTests {
    @Test("ConversationID round-trips through JSON and is Hashable")
    func conversationID() throws {
        let id = ConversationID(rawValue: UUID())
        let data = try JSONEncoder().encode(id)
        #expect(try JSONDecoder().decode(ConversationID.self, from: data) == id)
        #expect(Set([id, id]).count == 1)
    }

    @Test("ExchangeID round-trips through JSON and is Hashable")
    func exchangeID() throws {
        let id = ExchangeID(rawValue: UUID())
        let data = try JSONEncoder().encode(id)
        #expect(try JSONDecoder().decode(ExchangeID.self, from: data) == id)
        #expect(Set([id, id]).count == 1)
    }

    @Test("ExchangeID defaults to a fresh UUID, so two default instances differ")
    func exchangeIDDefaultsDiffer() {
        #expect(ExchangeID() != ExchangeID())
    }

    @Test("ClientID round-trips through JSON and is Hashable")
    func clientID() throws {
        let id = ClientID(rawValue: UUID())
        let data = try JSONEncoder().encode(id)
        #expect(try JSONDecoder().decode(ClientID.self, from: data) == id)
        #expect(Set([id, id]).count == 1)
    }

    @Test("MessageID round-trips through JSON and is Hashable")
    func messageID() throws {
        let id = MessageID(rawValue: UUID())
        let data = try JSONEncoder().encode(id)
        #expect(try JSONDecoder().decode(MessageID.self, from: data) == id)
        #expect(Set([id, id]).count == 1)
    }

    @Test("ApprovalID wraps a String (the harness's own request id) and round-trips")
    func approvalID() throws {
        let id = ApprovalID(rawValue: "req-42")
        let data = try JSONEncoder().encode(id)
        let decoded = try JSONDecoder().decode(ApprovalID.self, from: data)
        #expect(decoded == id)
        #expect(decoded.rawValue == "req-42")
    }

    @Test("ArtifactID round-trips through JSON and is Hashable")
    func artifactID() throws {
        let id = ArtifactID(rawValue: UUID())
        let data = try JSONEncoder().encode(id)
        #expect(try JSONDecoder().decode(ArtifactID.self, from: data) == id)
        #expect(Set([id, id]).count == 1)
    }

    @Test("LeaseToken round-trips through JSON and is Hashable")
    func leaseToken() throws {
        let token = LeaseToken(rawValue: UUID())
        let data = try JSONEncoder().encode(token)
        #expect(try JSONDecoder().decode(LeaseToken.self, from: data) == token)
        #expect(Set([token, token]).count == 1)
    }
}

struct SeqOrderingTests {
    @Test("Seq orders by its raw value")
    func seqOrders() {
        #expect(Seq(rawValue: 1) < Seq(rawValue: 2))
        #expect(!(Seq(rawValue: 2) < Seq(rawValue: 2)))
        let sorted = [Seq(rawValue: 3), Seq(rawValue: 1), Seq(rawValue: 2)].sorted()
        #expect(sorted.map(\.rawValue) == [1, 2, 3])
    }

    @Test("Seq round-trips through JSON")
    func seqRoundTrips() throws {
        let seq = Seq(rawValue: 42)
        let data = try JSONEncoder().encode(seq)
        #expect(try JSONDecoder().decode(Seq.self, from: data) == seq)
    }

    @Test("SessionSeq orders by its raw value, independently of Seq")
    func sessionSeqOrders() {
        #expect(SessionSeq(rawValue: 1) < SessionSeq(rawValue: 2))
        #expect(!(SessionSeq(rawValue: 2) < SessionSeq(rawValue: 2)))
        let sorted = [SessionSeq(rawValue: 3), SessionSeq(rawValue: 1), SessionSeq(rawValue: 2)].sorted()
        #expect(sorted.map(\.rawValue) == [1, 2, 3])
    }

    @Test("SessionSeq round-trips through JSON")
    func sessionSeqRoundTrips() throws {
        let seq = SessionSeq(rawValue: 7)
        let data = try JSONEncoder().encode(seq)
        #expect(try JSONDecoder().decode(SessionSeq.self, from: data) == seq)
    }
}

struct ArtifactPlaceholderTests {
    @Test("the .unknown placeholder case round-trips through JSON")
    func unknownRoundTrips() throws {
        let artifact = Artifact.unknown(type: "diff", spokenFallback: "a code change")
        let data = try JSONEncoder().encode(artifact)
        let decoded = try JSONDecoder().decode(Artifact.self, from: data)
        guard case .unknown(let type, let fallback) = decoded else {
            Issue.record("expected .unknown, got \(decoded)")
            return
        }
        #expect(type == "diff")
        #expect(fallback == "a code change")
    }
}

struct ClientRolePlaceholderTests {
    @Test("the .audio placeholder case round-trips through JSON")
    func audioRoundTrips() throws {
        let data = try JSONEncoder().encode(ClientRole.audio)
        #expect(try JSONDecoder().decode(ClientRole.self, from: data) == .audio)
    }

    @Test("audio is the only case today")
    func audioIsOnlyCase() {
        #expect(ClientRole.allCases == [.audio])
    }
}
