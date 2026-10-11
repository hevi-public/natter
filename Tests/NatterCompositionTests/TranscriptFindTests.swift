import Foundation
import Testing
import NatterProtocol
@testable import NatterApp

/// A conversation the find bar reads, and the bar over it.
@MainActor
private final class Bench {
    var turns: [ChatTurn] = []
    let find = TranscriptFind()

    init(_ lines: [(ChatTurn.Role, String)] = []) {
        for (role, text) in lines { add(role, text) }
        find.turns = { [unowned self] in self.turns }
    }

    @discardableResult
    func add(_ role: ChatTurn.Role, _ text: String) -> UUID {
        let id = UUID()
        turns.append(ChatTurn(id: id, role: role, text: text, isComplete: true))
        return id
    }

    var found: TranscriptSearch.Found { find.found(in: turns) }
}

/// The find bar's state across the user's actions (natter#244): which match is
/// current, when the transcript is asked to scroll, and what closing forgets.
@MainActor
struct TranscriptFindTests {
    private func deployBench() -> (bench: Bench, ids: [UUID]) {
        let bench = Bench()
        let ids = [
            bench.add(.user, "deploy it"),          // 0  match
            bench.add(.assistant, "on it"),         // 1
            bench.add(.user, "did the deploy run"), // 2  match
            bench.add(.notice, "[Bash: deploy…]"),  // 3  a notice: never a match
            bench.add(.assistant, "deploy is done"),// 4  match
        ]
        return (bench, ids)
    }

    @Test("typing a query lands on the newest match and asks the transcript to scroll to it")
    func firstMatchIsTheNewest() {
        let (b, ids) = deployBench()
        b.find.open()
        b.find.setQuery("deploy")
        #expect(b.find.current == ids[4])
        #expect(b.find.jump?.id == ids[4])
        #expect(b.found.count == 3)
        #expect(b.found.position == 3)
    }

    @Test("a closed bar finds nothing and draws no outline")
    func closedFindsNothing() {
        let (b, ids) = deployBench()
        #expect(b.found.count == 0)
        #expect(b.found.mark(for: ids[0]) == TranscriptSearch.Mark.none)
        b.find.open()
        b.find.setQuery("deploy")
        b.find.close()
        #expect(b.found.count == 0)
        #expect(b.found.mark(for: ids[4]) == TranscriptSearch.Mark.none)
    }

    @Test("whatever is typed into a bar that is closed finds nothing and steps nowhere")
    func closedIsInert() {
        let (b, ids) = deployBench()
        b.find.setQuery("deploy")               // the bar is closed: the field is not on screen, but be sure
        #expect(b.found.count == 0)
        #expect(b.found.mark(for: ids[4]) == TranscriptSearch.Mark.none)
        let jumpBefore = b.find.jump
        b.find.step(.next)
        b.find.step(.previous)
        #expect(b.find.jump == jumpBefore)
    }

    @Test("typing on keeps the current match while it still matches and does not scroll again")
    func typingOnStaysPut() {
        let (b, ids) = deployBench()
        b.find.open()
        b.find.setQuery("dep")
        b.find.step(.previous)                  // the user moves to ids[2]
        #expect(b.find.current == ids[2])
        let jumpBefore = b.find.jump
        b.find.setQuery("depl")
        b.find.setQuery("deploy")
        #expect(b.find.current == ids[2])
        #expect(b.find.jump == jumpBefore, "no new scroll while the current match is unmoved")
    }

    @Test("typing that drops the current match moves to the next one after it and scrolls there")
    func typingMovesOn() {
        let (b, ids) = deployBench()
        b.find.open()
        b.find.setQuery("deploy")
        b.find.step(.previous)
        b.find.step(.previous)                  // ids[0]
        #expect(b.find.current == ids[0])
        let tokenBefore = b.find.jump?.token ?? 0
        b.find.setQuery("deploy is")            // only ids[4] has it
        #expect(b.find.current == ids[4])
        #expect(b.find.jump?.id == ids[4])
        #expect((b.find.jump?.token ?? 0) > tokenBefore)
    }

    @Test("a query with no match leaves no current match and asks for no scroll")
    func noMatchNoScroll() {
        let (b, _) = deployBench()
        b.find.open()
        b.find.setQuery("deploy")
        let jumpBefore = b.find.jump
        b.find.setQuery("deploy never")
        #expect(b.find.current == nil)
        #expect(b.found.position == nil)
        #expect(b.find.jump == jumpBefore)
    }

