import Foundation
import NatterAgent
import NatterApprovals
import NatterConversation
import NatterProtocol
import Testing

/// What the reducer says on the wire, pinned (PR 5.4).
///
/// `ConversationEffect.emit` is consumed: `SessionServer.publish` stamps and
/// broadcasts it since PR 6.1 and `Projection` folds it since PR 6.3 (verified
/// 2026-09-22), so the golden pins the reducer's half of a sequence a client now
/// derives its transcript from. It is the same transition table as
/// `ConversationTransitionTests`, rendered as the `ServerMessage`s each row
/// produces, so the two cannot drift: a row added there appears here on the next
/// run, and a changed emission is a diff with an explanation owed (CONVENTIONS.md §6).
///
/// The messages carry no `Seq` and no envelope: the server stamps those when it
/// exists (6.1, §B.2/§B.5). What this pins is the ORDER and the CONTENT.
///
/// What it does NOT show, since PR 6.3: the wire messages the HOST produces while
/// applying this list — the approval queue's `.openTurn` and `.notice` effects.
/// `SessionServer` says `turnState(.streaming)` on `.openTurn` (no row, since
/// natter#103) and appends+broadcasts `notice(…)` on `.notice`. The rule is one
/// producer per transcript row, emitting where it appends (see
/// `SessionServer.postNotice`), and these goldens render one side of it. So the
/// approval rows below end with `turnState`/`stateCore` and the "[Bash — allowed
/// once]" line arrives a moment later, under the assistant row it belongs to — which
/// is the order the app has always shown and, until 6.3, not the order the wire
/// described.
struct ConversationWireTests {
    /// Sorted keys and a fixed date strategy so the golden is stable across runs
    /// and machines; pretty-printed because a person reads the diff.
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    static func render(_ message: ServerMessage) throws -> String {
        String(decoding: try encoder.encode(message), as: UTF8.self)
    }

    @Test("the emitted ServerMessage sequence for every transition-table row")
    func wireSequencePerRow() throws {
        var out: [String] = []
        for row in ConversationTransitionTests.table {
            var state = ConversationTransitionTests.state(after: row.given)
            let effects = ConversationTransitionTests.reduce(&state, row.when)
            out.append("## \(row.description)")
            let emitted = effects.compactMap { effect -> ServerMessage? in
                guard case .emit(let message) = effect else { return nil }
                return message
            }
            if emitted.isEmpty {
                out.append("(nothing on the wire)")
            } else {
                for message in emitted { out.append(try Self.render(message)) }
            }
            out.append("")
        }
        try Goldens.expect(out.joined(separator: "\n"), named: "wire-transitions")
    }

    @Test("an approval's whole life, on the wire")
    func approvalLifecycle() throws {
        // The one sequence the table's single-event rows cannot show: requested →
        // phrased → resolved, with the turn going awaitingApproval → streaming.
        var state = ConversationTransitionTests.state(after: ConversationTransitionTests.streaming)
        let ask = ConversationTransitionTests.ask()
        var out: [String] = []
        for event: ConversationEvent in [
            .harness(.permissionAsk(ask), speech: ConversationTransitionTests.live),
            .narrated(requestID: ask.requestID, phrase: nil),
            .decision(DecisionInput(
                requestID: ask.requestID, decision: .allowAlways, source: .voice)),
        ] {
            let effects = ConversationTransitionTests.reduce(&state, event)
            for case .emit(let message) in effects { out.append(try Self.render(message)) }
        }
        try Goldens.expect(out.joined(separator: "\n"), named: "wire-approval-lifecycle")
    }

