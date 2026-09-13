import Foundation
import NatterAgent
import NatterApprovals
import NatterConversation
import NatterProtocol
import NatterServer
import Testing

/// The ring on its own: what a cursor can and cannot be served from.
struct ReplayBufferTests {
    private func envelope(_ seq: UInt64) -> ServerEnvelope {
        ServerEnvelope(
            seq: Seq(rawValue: seq), at: ServerFixture.t0,
            body: .replyBlockDone(ExchangeID(), blockIndex: 0))
    }

    @Test("a cursor inside the ring is served exactly (cursor, latest]")
    func servesAfterCursor() throws {
        var ring = ReplayBuffer(capacity: 10)
        for seq in UInt64(1)...5 { ring.append(envelope(seq)) }
        let served = try #require(ring.events(after: Seq(rawValue: 2)))
        #expect(served.map { $0.seq?.rawValue } == [3, 4, 5])
        #expect(ring.events(after: Seq(rawValue: 5))?.isEmpty == true)
    }

    @Test("the cursor one before the ring's head is still servable")
    func headMinusOneIsServable() throws {
        var ring = ReplayBuffer(capacity: 3)
        for seq in UInt64(1)...5 { ring.append(envelope(seq)) }   // holds 3, 4, 5
        #expect(ring.oldest?.rawValue == 3)
        let served = try #require(ring.events(after: Seq(rawValue: 2)))
        #expect(served.map { $0.seq?.rawValue } == [3, 4, 5])
    }

    @Test("a cursor older than the ring cannot be served — that is the snapshot signal")
    func tooOldIsNil() {
        var ring = ReplayBuffer(capacity: 3)
        for seq in UInt64(1)...5 { ring.append(envelope(seq)) }
        #expect(ring.events(after: Seq(rawValue: 1)) == nil)
        #expect(ring.events(after: nil) == nil, "no cursor means no replay")
    }

    @Test("a cursor ahead of the ring is served nothing, not a snapshot")
    func aheadIsEmpty() throws {
        var ring = ReplayBuffer(capacity: 10)
        for seq in UInt64(1)...3 { ring.append(envelope(seq)) }
        #expect(try #require(ring.events(after: Seq(rawValue: 9))).isEmpty)
    }

    @Test("the ring is bounded: the oldest falls out")
    func bounded() {
        var ring = ReplayBuffer(capacity: 2)
        for seq in UInt64(1)...5 { ring.append(envelope(seq)) }
        #expect(ring.entries.count == 2)
        #expect(ring.oldest?.rawValue == 4)
        #expect(ring.newest?.rawValue == 5)
    }
}

/// Subscribing: catch-up from a cursor, the snapshot fallback, and §B.5's
/// equivalence between the two.
struct SubscriptionTests {
    /// One clean turn, which is the sequence both catch-up paths have to agree on.
    private func runOneTurn(_ fixture: ServerFixture, exchangeID: ExchangeID) {
        let now = ServerFixture.t0
        _ = fixture.server.receive(
            fixture.envelope(fixture.utterance("what time is it", exchangeID: exchangeID)),
            speech: fixture.quiet, now: now)
        _ = fixture.server.handle(
            .harness(.ready(session: "s-1", model: "m-1"), speech: fixture.quiet), now: now)
        _ = fixture.server.handle(
            .harness(.delta("It is "), speech: fixture.quiet), now: now)
        _ = fixture.server.handle(
            .harness(.delta("half past four."), speech: fixture.quiet), now: now)
        _ = fixture.server.handle(
            .harness(.toolUse(name: "Bash"), speech: fixture.quiet), now: now)
        _ = fixture.server.handle(.harness(.blockDone, speech: fixture.quiet), now: now)
        _ = fixture.server.handle(
            .harness(.turnDone(isError: false, message: nil), speech: fixture.quiet), now: now)
    }