    @Test("a reply that starts matching while the bar is open raises the count and moves nothing")
    func streamedMatchLeavesTheCurrentPut() {
        let (b, ids) = deployBench()
        b.find.open()
        b.find.setQuery("deploy")
        b.find.step(.previous)                  // ids[2], not the newest
        let jumpBefore = b.find.jump
        let arrived = b.add(.assistant, "another deploy note")
        #expect(b.found.count == 4)
        #expect(b.found.shown == ids[2], "the match the user is on stays current")
        #expect(b.found.position == 2, "and a match arriving after it does not change its place in the count")
        #expect(b.found.mark(for: arrived) == .match)
        #expect(b.find.current == ids[2])
        #expect(b.find.jump == jumpBefore, "the transcript is not asked to scroll by a turn arriving")
    }

    @Test("a first match that arrives with the bar already open becomes the current one without a scroll")
    func firstMatchByStreaming() {
        let b = Bench([(.user, "hello")])
        b.find.open()
        b.find.setQuery("deploy")
        #expect(b.found.count == 0)
        let id = b.add(.assistant, "deploying")
        #expect(b.found.shown == id)
        #expect(b.found.position == 1)
        #expect(b.find.jump == nil, "a reply must not be able to unpin the follow by arriving")
    }

    @Test("a step starts from the match the count shows, even when the user has not landed on one yet")
    func steppingStartsFromWhatIsShown() {
        let b = Bench([(.user, "hello")])
        b.find.open()
        b.find.setQuery("deploy")               // nothing matches yet
        let first = b.add(.assistant, "deploy one")
        let second = b.add(.assistant, "deploy two")
        #expect(b.found.shown == second, "2 of 2, though the user has landed on nothing")
        b.find.step(.previous)
        #expect(b.find.current == first)
        #expect(b.found.position == 1)
    }

    @Test("stepping wraps around both ways and scrolls to where it lands")
    func steppingWraps() {
        let (b, ids) = deployBench()
        b.find.open()
        b.find.setQuery("deploy")               // ids[4]
        b.find.step(.next)                      // wraps to ids[0]
        #expect(b.find.current == ids[0])
        #expect(b.find.jump?.id == ids[0])
        b.find.step(.previous)                  // wraps back to ids[4]
        #expect(b.find.current == ids[4])
        #expect(b.find.jump?.id == ids[4])
        b.find.step(.previous)
        #expect(b.find.current == ids[2])
        #expect(b.found.position == 2)
    }

    @Test("every step asks for a new scroll, even onto the turn it is already on")
    func everyStepIsANewRequest() {
        let b = Bench([(.user, "the only deploy")])
        b.find.open()
        b.find.setQuery("deploy")
        var tokens = [b.find.jump?.token]
        b.find.step(.next)
        tokens.append(b.find.jump?.token)
        b.find.step(.previous)
        tokens.append(b.find.jump?.token)
        #expect(Set(tokens.compactMap { $0 }).count == 3, "equal requests would not fire onChange in the transcript")
        #expect(b.find.jump?.id == b.turns[0].id)
    }

    @Test("stepping does nothing while the bar is closed or nothing matches")
    func steppingNeedsAMatch() {
        let (b, _) = deployBench()
        b.find.step(.next)
        #expect(b.find.jump == nil, "closed")
        b.find.open()
        b.find.step(.next)
        #expect(b.find.jump == nil, "open but empty")
        b.find.setQuery("zzz")
        b.find.step(.previous)
        #expect(b.find.jump == nil, "no match")
    }

    @Test("closing forgets the query and the current match, so nothing stays outlined and the next search starts empty")
    func closingForgets() {
        let (b, _) = deployBench()
        b.find.open()
        b.find.setQuery("deploy")
        b.find.close()
        #expect(!b.find.isOpen)
        #expect(b.find.query.isEmpty)
        #expect(b.find.current == nil)
        b.find.open()
        #expect(b.found.count == 0)
    }

    @Test("a scroll token is never reused, not even across a close and a reopen")
    func tokensOnlyGrow() {
        let (b, _) = deployBench()
        b.find.open()
        b.find.setQuery("deploy")
        let first = b.find.jump?.token ?? 0
        b.find.close()
        b.find.open()
        b.find.setQuery("deploy")
        #expect((b.find.jump?.token ?? 0) > first)
    }

    @Test("opening an open bar asks for the keyboard again and keeps what was typed")
    func openAgainRefocuses() {
        let (b, _) = deployBench()
        b.find.open()
        b.find.setQuery("deploy")
        let asks = b.find.focusRequest
        b.find.open()
        #expect(b.find.focusRequest > asks)
        #expect(b.find.query == "deploy")
        #expect(b.find.isOpen)
    }

