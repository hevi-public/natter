import Foundation
import NatterAgent
import NatterApprovals
import NatterConversation
import NatterProtocol
import Testing

/// One assistant row per content block (natter#103): a row is opened only by
/// non-empty text, sealed at every block end the reducer acts on, and sealed
/// before anything else is appended after it — so an open assistant row is
/// always the transcript's last row, and a tool notice lands BETWEEN the two
/// halves of a split reply rather than under a merged one.
///
/// Standalone tests on purpose: a row added to `ConversationTransitionTests.table`
/// appends a section to `wire-transitions.golden`, and this change is meant to
/// leave every golden untouched (the `.streaming` rule is the same once-per-exchange
/// flip it always was, and every golden row uses the live epoch).
struct ConversationBlockSealTests {
    typealias T = ConversationTransitionTests

    private func streamingEmits(_ effects: [ConversationEffect]) -> Int {
        effects.filter { effect in
            if case .emit(.turnState(let change)) = effect { return change.state == .streaming }
            return false
        }.count
    }

    private func blocksDone(_ effects: [ConversationEffect]) -> [Int] {
        effects.compactMap { effect in
            if case .emit(.replyBlockDone(_, let blockIndex)) = effect { return blockIndex }
            return nil
        }
    }

    @Test("a block end seals the open assistant row, and the next text opens a new one below it")
    func blockEndSealsAndTheNextTextOpensANewRow() {
        var state = T.state(after: T.sent)
        T.reduce(&state, .harness(.delta("Let me look."), speech: T.live))
        T.reduce(&state, .harness(.blockDone, speech: T.live))
        T.reduce(&state, .harness(.delta("Found it."), speech: T.live))
        let turns = state.transcript.turns
        #expect(turns.map(\.role) == [.user, .assistant, .assistant])
        #expect(turns[1].isComplete && turns[1].text == "Let me look.")
        #expect(turns[2].isComplete == false && turns[2].text == "Found it.")
        #expect(state.replyTurnIDs.count == 2)
        #expect(state.currentAssistantTurnID == turns[2].id)
    }

    @Test("a tool call lands between the two halves of a split reply")
    func toolCallLandsBetweenTheHalves() {
        var state = T.state(after: T.sent)
        T.reduce(&state, .harness(.delta("Let me look."), speech: T.live))
        T.reduce(&state, .harness(.blockDone, speech: T.live))
        T.reduce(&state, .harness(.toolUse(name: "Read", rawArgument: "/Users/hevi/notes.md", rawArgumentIsStructured: false), speech: T.live))
        let revisionBefore = state.transcript.revision
        // The tool block's own stop: nothing is open, so nothing changes.
        T.reduce(&state, .harness(.blockDone, speech: T.live))
        #expect(state.transcript.revision == revisionBefore, "the tool block's stop changed no row")
        T.reduce(&state, .harness(.delta("Found it."), speech: T.live))
        let turns = state.transcript.turns
        #expect(turns.map(\.role) == [.user, .assistant, .notice, .assistant])
        #expect(turns[1].isComplete)
        #expect(turns[2].text == "[read notes.md…]")
        #expect(turns[3].isComplete == false)
    }

    @Test("a text-less tool call opens no assistant row and announces streaming exactly once")
    func textLessToolCallOpensNoRow() {
        var state = T.state(after: T.sent)
        let first = T.reduce(&state, .harness(.toolUse(name: "Bash", rawArgument: "ls Sources", rawArgumentIsStructured: false), speech: T.live))
        let second = T.reduce(&state, .harness(.toolUse(name: "Bash", rawArgument: "ls Sources", rawArgumentIsStructured: false), speech: T.live))
        #expect(state.transcript.turns.map(\.role) == [.user, .notice, .notice])
        #expect(streamingEmits(first) + streamingEmits(second) == 1)
        #expect(streamingEmits(second) == 0)
        #expect(state.currentAssistantTurnID == nil)
    }

