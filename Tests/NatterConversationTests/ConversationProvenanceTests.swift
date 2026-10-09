import Foundation
import NatterAgent
import NatterApprovals
import NatterConversation
import NatterProtocol
import Testing

/// What the reducer stamps on a row when it appends it (natter#243, natter#245):
/// the user row's `origin`, and every row's `createdAt`, taken from the `now` the
/// event was reduced with — never from a clock of its own.
///
/// Standalone, like `ConversationBlockSealTests`: a row added to
/// `ConversationTransitionTests.table` appends a section to
/// `wire-transitions.golden`, and this change leaves every golden as it was (a
/// send whose origin is nil says nothing about it, on the wire either).
///
/// Every step runs a whole number of seconds after the one before. A test whose
/// events all share one reading cannot tell a row stamped once, when it was
/// appended, from a row restamped each time it changes.
struct ConversationProvenanceTests {
    typealias T = ConversationTransitionTests

    private func at(_ seconds: TimeInterval) -> Date { T.t0.addingTimeInterval(seconds) }

    private func accepted(_ effects: [ConversationEffect]) -> ExchangeAccepted? {
        for case .emit(.exchangeAccepted(let message)) in effects { return message }
        return nil
    }

    // MARK: origin

    @Test("a send marks the user row, and the message that announces it, with the origin it was given",
          arguments: TurnOrigin.allCases)
    func sendCarriesTheOrigin(origin: TurnOrigin) {
        var state = T.state()
        let effects = T.reduce(&state, .send(
            utterance: "hello", exchangeID: T.exchangeID, speech: T.live, origin: origin))
        #expect(state.transcript.turns.map(\.origin) == [origin])
        #expect(accepted(effects)?.origin == origin)
    }

    @Test("a send whose origin is nil marks nothing, and its message is what it always was")
    func nilOriginMarksNothing() throws {
        var state = T.state()
        let effects = T.reduce(&state, .send(
            utterance: "hello", exchangeID: T.exchangeID, speech: T.live, origin: nil))
        #expect(state.transcript.turns.map(\.origin) == [nil])
        let message = try #require(accepted(effects))
        #expect(message.origin == nil)
        let json = try ConversationWireTests.render(.exchangeAccepted(message))
        #expect(!json.contains("origin"), "an absent origin is an absent key: \(json)")
    }

    @Test("only the user row has an origin; the reply, the tool lines and the notices have none")
    func onlyTheUserRowHasAnOrigin() {
        var state = T.state()
        T.reduce(&state, .send(
            utterance: "read it", exchangeID: T.exchangeID, speech: T.live, origin: .spoken),
            now: at(0))
        T.reduce(&state, .harness(.delta("Let me look."), speech: T.live), now: at(1))
        T.reduce(&state, .harness(.blockDone, speech: T.live), now: at(2))
        T.reduce(&state, .harness(.toolUse(
            name: "Read", rawArgument: "/Users/hevi/notes.md", rawArgumentIsStructured: false),
            speech: T.live), now: at(3))
        T.reduce(&state, .harness(.delta("Found it."), speech: T.live), now: at(4))
        T.reduce(&state, .harness(.turnDone(isError: true, message: "boom"), speech: T.live),
                 now: at(5))
        T.reduce(&state, .bargeIn(cause: "manual", speech: T.live), now: at(6))
        state.appendNotice("[Bash — allowed automatically]", now: at(7))
        let turns = state.transcript.turns
        #expect(turns.map(\.role)
            == [.user, .assistant, .notice, .assistant, .notice, .notice, .notice])
        #expect(turns.map(\.origin) == [.spoken, nil, nil, nil, nil, nil, nil])
    }

    // MARK: createdAt

    @Test("every row is stamped with the reading it was appended at, and keeps it")
    func everyRowIsStampedWhenItIsAppended() {
        var state = T.state()
        T.reduce(&state, .send(
            utterance: "read it", exchangeID: T.exchangeID, speech: T.live, origin: .typed),
            now: at(0))
        T.reduce(&state, .harness(.delta("Let me "), speech: T.live), now: at(2))
        T.reduce(&state, .harness(.delta("look."), speech: T.live), now: at(5))
        T.reduce(&state, .harness(.blockDone, speech: T.live), now: at(9))
        T.reduce(&state, .harness(.toolUse(
            name: "Read", rawArgument: "/Users/hevi/notes.md", rawArgumentIsStructured: false),
            speech: T.live), now: at(11))
        T.reduce(&state, .harness(.delta("Found it."), speech: T.live), now: at(14))
        T.reduce(&state, .harness(.blockDone, speech: T.live), now: at(20))
        T.reduce(&state, .harness(.turnDone(isError: true, message: "boom"), speech: T.live),
                 now: at(21))
        T.reduce(&state, .bargeIn(cause: "manual", speech: T.live), now: at(30))
        let turns = state.transcript.turns
        #expect(turns.map(\.role)
            == [.user, .assistant, .notice, .assistant, .notice, .notice])
        #expect(turns.map(\.text) == [
            "read it", "Let me look.", "[read notes.md…]", "Found it.",
            "claude error: boom", "[interrupted]",
        ])
        // The first reply row was opened at 2 and grew at 5 and was sealed at 9;
        // the second opened at 14, grew none, sealed at 20.
        #expect(turns.map(\.createdAt) == [0, 2, 11, 14, 21, 30].map(at))
        #expect(turns.allSatisfy { $0.isComplete })
    }

    @Test("a reading with a fraction is cut to the whole second, and a whole one is kept as it is")
    func fractionalReadings() {
        var state = T.state()
        T.reduce(&state, .send(
            utterance: "hi", exchangeID: T.exchangeID, speech: T.live, origin: nil), now: at(0))
        T.reduce(&state, .harness(.delta("a"), speech: T.live), now: at(2.75))
        state.appendNotice("note", now: at(3.999))
        #expect(state.transcript.turns.map(\.createdAt) == [at(0), at(2), at(3)])
    }

    @Test("the host's notice is stamped with the reading it is posted at")
    func hostNoticeIsStamped() {
        var state = T.state(after: T.streaming)
        state.appendNotice("[Bash — allowed once]", now: at(60))
        #expect(state.transcript.turns.last?.createdAt == at(60))
        #expect(state.transcript.turns.last?.origin == nil)
    }

    // MARK: restored rows

    @Test("a conversation restored from disk keeps what its rows were stored with, and new rows are stamped as usual")
    func restoredRowsAreNotBackfilled() {
        let stored = [
            ChatTurn(id: UUID(), role: .user, text: "before provenance", isComplete: true),
            ChatTurn(id: UUID(), role: .assistant, text: "an answer", isComplete: true,
                     createdAt: at(-3600)),
            ChatTurn(id: UUID(), role: .user, text: "a later question", isComplete: true,
                     origin: .spoken, createdAt: at(-1800)),
        ]
        var state = ConversationState(id: T.conversationID, restoredTranscript: stored)
        T.reduce(&state, .send(
            utterance: "now", exchangeID: T.exchangeID, speech: T.live, origin: .typed),
            now: at(0))
        let turns = state.transcript.turns
        #expect(Array(turns.prefix(3)) == stored, "nothing the store held is rewritten or filled in")
        #expect(turns.map(\.origin) == [nil, nil, .spoken, .typed])
        #expect(turns.map(\.createdAt) == [nil, at(-3600), at(-1800), at(0)])
    }
}
