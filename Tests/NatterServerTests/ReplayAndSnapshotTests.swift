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
///
/// Retargeted at the `.direct` sink 2026-09-17 (owner review of PR #130,
/// natter#TBD): the `.stream` sink and the `AsyncStream`-returning `subscribe`
/// overload these tests drove were removed as unreachable, alongside
/// `subscriberCount`. `.direct` delivers synchronously, so a test reads
/// `collector.collected` directly rather than draining a stream — nothing here
/// is `async` any more.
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
            .harness(.toolUse(name: "Bash", rawArgument: "ls Sources", rawArgumentIsStructured: false), speech: fixture.quiet), now: now)
        _ = fixture.server.handle(.harness(.blockDone, speech: fixture.quiet), now: now)
        _ = fixture.server.handle(
            .harness(.turnDone(isError: false, message: nil), speech: fixture.quiet), now: now)
    }

    // MARK: scripts as steps (natter#103)
    //
    // A script is a list of steps rather than one function so a test can stop
    // between any two of them — to compare the fold with the server after every
    // event, or to cut a snapshot mid-reply.

    /// One thing that happens to the server: a harness event, a client message, or
    /// a host action.
    private typealias Step = (ServerFixture) -> Void

    /// The utterance that opens an exchange, through `receive` as a client sends it.
    private static func send(_ text: String, exchangeID: ExchangeID) -> Step {
        { fixture in
            _ = fixture.server.receive(
                fixture.envelope(fixture.utterance(text, exchangeID: exchangeID)),
                speech: fixture.quiet, now: ServerFixture.t0)
        }
    }

    /// One harness event through the reducer — and, as `VoiceSession.applyApproval`
    /// does, the two host effects that touch the transcript applied after it, in
    /// the order returned: `.openTurn` → `markReplyStarted`, `.notice` →
    /// `postNotice`. No other returned effect writes a row or the wire.
    private static func harness(_ event: HarnessEvent) -> Step {
        { fixture in
            let rest = fixture.server.handle(
                .harness(event, speech: fixture.quiet), now: ServerFixture.t0)
            for effect in rest {
                switch effect {
                case .approval(.openTurn):
                    fixture.server.markReplyStarted(now: ServerFixture.t0)
                case .approval(.notice(let text)):
                    fixture.server.postNotice(text, now: ServerFixture.t0)
                default:
                    break
                }
            }
        }
    }

    /// #103's exact shape: a sentence, a tool call (with its own block end), a
    /// second sentence. Nine steps; the tool's block end is the sixth.
    private static func splitReply(exchangeID: ExchangeID) -> [Step] {
        [
            send("read the notes", exchangeID: exchangeID),
            harness(.ready(session: "s-1", model: "m-1")),
            harness(.delta("Let me read the notes file.")),
            harness(.blockDone),
            harness(.toolUse(name: "Read", rawArgument: "/Users/hevi/notes.md", rawArgumentIsStructured: false)),
            harness(.blockDone),
            harness(.delta("It says the kettle gets descaled every Tuesday.")),
            harness(.blockDone),
            harness(.turnDone(isError: false, message: nil)),
        ]
    }

    private func runSplitReply(_ fixture: ServerFixture, exchangeID: ExchangeID) {
        for step in Self.splitReply(exchangeID: exchangeID) { step(fixture) }
    }

    /// A reply cut by a continuation after its first bubble was sealed and its
    /// second one opened: the withdrawal must take both bubbles and the user row.
    private static func continuationAfterASeal(exchangeID: ExchangeID) -> [Step] {
        [
            send("read the notes", exchangeID: exchangeID),
            harness(.ready(session: "s-1", model: "m-1")),
            harness(.delta("Let me read the notes file.")),
            harness(.blockDone),
            harness(.toolUse(name: "Read", rawArgument: "/Users/hevi/notes.md", rawArgumentIsStructured: false)),
            harness(.delta("It says")),
            { fixture in
                _ = fixture.server.handle(
                    .continuation(cause: "speech", restoringSegments: 1), now: ServerFixture.t0)
            },
        ]
    }

    @Test("a subscriber inside the ring is caught up with exactly (cursor, latest]")
    func replayFromCursor() {
        let fixture = ServerFixture()
        runOneTurn(fixture, exchangeID: ExchangeID())
        let latest = fixture.server.snapshot(at: ServerFixture.t0).seq
        let cursor = Seq(rawValue: latest.rawValue - 3)
        let (_, collector) = fixture.subscribeDirect(cursor: cursor)
        let envelopes = collector.collected
        #expect(envelopes.map { $0.seq?.rawValue }
            == [latest.rawValue - 2, latest.rawValue - 1, latest.rawValue])
        #expect(!envelopes.contains { if case .snapshot = $0.body { return true } else { return false } },
                "a cursor inside the ring needs no snapshot")
    }

    @Test("live events keep arriving after the catch-up, in order")
    func liveAfterCatchUp() {
        let fixture = ServerFixture()
        let exchangeID = ExchangeID()
        runOneTurn(fixture, exchangeID: exchangeID)
        let latest = fixture.server.snapshot(at: ServerFixture.t0).seq
        let (_, collector) = fixture.subscribeDirect(cursor: latest)
        _ = fixture.server.handle(
            .harness(.ready(session: "s-1", model: "m-2"), speech: fixture.quiet),
            now: ServerFixture.t0)
        let envelopes = collector.collected
        #expect(envelopes.count == 1)
        #expect(envelopes.first?.seq?.rawValue == latest.rawValue + 1)
        #expect(envelopes.first?.conversationID == ServerFixture.conversationID)
    }

    @Test("a cursor older than the ring gets a snapshot, then the live stream")
    func snapshotFallback() {
        // A ring of two, so one turn overflows it several times over.
        let fixture = ServerFixture(replyCapacity: 2)
        runOneTurn(fixture, exchangeID: ExchangeID())
        let (_, collector) = fixture.subscribeDirect(cursor: Seq(rawValue: 1))
        _ = fixture.server.handle(
            .harness(.ready(session: "s-1", model: "m-2"), speech: fixture.quiet),
            now: ServerFixture.t0)
        let envelopes = collector.collected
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
    func snapshotEqualsReplay() {
        let fixture = ServerFixture()
        // Subscribe FIRST with a cursor inside the ring, so this subscriber sees
        // the whole history event by event.
        let (_, collector) = fixture.subscribeDirect(cursor: Seq(rawValue: 0))
        runOneTurn(fixture, exchangeID: ExchangeID())
        let history = collector.collected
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
        #expect(replayed.state.transcript[2].text == "[run ls Sources…]")
        #expect(replayed.state.stateCore?.phase == .idle)
        #expect(replayed.state.stateCore?.harness?.resolvedModel == "m-1")
    }

    @Test("Projection(from: snapshot) == Projection(replaying: history) for a reply split by a tool call")
    func snapshotEqualsReplayForASplitReply() {
        let fixture = ServerFixture()
        let (_, collector) = fixture.subscribeDirect(cursor: Seq(rawValue: 0))
        runSplitReply(fixture, exchangeID: ExchangeID())

        var replayed = Projection()
        for envelope in collector.collected { replayed.apply(envelope) }
        let fromSnapshot = Projection(from: fixture.server.snapshot(at: ServerFixture.t0))

        #expect(replayed.state == fromSnapshot.state)
        #expect(replayed.cursor == fromSnapshot.cursor)
        let rows = replayed.state.transcript
        #expect(rows.map(\.role) == [.user, .assistant, .notice, .assistant])
        #expect(rows[1].text == "Let me read the notes file." && rows[1].isComplete)
        #expect(rows[2].text == "[read notes.md…]")
        #expect(rows[3].text == "It says the kettle gets descaled every Tuesday."
            && rows[3].isComplete)
    }

    /// INV-TRANSCRIPT-one-producer-per-row, both halves: after EVERY step — a
    /// reducer event or a host action (`postNotice`, `markReplyStarted`,
    /// `closeTurnAtStop`) — the wire replayed from the start folds to exactly the
    /// server's own transcript, `isComplete` included. A row mutated without its
    /// message, or a seal on one side only, fails at the step that did it.
    ///
    /// Since natter#243/#245 a row is also compared by `origin` and `createdAt`.
    /// Every step here runs at `ServerFixture.t0`, so that part of the comparison
    /// is weak; `SessionServerProvenanceTests` repeats it with the clock moving.
    @Test("the fold agrees with the server's transcript after every event")
    func foldAgreesAfterEveryEvent() {
        /// A row as these steps leave it: stamped `t0`, and the user row is the
        /// typed utterance `ServerFixture.utterance` sends.
        func row(role: TranscriptEntry.Role, text: String, isComplete: Bool) -> TranscriptEntry {
            TranscriptEntry(
                role: role, text: text, isComplete: isComplete,
                origin: role == .user ? .typed : nil, createdAt: ServerFixture.t0)
        }
        let exchangeID = ExchangeID()
        let opening: [Step] = [
            Self.send("read the notes", exchangeID: exchangeID),
            Self.harness(.ready(session: "s-1", model: "m-1")),
        ]
        let bargeIn: Step = { fixture in
            _ = fixture.server.receive(
                fixture.envelope(.interrupt(Interrupt(
                    conversationID: ServerFixture.conversationID,
                    reason: .bargeIn(cause: "manual")))),
                speech: fixture.quiet, now: ServerFixture.t0)
        }
        let continuation: Step = { fixture in
            _ = fixture.server.handle(
                .continuation(cause: "speech", restoringSegments: 1), now: ServerFixture.t0)
        }
        let stop: Step = { fixture in fixture.server.closeTurnAtStop(now: ServerFixture.t0) }

        let user = row(role: .user, text: "read the notes", isComplete: true)
        let scripts: [(name: String, alwaysAllowed: Set<String>, steps: [Step], expected: [TranscriptEntry])] = [
            ("split reply", [], Self.splitReply(exchangeID: exchangeID), [
                user,
                row(role: .assistant, text: "Let me read the notes file.", isComplete: true),
                row(role: .notice, text: "[read notes.md…]", isComplete: true),
                row(role: .assistant, text: "It says the kettle gets descaled every Tuesday.",
                    isComplete: true),
            ]),
            ("tool-first", [], opening + [
                Self.harness(.toolUse(name: "Read", rawArgument: "/Users/hevi/notes.md", rawArgumentIsStructured: false)),
                Self.harness(.blockDone),
                Self.harness(.delta("It says Tuesday.")),
                Self.harness(.blockDone),
                Self.harness(.turnDone(isError: false, message: nil)),
            ], [
                user,
                row(role: .notice, text: "[read notes.md…]", isComplete: true),
                row(role: .assistant, text: "It says Tuesday.", isComplete: true),
            ]),
            // The host half: `.openTurn` → `markReplyStarted`, `.notice` →
            // `postNotice`, applied by `harness(_:)` exactly as the engine does.
            ("auto-allow", ["Bash"], opening + [
                Self.harness(.delta("Let me list it.")),
                Self.harness(.blockDone),
                Self.harness(.toolUse(name: "Bash", rawArgument: "ls Sources", rawArgumentIsStructured: false)),
                Self.harness(.permissionAsk(PermissionAsk(
                    requestID: "req-1", toolName: "Bash", displayName: "Bash",
                    inputSummary: "ls Sources", rawArgument: "ls Sources", askedAt: ServerFixture.t0))),
                Self.harness(.delta("Two files.")),
                Self.harness(.turnDone(isError: false, message: nil)),
            ], [
                user,
                row(role: .assistant, text: "Let me list it.", isComplete: true),
                row(role: .notice, text: "[run ls Sources…]", isComplete: true),
                row(role: .notice, text: "[Bash — allowed automatically]", isComplete: true),
                row(role: .assistant, text: "Two files.", isComplete: true),
            ]),
            ("barge-in after a seal", [], opening + [
                Self.harness(.delta("Let me look.")),
                Self.harness(.blockDone),
                Self.harness(.toolUse(name: "Read", rawArgument: "/Users/hevi/notes.md", rawArgumentIsStructured: false)),
                bargeIn,
            ], [
                user,
                row(role: .assistant, text: "Let me look.", isComplete: true),
                row(role: .notice, text: "[read notes.md…]", isComplete: true),
                row(role: .notice, text: "[interrupted]", isComplete: true),
            ]),
            ("continuation after a seal", [], Self.continuationAfterASeal(exchangeID: exchangeID), [
                row(role: .notice, text: "[read notes.md…]", isComplete: true),
            ]),
            ("error mid-block", [], opening + [
                Self.harness(.delta("Let me")),
                Self.harness(.turnDone(isError: true, message: "boom")),
            ], [
                user,
                row(role: .assistant, text: "Let me", isComplete: true),
                row(role: .notice, text: "claude error: boom", isComplete: true),
            ]),
            ("stop between blocks", [], opening + [
                Self.harness(.delta("Let me look.")),
                Self.harness(.blockDone),
                stop,
            ], [
                user,
                row(role: .assistant, text: "Let me look.", isComplete: true),
            ]),
            // natter#167: the line is the approval describer's, computed by the
            // reducer and carried on `toolActivity` — the fold never derives it,
            // so the two copies agree on an MCP operand as much as on a path.
            ("an MCP call's described line", [], opening + [
                Self.harness(.toolUse(
                    name: "mcp__github__issue_write",
                    rawArgument: #"{"issue_number":126,"labels":["bug"],"method":"update","owner":"hevi-public","repo":"natter"}"#,
                    rawArgumentIsStructured: true)),
                Self.harness(.blockDone),
                Self.harness(.turnDone(isError: false, message: nil)),
            ], [
                user,
                row(role: .notice,
                    text: "[use GitHub to issue write: update issue 126, owner hevi-public, repo natter, with labels…]",
                    isComplete: true),
            ]),
        ]

        for script in scripts {
            let fixture = ServerFixture(alwaysAllowed: script.alwaysAllowed)
            let (_, collector) = fixture.subscribeDirect(cursor: Seq(rawValue: 0))
            for (index, step) in script.steps.enumerated() {
                step(fixture)
                var replayed = Projection()
                for envelope in collector.collected { replayed.apply(envelope) }
                #expect(replayed.state.transcript
                    == fixture.server.snapshot(at: ServerFixture.t0).transcript,
                    "\(script.name), after step \(index)")
            }
            #expect(fixture.server.snapshot(at: ServerFixture.t0).transcript == script.expected,
                    "\(script.name): the server's own rows")
            if script.name == "stop between blocks" {
                // A stop with an exchange live and NO row open still ends the
                // exchange on the wire (since #103 the row is nil between blocks).
                let last = collector.collected.last
                guard case .turnState(let change) = last?.body else {
                    Issue.record("the last envelope must be a turnState, got \(String(describing: last))")
                    continue
                }
                #expect(change.state == .done(.interrupted))
            }
        }
    }

    /// §B.5's equivalence for the fold's BEHAVIOUR after a snapshot, not only its
    /// `State` at the snapshot: a client that caught up by snapshot mid-reply and
    /// then folded the live stream holds exactly what a client that replayed every
    /// event holds. The spec's cut (after the tool's block end) is one of the cut
    /// points; every other one is tried too, because the interesting ones are the
    /// cuts inside an open bubble (the snapshot must adopt it, #103) and, in the
    /// continuation script, before a withdrawal (the snapshot must derive the
    /// exchange's rows, or the withdrawal removes nothing).
    @Test("a subscriber that arrives by snapshot mid-reply ends up where a replaying one does")
    func midReplySnapshotSubscriberConverges() {
        let scripts: [(name: String, steps: (ExchangeID) -> [Step])] = [
            ("split reply", Self.splitReply(exchangeID:)),
            ("continuation after a seal", Self.continuationAfterASeal(exchangeID:)),
        ]
        for script in scripts {
            let count = script.steps(ExchangeID()).count
            for cut in 1..<count {
                let fixture = ServerFixture()
                let (_, everything) = fixture.subscribeDirect(cursor: Seq(rawValue: 0))
                let steps = script.steps(ExchangeID())
                for step in steps[..<cut] { step(fixture) }

                var mid = Projection(from: fixture.server.snapshot(at: ServerFixture.t0))
                let (_, late) = fixture.subscribeDirect(cursor: mid.cursor)
                for step in steps[cut...] { step(fixture) }
                for envelope in late.collected { mid.apply(envelope) }

                var full = Projection()
                for envelope in everything.collected { full.apply(envelope) }
                #expect(mid.state == full.state, "\(script.name), snapshot after step \(cut)")
                #expect(mid.cursor == full.cursor, "\(script.name), snapshot after step \(cut)")
                #expect(full.state.transcript
                    == fixture.server.snapshot(at: ServerFixture.t0).transcript,
                    "\(script.name): the replaying fold is the server's transcript")
            }
        }
    }

    @Test("an envelope at or before the cursor is dropped, so an overlap is not applied twice")
    func overlapIsIdempotent() {
        let fixture = ServerFixture()
        let (_, collector) = fixture.subscribeDirect(cursor: Seq(rawValue: 0))
        runOneTurn(fixture, exchangeID: ExchangeID())
        let history = collector.collected
        var once = Projection()
        for envelope in history { once.apply(envelope) }
        var twice = Projection()
        for envelope in history + history { twice.apply(envelope) }
        #expect(once.state == twice.state)
    }

    @Test("a parked approval survives a snapshot")
    func snapshotCarriesPendingApprovals() {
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
    func unsubscribeStops() {
        let fixture = ServerFixture()
        let (id, collector) = fixture.subscribeDirect(cursor: Seq(rawValue: 0))
        #expect(collector.collected.isEmpty, "a fresh conversation has nothing to catch up on")
        fixture.server.unsubscribe(id)
        runOneTurn(fixture, exchangeID: ExchangeID())
        #expect(collector.collected.isEmpty, "nothing reaches a subscriber once it is detached")
    }
}