    @Test("reply deltas are append-only per exchange, and block indices close in order")
    func deltasAreAppendOnly() {
        var state = ConversationTransitionTests.state(after: ConversationTransitionTests.sent)
        var deltas: [ReplyDelta] = []
        var blocksClosed: [Int] = []
        for event: ConversationEvent in [
            .harness(.delta("It is "), speech: ConversationTransitionTests.live),
            .harness(.delta("half past four."), speech: ConversationTransitionTests.live),
            .harness(.blockDone, speech: ConversationTransitionTests.live),
            .harness(.delta("Anything else?"), speech: ConversationTransitionTests.live),
            .harness(.blockDone, speech: ConversationTransitionTests.live),
        ] {
            for case .emit(let message) in ConversationTransitionTests.reduce(&state, event) {
                switch message {
                case .replyDelta(let delta): deltas.append(delta)
                case .replyBlockDone(_, let blockIndex): blocksClosed.append(blockIndex)
                default: break
                }
            }
        }
        #expect(deltas.map(\.text) == ["It is ", "half past four.", "Anything else?"])
        #expect(deltas.map(\.blockIndex) == [0, 0, 1])
        #expect(blocksClosed == [0, 1])
        #expect(deltas.allSatisfy { $0.exchangeID == ConversationTransitionTests.exchangeID },
                "every delta names the exchange the client asked for")
    }

    @Test("a delta the client will not speak is still on the wire")
    func staleEpochStillEmits() {
        // The epoch is a client audio fact: the text was really produced, and
        // `ReplyDelta` carries it so a second client — a phone that is not
        // holding audio — still sees the reply.
        var state = ConversationTransitionTests.state(after: ConversationTransitionTests.sent)
        let moved = SpeechFacts(epoch: ConversationTransitionTests.live.epoch + 1, speaking: false)
        let effects = ConversationTransitionTests.reduce(&state, .harness(.delta("unwanted"), speech: moved))
        #expect(effects.contains { effect in
            if case .emit(.replyDelta(let delta)) = effect { return delta.text == "unwanted" }
            return false
        })
        #expect(effects.contains { $0.kind == .replyText } == false, "and it is not spoken")
    }

    @Test("a block end the speech epoch has left behind is not on the wire either")
    func staleBlockEndIsNotEmitted() {
        // Unlike a delta (text is text, whoever is listening), a block end carries
        // the row seal (natter#103), and the seal happens on both sides or on
        // neither — so the wire form stays inside the epoch guard with it.
        var state = ConversationTransitionTests.state(after: ConversationTransitionTests.sent)
        _ = ConversationTransitionTests.reduce(
            &state, .harness(.delta("still wanted"), speech: ConversationTransitionTests.live))
        let moved = SpeechFacts(epoch: ConversationTransitionTests.live.epoch + 1, speaking: false)
        let stale = ConversationTransitionTests.reduce(&state, .harness(.blockDone, speech: moved))
        #expect(stale.contains { effect in
            if case .emit(.replyBlockDone) = effect { return true }
            return false
        } == false)
        let next = ConversationTransitionTests.reduce(
            &state, .harness(.delta("more"), speech: ConversationTransitionTests.live))
        let blockIndices = next.compactMap { effect -> Int? in
            guard case .emit(.replyDelta(let delta)) = effect else { return nil }
            return delta.blockIndex
        }
        #expect(blockIndices == [0], "the block the client knows is still open")
    }

    @Test("a withdrawn exchange is never followed by another message about it")
    func withdrawalIsFinal() {
        // §B.5's level-triggered property, which the client's coalescing relies
        // on: "withdrawal never followed by re-add".
        var state = ConversationTransitionTests.state(after: ConversationTransitionTests.streaming)
        let withdrawn = ConversationTransitionTests.reduce(
            &state, .continuation(cause: "speech", restoringSegments: 1))
        #expect(withdrawn.contains(.emit(.exchangeWithdrawn(
            ConversationTransitionTests.exchangeID, reason: .continuation))))
        // The cancelled turn's late deltas and its interrupt ack come after.
        var later = ConversationTransitionTests.reduce(
            &state, .harness(.delta("too late"), speech: ConversationTransitionTests.live))
        later += ConversationTransitionTests.reduce(
            &state, .harness(.turnDone(isError: true, message: nil),
                             speech: ConversationTransitionTests.live))
        let aboutTheExchange = later.compactMap { effect -> ServerMessage? in
            guard case .emit(let message) = effect else { return nil }
            return message
        }
        #expect(aboutTheExchange.isEmpty,
                "nothing more is said about an exchange that was taken back")
    }

    @Test("a standing rule resolves on the wire as policy, not as an answer")
    func autoAllowIsResolvedByPolicy() {
        var state = ConversationTransitionTests.state(
            after: ConversationTransitionTests.streaming, alwaysAllowed: ["Bash"])
        let effects = ConversationTransitionTests.reduce(
            &state, .harness(.permissionAsk(ConversationTransitionTests.ask()),
                             speech: ConversationTransitionTests.live))
        let resolved = effects.compactMap { effect -> NatterProtocol.ApprovalResolved? in
            guard case .emit(.approvalResolved(let resolved)) = effect else { return nil }
            return resolved
        }
        #expect(resolved.count == 1)
        #expect(resolved.first?.via == .policy)
        #expect(resolved.first?.decision == .allowAlways)
        #expect(effects.contains { $0.kind == .emit && isApprovalRequested($0) } == false,
                "nobody is being asked, so nothing is requested")
    }

    @Test("an interrupted ask resolves as interrupt, one message each, deny only")
    func denyAllResolvesEveryAsk() {
        var state = ConversationTransitionTests.state(after: ConversationTransitionTests.streaming)
        for (index, tool) in ["Bash", "Write"].enumerated() {
            _ = ConversationTransitionTests.reduce(
                &state,
                .harness(.permissionAsk(ConversationTransitionTests.ask(tool, id: "req-\(index)")),
                         speech: ConversationTransitionTests.live))
        }
        let effects = ConversationTransitionTests.reduce(
            &state, .bargeIn(cause: "manual", speech: ConversationTransitionTests.live))
        let resolved = effects.compactMap { effect -> NatterProtocol.ApprovalResolved? in
            guard case .emit(.approvalResolved(let resolved)) = effect else { return nil }
            return resolved
        }
        let ids: [String] = resolved.map { $0.id.rawValue }
        #expect(ids == ["req-0", "req-1"])
        #expect(resolved.allSatisfy { $0.via == .interrupt })
        #expect(resolved.allSatisfy { $0.decision == .deny })
    }

    @Test("the decision channel maps onto the wire's wider vocabulary", arguments: [
        (DecisionSource.voice, DecisionVia.voice),
        (.typed, .typed),
        (.ui, .touch),
    ])
    func decisionSourceMapsToVia(source: DecisionSource, expected: DecisionVia) {
        var state = ConversationTransitionTests.state(after: ConversationTransitionTests.streaming)
        let ask = ConversationTransitionTests.ask()
        _ = ConversationTransitionTests.reduce(
            &state, .harness(.permissionAsk(ask), speech: ConversationTransitionTests.live))
        let effects = ConversationTransitionTests.reduce(
            &state,
            .decision(DecisionInput(
                requestID: ask.requestID, decision: .allowOnce, source: source)))
        let via = effects.compactMap { effect -> DecisionVia? in
            guard case .emit(.approvalResolved(let resolved)) = effect else { return nil }
            return resolved.via
        }
        #expect(via == [expected])
    }

    @Test("the announcement on the wire is the queue's, never composed twice")
    func announcementHasOneProducer() {
        var state = ConversationTransitionTests.state(after: ConversationTransitionTests.streaming)
        let ask = ConversationTransitionTests.ask()
        let requested = ConversationTransitionTests.reduce(
            &state, .harness(.permissionAsk(ask), speech: ConversationTransitionTests.live))
        let onTheWire = requested.compactMap { effect -> String? in
            guard case .emit(.approvalRequested(let request)) = effect else { return nil }
            return request.spokenAnnouncement
        }
        // The deterministic line, and `ApprovalPhrasing` is the only thing that
        // can produce it (ADR 0010 §1).
        #expect(onTheWire == [ask.spokenAnnouncement])

        let phrased = ConversationTransitionTests.reduce(
            &state, .narrated(requestID: ask.requestID, phrase: "the current folder"))
        let spoken = phrased.compactMap { effect -> String? in
            guard case .approval(.speak(let line, _)) = effect else { return nil }
            return line
        }
        let upgraded = phrased.compactMap { effect -> String? in
            guard case .emit(.approvalPhrased(_, let line)) = effect else { return nil }
            return line
        }
        #expect(spoken == upgraded, "the phrased upgrade IS the line the queue spoke")
    }

    private func isApprovalRequested(_ effect: ConversationEffect) -> Bool {
        if case .emit(.approvalRequested) = effect { return true }
        return false
    }
}