    @Test("a draw folds only the turns that are new or have changed, and a keystroke folds none")
    func foldsWhatChanged() {
        let (b, _) = deployBench()              // four turns that can match, and a notice that cannot
        b.find.open()
        b.find.setQuery("deploy")
        #expect(b.find.turnsFolded == 4, "a notice is never folded")
        for _ in 0..<3 { _ = b.found }
        #expect(b.find.turnsFolded == 4, "drawing again folds nothing")
        b.turns[4].text += " again"             // the reply that is streaming grows
        _ = b.found
        #expect(b.find.turnsFolded == 5)
        b.add(.assistant, "a new turn")
        _ = b.found
        #expect(b.find.turnsFolded == 6)
        b.find.setQuery("deploy ")
        #expect(b.find.turnsFolded == 6, "a new query searches what is kept and folds nothing")
        #expect(b.found.count == 3, "'deploy ' with its space is in the first, the third and the grown reply")
    }

    @Test("closing the bar lets go of the folded text, so the next search folds the conversation again")
    func closingForgetsTheFoldedText() {
        let (b, _) = deployBench()
        b.find.open()
        b.find.setQuery("deploy")
        #expect(b.find.turnsFolded == 4)
        b.find.close()
        b.find.open()
        b.find.setQuery("deploy")
        #expect(b.find.turnsFolded == 8)
    }

    @Test("a turn that is no longer in the conversation is no longer counted")
    func removedTurnsAreNotCounted() {
        let (b, ids) = deployBench()
        b.find.open()
        b.find.setQuery("deploy")
        #expect(b.found.count == 3)
        b.turns.removeAll { $0.id == ids[2] }
        #expect(b.found.count == 2)
        #expect(b.found.mark(for: ids[2]) == TranscriptSearch.Mark.none)
    }

    @Test("a search reads the conversation as it is when the user acts, not as it was when the bar opened")
    func readsTheLiveConversation() {
        let b = Bench([(.user, "hello")])
        b.find.open()
        b.add(.assistant, "a later deploy")
        b.find.setQuery("deploy")
        #expect(b.found.count == 1)
        #expect(b.find.current == b.turns[1].id)
    }
}

/// Which find bar the Edit menu's Find commands act on (natter#244). They go
/// through `AppModel`, not through a focused scene object, because SwiftUI
/// refreshes a menu item only when the menu is opened (`AppModel.chatFinds`).
@MainActor
struct FindCommandsTargetTests {
    @Test("the Find commands act on a chat only while its window is the key window")
    func keyWindowOnly() async {
        await TempAppSupport().withModel { model, _ in
            let find = TranscriptFind()
            #expect(model.keyChatFind == nil, "no chat is on screen")
            model.register(find: find)
            #expect(model.keyChatFind == nil, "on screen, but the Display window or a sheet has the key")
            find.isInKeyWindow = true
            #expect(model.keyChatFind === find)
            find.isInKeyWindow = false
            #expect(model.keyChatFind == nil)
        }
    }

    @Test("with two chats on screen the commands reach the one whose window is key, whichever came first")
    func twoWindows() async {
        await TempAppSupport().withModel { model, _ in
            let first = TranscriptFind()
            let second = TranscriptFind()
            model.register(find: first)
            model.register(find: second)
            second.isInKeyWindow = true
            #expect(model.keyChatFind === second)
            second.isInKeyWindow = false
            first.isInKeyWindow = true
            #expect(model.keyChatFind === first, "the newer chat must not shadow the older one")
        }
    }

    @Test("a chat that went off screen is no longer reached, and the others still are")
    func unregistered() async {
        await TempAppSupport().withModel { model, _ in
            let gone = TranscriptFind()
            let stays = TranscriptFind()
            gone.isInKeyWindow = true
            model.register(find: gone)
            model.register(find: stays)
            #expect(model.keyChatFind === gone)
            model.unregister(find: gone)
            #expect(model.keyChatFind == nil)
            stays.isInKeyWindow = true
            #expect(model.keyChatFind === stays)
        }
    }

    @Test("the model does not keep a chat's find bar alive after the chat is gone")
    func modelHoldsItWeakly() async {
        await TempAppSupport().withModel { model, _ in
            var find: TranscriptFind? = TranscriptFind()
            find?.isInKeyWindow = true
            if let find { model.register(find: find) }
            #expect(model.keyChatFind != nil)
            find = nil
            #expect(model.keyChatFind == nil)
        }
    }
}
