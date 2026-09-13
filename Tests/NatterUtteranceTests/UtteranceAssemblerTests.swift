import Foundation
import Testing
@testable import NatterUtterance

/// New coverage for PR 3.2: the struct-level behaviour that used to be
/// inline in `ChatEngine.handle(_:)` and its helpers, exercised without an
/// engine at all — the point of the move.
struct UtteranceAssemblerTests {
    static let epoch = Date(timeIntervalSinceReferenceDate: 0)

    // MARK: pendingSpeechText

    @Test("pendingSpeechText is nil until something accumulates, then joins finals and the volatile tail")
    func pendingSpeechText() {
        var assembler = UtteranceAssembler(now: Self.epoch)
        #expect(assembler.pendingSpeechText == nil)
        assembler.finals = ["Hello there"]
        #expect(assembler.pendingSpeechText == "Hello there")
        assembler.volatileText = "friend"
        #expect(assembler.pendingSpeechText == "Hello there friend")
    }

    // MARK: takeUtterance

    @Test("takeUtterance joins and clears finals, and returns nil when empty")
    func takeUtterance() {
        var assembler = UtteranceAssembler(now: Self.epoch)
        #expect(assembler.takeUtterance() == nil)
        assembler.finals = ["one", "two"]
        let taken = assembler.takeUtterance()
        #expect(taken?.utterance == "one two")
        #expect(taken?.segments == ["one", "two"])
        #expect(assembler.finals.isEmpty)
    }

    // MARK: promoteAndTake

    @Test("promoteAndTake folds a pending volatile through dedup before taking, and reports it")
    func promoteAndTakeWithVolatile() {
        var assembler = UtteranceAssembler(now: Self.epoch)
        assembler.finals = ["hello there"]
        assembler.volatileText = "friend"
        let taken = assembler.promoteAndTake()
        #expect(taken?.utterance == "hello there friend")
        #expect(taken?.promotedVolatile == "friend")
        #expect(assembler.volatileText.isEmpty)
        #expect(assembler.finals.isEmpty)
    }

    @Test("promoteAndTake with nothing volatile reports no promotion")
    func promoteAndTakeWithoutVolatile() {
        var assembler = UtteranceAssembler(now: Self.epoch)
        assembler.finals = ["hello there"]
        let taken = assembler.promoteAndTake()
        #expect(taken?.utterance == "hello there")
        #expect(taken?.promotedVolatile == nil)
    }

    @Test("promoteAndTake returns nil when nothing at all is accumulated")
    func promoteAndTakeEmpty() {
        var assembler = UtteranceAssembler(now: Self.epoch)
        #expect(assembler.promoteAndTake() == nil)
    }

    // MARK: isGatedTailDuplicate

    @Test("a long enough final that the last send already covers is a gated-tail duplicate")
    func gatedTailDuplicate() {
        var assembler = UtteranceAssembler(now: Self.epoch)
        assembler.lastSentUtterance = "please refactor the login handler now"
        #expect(assembler.isGatedTailDuplicate("refactor the login handler"))
    }

    @Test("a short fragment is never a gated-tail duplicate, even if contained", arguments: [
        "login", "the login",
    ])
    func gatedTailDuplicateRequiresLength(text: String) {
        var assembler = UtteranceAssembler(now: Self.epoch)
        assembler.lastSentUtterance = "please refactor the login handler now"
        #expect(!assembler.isGatedTailDuplicate(text))
    }

    @Test("new content not covered by the last send is not a gated-tail duplicate")
    func gatedTailDuplicateRequiresContainment() {
        var assembler = UtteranceAssembler(now: Self.epoch)
        assembler.lastSentUtterance = "please refactor the login handler now"
        #expect(!assembler.isGatedTailDuplicate("also update the tests please"))
    }

    @Test("no gated-tail duplicate before anything has ever been sent")
    func gatedTailDuplicateNothingSent() {
        let assembler = UtteranceAssembler(now: Self.epoch)
        #expect(!assembler.isGatedTailDuplicate("refactor the login handler"))
    }

    // MARK: accumulate

    @Test("a volatile update bumps lastActivity and computes the partial preview while idle")
    func accumulateVolatile() {
        var assembler = UtteranceAssembler(now: Self.epoch)
        let later = Self.epoch.addingTimeInterval(1)
        let outcome = assembler.accumulate(text: "hello", isFinal: false, inTurn: false, now: later)
        #expect(outcome.activityBumped)
        #expect(outcome.partialPreview == "hello")
        #expect(assembler.lastActivity == later)
        #expect(assembler.volatileText == "hello")
        #expect(assembler.finals.isEmpty)
    }

    @Test("a re-emitted volatile (same normalized text) does not bump activity")
    func accumulateVolatileReemission() {
        var assembler = UtteranceAssembler(now: Self.epoch)
        _ = assembler.accumulate(text: "hello there", isFinal: false, inTurn: false, now: Self.epoch)
        let later = Self.epoch.addingTimeInterval(2)
        let outcome = assembler.accumulate(text: "Hello, there", isFinal: false, inTurn: false, now: later)
        #expect(!outcome.activityBumped)
        #expect(assembler.lastActivity == Self.epoch)
    }

    @Test("a final folds through the dedup gate into finals and clears the volatile tail")
    func accumulateFinal() {
        var assembler = UtteranceAssembler(now: Self.epoch)
        assembler.volatileText = "hello"
        let later = Self.epoch.addingTimeInterval(1)
        let outcome = assembler.accumulate(text: "hello there", isFinal: true, inTurn: false, now: later)
        #expect(outcome.activityBumped)
        #expect(assembler.finals == ["hello there"])
        #expect(assembler.volatileText.isEmpty)
        #expect(outcome.partialPreview == "hello there")
    }

    @Test("an empty final clears the volatile tail without appending anything")
    func accumulateEmptyFinal() {
        var assembler = UtteranceAssembler(now: Self.epoch)
        assembler.volatileText = "uh"
        let outcome = assembler.accumulate(text: "", isFinal: true, inTurn: false, now: Self.epoch)
        #expect(!outcome.activityBumped)
        #expect(assembler.finals.isEmpty)
        #expect(assembler.volatileText.isEmpty)
    }

    @Test("no partial preview is computed while a turn is in flight")
    func accumulateInTurnSuppressesPreview() {
        var assembler = UtteranceAssembler(now: Self.epoch)
        let outcome = assembler.accumulate(text: "hello", isFinal: false, inTurn: true, now: Self.epoch)
        #expect(outcome.partialPreview == nil)
    }

    // MARK: restoreForContinuation

    @Test("restoring a continuation puts the segments back and clears the last-sent record")
    func restoreForContinuationWithSegments() {
        var assembler = UtteranceAssembler(now: Self.epoch)
        assembler.lastSentUtterance = "one two"
        assembler.lastSentFinals = ["one", "two"]
        let restored = assembler.restoreForContinuation()
        #expect(restored == "one two")
        #expect(assembler.finals == ["one", "two"])
        #expect(assembler.lastSentUtterance.isEmpty)
        #expect(assembler.lastSentFinals.isEmpty)
    }

    @Test("restoring a continuation with no recorded segments falls back to the joined string")
    func restoreForContinuationFallsBackToJoined() {
        var assembler = UtteranceAssembler(now: Self.epoch)
        assembler.lastSentUtterance = "one utterance"
        let restored = assembler.restoreForContinuation()
        #expect(restored == "one utterance")
        #expect(assembler.finals == ["one utterance"])
    }
}