    @Test("a block end whose speech epoch has moved neither seals nor says anything")
    func staleBlockEndIsIgnoredWhole() {
        var state = T.state(after: T.sent)
        T.reduce(&state, .harness(.delta("text"), speech: T.live))
        let moved = SpeechFacts(epoch: T.live.epoch + 1, speaking: false)
        // Not even on the wire: the seal and its wire form share one predicate, or
        // the client would seal a row the server still holds open.
        #expect(T.reduce(&state, .harness(.blockDone, speech: moved)) == [])
        #expect(state.transcript.turns.last?.isComplete == false)
        #expect(state.replyBlockIndex == 0)
        let live = T.reduce(&state, .harness(.blockDone, speech: T.live))
        #expect(state.transcript.turns.last?.isComplete == true)
        #expect(blocksDone(live) == [0])
    }

    @Test("an empty text delta opens no row and still says streaming")
    func emptyDeltaOpensNoRow() {
        var state = T.state(after: T.sent)
        let effects = T.reduce(&state, .harness(.delta(""), speech: T.live))
        #expect(state.transcript.turns.map(\.role) == [.user])
        #expect(streamingEmits(effects) == 1)
        // The wire is unchanged: the (empty) delta still goes out.
        #expect(effects.contains { effect in
            if case .emit(.replyDelta(let delta)) = effect { return delta.text.isEmpty }
            return false
        })
        #expect(state.currentAssistantTurnID == nil)
        T.reduce(&state, .harness(.delta("hi"), speech: T.live))
        #expect(state.transcript.turns.map(\.role) == [.user, .assistant])
        #expect(state.currentAssistantTurnID != nil)
    }

    @Test("a block end with nothing open changes nothing")
    func blockEndWithNothingOpenChangesNothing() {
        var state = T.state(after: T.sent)
        let revisionBefore = state.transcript.revision
        // A thinking block's stop, before any text.
        let effects = T.reduce(&state, .harness(.blockDone, speech: T.live))
        #expect(state.transcript.turns.map(\.role) == [.user])
        #expect(state.transcript.revision == revisionBefore)
        #expect(blocksDone(effects) == [0], "the block end is still on the wire")
        #expect(state.replyBlockIndex == 1)
    }

    @Test("a continuation withdraws every reply row and keeps the tool notices between them")
    func continuationWithdrawsEveryReplyRow() {
        var state = T.state(after: T.sent)
        T.reduce(&state, .harness(.delta("Let me look."), speech: T.live))
        T.reduce(&state, .harness(.blockDone, speech: T.live))
        T.reduce(&state, .harness(.toolUse(name: "Read", rawArgument: "/Users/hevi/notes.md", rawArgumentIsStructured: false), speech: T.live))
        T.reduce(&state, .harness(.delta("Found it."), speech: T.live))
        let effects = T.reduce(&state, .continuation(cause: "speech", restoringSegments: 1))
        #expect(state.transcript.turns.map(\.role) == [.notice])
        #expect(state.transcript.turns.first?.text == "[read notes.md…]")
        #expect(state.replyTurnIDs.isEmpty)
        #expect(state.currentUserTurnID == nil)
        #expect(state.currentAssistantTurnID == nil)
        #expect(state.replyStarted == false)
        let withdrawn = effects.filter { effect in
            if case .emit(.exchangeWithdrawn) = effect { return true }
            return false
        }
        #expect(withdrawn.count == 1)
    }

    @Test("an error before any output leaves no empty bubble")
    func errorBeforeOutputLeavesNoEmptyBubble() {
        var state = T.state(after: T.sent)
        let effects = T.reduce(
            &state, .harness(.turnDone(isError: true, message: "(turn aborted)"), speech: T.live))
        #expect(state.transcript.turns.map(\.role) == [.user, .notice])
        #expect(state.transcript.turns.last?.text == "claude error: (turn aborted)")
        let emitted = effects.compactMap { effect -> ServerMessage? in
            guard case .emit(let message) = effect else { return nil }
            return message
        }
        #expect(emitted.count >= 3)
        guard emitted.count >= 3 else { return }
        guard case .turnState(let first) = emitted[0], first.state == .streaming else {
            Issue.record("first emit is not `.streaming`: \(emitted[0])")
            return
        }
        guard case .turnState(let second) = emitted[1], second.state == .done(.error) else {
            Issue.record("second emit is not `.done(.error)`: \(emitted[1])")
            return
        }
        guard case .notice(let notice) = emitted[2], notice.text == "claude error: (turn aborted)" else {
            Issue.record("third emit is not the error notice: \(emitted[2])")
            return
        }
    }

    @Test("an open assistant row is always the transcript's last row")
    func anOpenRowIsAlwaysLast() {
        var state = T.state(after: T.sent)
        func check(_ step: String) {
            let open = state.transcript.turns.filter { $0.role == .assistant && !$0.isComplete }
            #expect(open.count <= 1, "after \(step)")
            if let only = open.first {
                #expect(state.transcript.turns.last?.id == only.id, "after \(step)")
                #expect(state.currentAssistantTurnID == only.id, "after \(step)")
            } else {
                #expect(state.currentAssistantTurnID == nil, "after \(step)")
            }
        }
        check("send")
        T.reduce(&state, .harness(.delta("Let me look."), speech: T.live)); check("delta")
        // What `SessionServer.postNotice` does for an auto-allow line.
        state.appendNotice("[Bash — allowed automatically]", now: T.t0); check("host notice")
        T.reduce(&state, .harness(.delta("Running it."), speech: T.live)); check("delta")
        T.reduce(&state, .harness(.blockDone, speech: T.live)); check("blockDone")
        T.reduce(&state, .harness(.toolUse(name: "Bash", rawArgument: "ls Sources", rawArgumentIsStructured: false), speech: T.live)); check("toolUse")
        T.reduce(&state, .harness(.delta("Done."), speech: T.live)); check("delta")
        T.reduce(&state, .bargeIn(cause: "manual", speech: T.live)); check("bargeIn")
        #expect(state.transcript.turns.map(\.role)
            == [.user, .assistant, .notice, .assistant, .notice, .assistant, .notice])
        #expect(state.transcript.turns.allSatisfy { $0.isComplete })
    }

    @Test("a send seals whatever row was still open")
    func sendSealsTheOpenRow() {
        var state = T.state(after: T.sent)
        T.reduce(&state, .harness(.delta("half"), speech: T.live))
        T.reduce(&state, .send(
            utterance: "again", exchangeID: ExchangeID(), speech: T.live, origin: nil))
        #expect(state.transcript.turns[1].isComplete)
        #expect(state.transcript.turns.last?.role == .user)
        #expect(state.replyTurnIDs.isEmpty)
    }

    @Test("the exchange's reply rows are forgotten when the turn ends")
    func replyRowsAreForgottenAtTurnEnd() {
        var state = T.state(after: T.sent)
        T.reduce(&state, .harness(.delta("One."), speech: T.live))
        T.reduce(&state, .harness(.blockDone, speech: T.live))
        T.reduce(&state, .harness(.delta("Two."), speech: T.live))
        T.reduce(&state, .harness(.turnDone(isError: false, message: nil), speech: T.live))
        #expect(state.replyTurnIDs.isEmpty)
        // A continuation after the turn ended removes no assistant row. The USER
        // row still goes: `currentUserTurnID` survives turnDone on the server and
        // the fold has no wire message for it — the pre-existing divergence the PR
        // body lists under "noticed, not fixed"; asserted here as what it is.
        T.reduce(&state, .continuation(cause: "speech", restoringSegments: 1))
        #expect(state.transcript.turns.map(\.role) == [.assistant, .assistant])
        #expect(state.transcript.turns.map(\.text) == ["One.", "Two."])
    }
}