    @Test("a subscriber inside the ring is caught up with exactly (cursor, latest]")
    func replayFromCursor() async throws {
        let fixture = ServerFixture()
        runOneTurn(fixture, exchangeID: ExchangeID())
        let latest = fixture.server.snapshot(at: ServerFixture.t0).seq
        let cursor = Seq(rawValue: latest.rawValue - 3)
        let subscription = fixture.server.subscribe(
            Subscribe(conversationID: ServerFixture.conversationID, cursor: cursor),
            from: ServerFixture.mac, now: ServerFixture.t0)
        let envelopes = await fixture.collect(subscription)
        #expect(envelopes.map { $0.seq?.rawValue }
            == [latest.rawValue - 2, latest.rawValue - 1, latest.rawValue])
        #expect(!envelopes.contains { if case .snapshot = $0.body { return true } else { return false } },
                "a cursor inside the ring needs no snapshot")
    }

    @Test("live events keep arriving after the catch-up, in order")
    func liveAfterCatchUp() async throws {
        let fixture = ServerFixture()
        let exchangeID = ExchangeID()
        runOneTurn(fixture, exchangeID: exchangeID)
        let latest = fixture.server.snapshot(at: ServerFixture.t0).seq
        let subscription = fixture.server.subscribe(
            Subscribe(conversationID: ServerFixture.conversationID, cursor: latest),
            from: ServerFixture.mac, now: ServerFixture.t0)
        _ = fixture.server.handle(
            .harness(.ready(session: "s-1", model: "m-2"), speech: fixture.quiet),
            now: ServerFixture.t0)
        let envelopes = await fixture.collect(subscription)
        #expect(envelopes.count == 1)
        #expect(envelopes.first?.seq?.rawValue == latest.rawValue + 1)
        #expect(envelopes.first?.conversationID == ServerFixture.conversationID)
    }

    @Test("a cursor older than the ring gets a snapshot, then the live stream")
    func snapshotFallback() async throws {
        // A ring of two, so one turn overflows it several times over.
        let fixture = ServerFixture(replyCapacity: 2)
        runOneTurn(fixture, exchangeID: ExchangeID())
        let subscription = fixture.server.subscribe(
            Subscribe(conversationID: ServerFixture.conversationID, cursor: Seq(rawValue: 1)),
            from: ServerFixture.mac, now: ServerFixture.t0)
        _ = fixture.server.handle(
            .harness(.ready(session: "s-1", model: "m-2"), speech: fixture.quiet),
            now: ServerFixture.t0)
        let envelopes = await fixture.collect(subscription)
        guard case .snapshot(let snapshot) = envelopes.first?.body else {
            Issue.record("the first envelope must be the snapshot, got \(String(describing: envelopes.first))")
            return
        }
        #expect(envelopes.count == 2, "snapshot, then the one live event")
        #expect(envelopes.last?.seq?.rawValue == snapshot.seq.rawValue + 1,
                "the live stream continues at seq + 1")
    }

    /// §B.5's property, and §2's test row: the two ways a client can be brought up
    /// to date agree. A snapshot is a compression of the history, so a client that
    /// arrived by either route holds the same conversation.
    @Test("Projection(from: snapshot) == Projection(replaying: history)")
    func snapshotEqualsReplay() async throws {
        let fixture = ServerFixture()
        // Subscribe FIRST with a cursor inside the ring, so this subscriber sees
        // the whole history event by event.
        let replaying = fixture.server.subscribe(
            Subscribe(conversationID: ServerFixture.conversationID, cursor: Seq(rawValue: 0)),
            from: ServerFixture.mac, now: ServerFixture.t0)
        runOneTurn(fixture, exchangeID: ExchangeID())
        let history = await fixture.collect(replaying)
        #expect(history.count > 5, "there is a history to replay")

        var replayed = Projection()
        for envelope in history { replayed.apply(envelope) }
        let fromSnapshot = Projection(from: fixture.server.snapshot(at: ServerFixture.t0))

        #expect(replayed.state == fromSnapshot.state)
        #expect(replayed.cursor == fromSnapshot.cursor)
        // And it is the conversation, not an empty agreement.
        #expect(replayed.state.transcript.map(\.role) == [.user, .assistant, .notice])
        #expect(replayed.state.transcript[1].text == "It is half past four.")
        #expect(replayed.state.transcript[1].isComplete)
        #expect(replayed.state.transcript[2].text == "[Bash…]")
        #expect(replayed.state.stateCore?.phase == .idle)
        #expect(replayed.state.stateCore?.harness?.resolvedModel == "m-1")
    }

    @Test("an envelope at or before the cursor is dropped, so an overlap is not applied twice")
    func overlapIsIdempotent() async throws {
        let fixture = ServerFixture()
        let replaying = fixture.server.subscribe(
            Subscribe(conversationID: ServerFixture.conversationID, cursor: Seq(rawValue: 0)),
            from: ServerFixture.mac, now: ServerFixture.t0)
        runOneTurn(fixture, exchangeID: ExchangeID())
        let history = await fixture.collect(replaying)
        var once = Projection()
        for envelope in history { once.apply(envelope) }
        var twice = Projection()
        for envelope in history + history { twice.apply(envelope) }
        #expect(once.state == twice.state)
    }

    @Test("a parked approval survives a snapshot")
    func snapshotCarriesPendingApprovals() async throws {
        let fixture = ServerFixture()
        _ = fixture.server.receive(
            fixture.envelope(fixture.utterance("list the folder")),
            speech: fixture.quiet, now: ServerFixture.t0)
        _ = fixture.server.handle(.harness(.permissionAsk(PermissionAsk(
            requestID: "req-1", toolName: "Bash", displayName: "Bash",
            inputSummary: "ls", rawArgument: "ls", askedAt: ServerFixture.t0)),
            speech: fixture.quiet), now: ServerFixture.t0)
        let snapshot = fixture.server.snapshot(at: ServerFixture.t0)
        #expect(snapshot.pendingApprovals.map(\.id.rawValue) == ["req-1"])
        #expect(snapshot.stateCore.phase == .awaitingApproval)
        // The spoken line is the server's, composed by the one producer
        // (ADR 0010 §1) — a client reading a snapshot must not have to build one.
        #expect(!snapshot.pendingApprovals[0].spokenAnnouncement.isEmpty)
    }

    @Test("a subscriber stops receiving once it unsubscribes")
    func unsubscribeStops() async throws {
        let fixture = ServerFixture()
        let subscription = fixture.server.subscribe(
            Subscribe(conversationID: ServerFixture.conversationID, cursor: Seq(rawValue: 0)),
            from: ServerFixture.mac, now: ServerFixture.t0)
        #expect(fixture.server.subscriberCount == 1)
        let envelopes = await fixture.collect(subscription)      // unsubscribes
        #expect(envelopes.isEmpty)
        #expect(fixture.server.subscriberCount == 0)
        runOneTurn(fixture, exchangeID: ExchangeID())
        #expect(fixture.server.subscriberCount == 0)
    }
}
