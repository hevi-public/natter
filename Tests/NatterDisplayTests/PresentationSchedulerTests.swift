import Foundation
import NatterProtocol
import Testing
@testable import NatterDisplay

/// `PresentationScheduler` on its own (natter#204, ADR 0018 decisions 6–7):
/// facts and inputs in, effects out, no clock and no audio. The host half —
/// that `VoiceSession` feeds it real pipeline signals and approval state — is
/// `NatterCompositionTests/VoiceSessionPresentationTests`.
struct PresentationSchedulerTests {
    static let t0 = Date(timeIntervalSince1970: 1_000_000)

    static func facts(
        pending: Bool = false, inTurn: Bool = true, turnEpoch: Int = 4, speechEpoch: Int = 4,
        now: Date = t0
    ) -> PresentationFacts {
        PresentationFacts(
            approvalsPending: pending, inTurn: inTurn, turnEpoch: turnEpoch,
            speechEpoch: speechEpoch, now: now)
    }

    static let three = PresentationScript(file: "Sources/A.swift", steps: [
        PresentationStep(say: "First the parser.", lines: LineRange(start: 12, end: 18)),
        PresentationStep(say: "Then its caller.", file: "Sources/B.swift", lines: LineRange(start: 40, end: 40)),
        PresentationStep(say: "And that is why the tests pass."),
    ])

    /// The ids `.enqueue` effects handed out, by step number.
    private static func enqueued(_ effects: [PresentationEffect]) -> [(step: Int, id: SpeechID)] {
        effects.compactMap { if case .enqueue(let step, _, let id) = $0 { (step, id) } else { nil } }
    }

    private static func finishes(_ effects: [PresentationEffect]) -> [PresentationResult] {
        effects.compactMap { if case .finish(let result) = $0 { result } else { nil } }
    }

    /// A running presentation of `three`, step 1 enqueued, nothing started.
    private func started(pending: Bool = false) -> (scheduler: PresentationScheduler, first: SpeechID?) {
        var scheduler = PresentationScheduler()
        let effects = scheduler.handle(.start(Self.three), facts: Self.facts(pending: pending))
        return (scheduler, Self.enqueued(effects).first?.id)
    }

    @Test("the steps are spoken in order, each enqueued when the one before it starts, and it completes when the last ends")
    func completesInOrder() throws {
        var scheduler = PresentationScheduler()
        let facts = Self.facts()
        let start = scheduler.handle(.start(Self.three), facts: facts)
        #expect(start.first == .began(stepCount: 3))
        let id1 = try #require(Self.enqueued(start).first)
        #expect(id1.step == 1)
        #expect(start.contains(.enqueue(step: 1, text: "First the parser.", id: id1.id)))
        // Not before step 1 starts: at most one step waits in the queue.
        #expect(scheduler.handle(.recheck, facts: facts) == [])

        let s1 = scheduler.handle(.stepStarted(id1.id), facts: facts)
        let id2 = try #require(Self.enqueued(s1).first)
        #expect(id2.step == 2)
        #expect(scheduler.handle(.stepEnded(id1.id, cancelled: false), facts: facts) == [])

        let s2 = scheduler.handle(.stepStarted(id2.id), facts: facts)
        let id3 = try #require(Self.enqueued(s2).first)
        #expect(id3.step == 3)
        #expect(scheduler.handle(.stepEnded(id2.id, cancelled: false), facts: facts) == [])

        let s3 = scheduler.handle(.stepStarted(id3.id), facts: facts)
        #expect(Self.enqueued(s3).isEmpty, "there is no step 4")
        let end = scheduler.handle(.stepEnded(id3.id, cancelled: false), facts: facts)
        let result = try #require(Self.finishes(end).first)
        #expect(result.completed)
        #expect(result.text == "completed: spoke all 3 steps")
        #expect(!scheduler.isActive)
    }

    @Test("a step's display action travels on its own start, never on its enqueue")
    func displayFiresAtStart() throws {
        var scheduler = PresentationScheduler()
        let facts = Self.facts()
        let start = scheduler.handle(.start(Self.three), facts: facts)
        // Nothing to show yet: step 1 is only queued.
        #expect(!start.contains { if case .stepStarted = $0 { true } else { false } })
        let id1 = try #require(Self.enqueued(start).first?.id)
        let s1 = scheduler.handle(.stepStarted(id1), facts: facts)
        #expect(s1.first == .stepStarted(
            step: 1, of: 3,
            display: .showDiff(path: "Sources/A.swift", lines: LineRange(start: 12, end: 18))))
    }

    /// natter#204 QA (2026-09-28): a step's effective file is its own `file`
    /// or else the script's, and a step with one shows it.
    @Test("a step shows its effective file — its own, else the script's — with its lines if it gives any")
    func displayCommandRules() {
        #expect(Self.three.displayCommand(forStep: 0)
            == .showDiff(path: "Sources/A.swift", lines: LineRange(start: 12, end: 18)))
        #expect(Self.three.displayCommand(forStep: 1)
            == .showDiff(path: "Sources/B.swift", lines: LineRange(start: 40, end: 40)))
        #expect(Self.three.displayCommand(forStep: 2) == .showDiff(path: "Sources/A.swift", lines: nil),
                "a step naming nothing shows the script's file")
        let sayOnly = PresentationScript(file: "x.swift", steps: [PresentationStep(say: "Here is x.")])
        #expect(sayOnly.displayCommand(forStep: 0) == .showDiff(path: "x.swift", lines: nil))
        let noFile = PresentationScript(steps: [PresentationStep(say: "Look.")])
        #expect(noFile.displayCommand(forStep: 0) == nil, "no effective file, nothing to show")
        #expect(noFile.displayCommand(forStep: 5) == nil)
    }

    @Test("a command fires unless it repeats the last one fired: same file and same lines, nil lines included")
    func newDisplayDedup() {
        let a12 = DisplayCommand.showDiff(path: "a.swift", lines: LineRange(start: 1, end: 2))
        let a12Again = DisplayCommand.showDiff(path: "a.swift", lines: LineRange(start: 1, end: 2))
        let a34 = DisplayCommand.showDiff(path: "a.swift", lines: LineRange(start: 3, end: 4))
        let aPlain = DisplayCommand.showDiff(path: "a.swift", lines: nil)
        let b12 = DisplayCommand.showDiff(path: "b.swift", lines: LineRange(start: 1, end: 2))
        #expect(PresentationScheduler.newDisplay(a12, after: nil) == a12, "the first always fires")
        #expect(PresentationScheduler.newDisplay(a12Again, after: a12) == nil)
        #expect(PresentationScheduler.newDisplay(a34, after: a12) == a34, "other lines, same file")
        #expect(PresentationScheduler.newDisplay(aPlain, after: a12) == aPlain, "the highlight cleared")
        #expect(PresentationScheduler.newDisplay(aPlain, after: aPlain) == nil)
        #expect(PresentationScheduler.newDisplay(b12, after: a12) == b12, "same lines, other file")
        #expect(PresentationScheduler.newDisplay(nil, after: a12) == nil)
    }

    @Test("a step that repeats the previous step's file and lines fires no display; a later change fires again")
    func repeatedDisplayIsNotRefired() throws {
        let script = PresentationScript(file: "a.swift", steps: [
            PresentationStep(say: "This function.", lines: LineRange(start: 5, end: 9)),
            PresentationStep(say: "Still this one.", lines: LineRange(start: 5, end: 9)),
            PresentationStep(say: "Same lines, named in full.", file: "a.swift", lines: LineRange(start: 5, end: 9)),
            PresentationStep(say: "And the whole file."),
        ])
        var scheduler = PresentationScheduler()
        let facts = Self.facts()
        var id = try #require(Self.enqueued(scheduler.handle(.start(script), facts: facts)).first?.id)
        var displays: [DisplayCommand?] = []
        for step in 1...4 {
            let effects = scheduler.handle(.stepStarted(id), facts: facts)
            guard case .stepStarted(let number, _, let display)? = effects.first, number == step else {
                Issue.record("expected step \(step) to start, got \(effects)"); return
            }
            displays.append(display)
            if step < 4 { id = try #require(Self.enqueued(effects).first?.id) }
        }
        #expect(displays == [
            .showDiff(path: "a.swift", lines: LineRange(start: 5, end: 9)), nil, nil,
            .showDiff(path: "a.swift", lines: nil),
        ])
    }

    /// INV-PRESENT-no-step-enqueued-during-approval. The discriminating case:
    /// step 1 is playing and step 2 already queued when the ask lands, so step
    /// 2 plays (it was queued before) but step 3 is held at step 2's start,
    /// through every recheck while the ask is pending, and enqueued only once
    /// nothing is pending.
    @Test("no step is enqueued while an approval is pending; the held step is enqueued once nothing is",
          .tags(.security))
    func noStepEnqueuedWhileApprovalPending() throws {
        let begun = started()
        var scheduler = begun.scheduler
        let id1 = try #require(begun.first)
        let s1 = scheduler.handle(.stepStarted(id1), facts: Self.facts())
        let id2 = try #require(Self.enqueued(s1).first?.id)

        // The ask parks. Step 2 was queued before it, so it still starts.
        let pending = Self.facts(pending: true)
        #expect(scheduler.handle(.stepEnded(id1, cancelled: false), facts: pending) == [])
        let s2 = scheduler.handle(.stepStarted(id2), facts: pending)
        #expect(Self.enqueued(s2).isEmpty)
        #expect(s2.contains(.paused(beforeStep: 3, of: 3)))
        #expect(scheduler.isHolding)
        // Held through everything the host can send while the ask is pending.
        for _ in 0..<5 {
            #expect(Self.enqueued(scheduler.handle(.recheck, facts: pending)).isEmpty)
        }
        #expect(Self.enqueued(scheduler.handle(.stepEnded(id2, cancelled: false), facts: pending)).isEmpty)
        #expect(Self.enqueued(scheduler.handle(.recheck, facts: pending)).isEmpty)

        // Answered: the held step goes out, once.
        let resumed = scheduler.handle(.recheck, facts: Self.facts())
        let id3 = try #require(Self.enqueued(resumed).first)
        #expect(id3.step == 3)
        #expect(resumed.first == .resumed(step: 3, of: 3))
        #expect(!scheduler.isHolding)
        #expect(Self.enqueued(scheduler.handle(.recheck, facts: Self.facts())).isEmpty)

        _ = scheduler.handle(.stepStarted(id3.id), facts: Self.facts())
        let end = scheduler.handle(.stepEnded(id3.id, cancelled: false), facts: Self.facts())
        #expect(Self.finishes(end).first?.text == "completed: spoke all 3 steps, paused once for an approval")
    }

    @Test("an approval already pending at the start holds step 1 too", .tags(.security))
    func pendingAtStartHoldsStepOne() throws {
        var scheduler = PresentationScheduler()
        let start = scheduler.handle(.start(Self.three), facts: Self.facts(pending: true))
        #expect(start == [.began(stepCount: 3), .paused(beforeStep: 1, of: 3)])
        #expect(Self.enqueued(scheduler.handle(.recheck, facts: Self.facts(pending: true))).isEmpty)
        let resumed = scheduler.handle(.recheck, facts: Self.facts())
        #expect(Self.enqueued(resumed).map(\.step) == [1])
    }

    @Test("two separate holds are reported as two pauses")
    func twoPauses() throws {
        let begun = started(pending: false)
        var scheduler = begun.scheduler
        let id1 = try #require(begun.first)
        let id2 = try #require(Self.enqueued(scheduler.handle(.stepStarted(id1), facts: Self.facts())).first?.id)
        _ = scheduler.handle(.stepStarted(id2), facts: Self.facts(pending: true))
        let id3 = try #require(Self.enqueued(scheduler.handle(.recheck, facts: Self.facts())).first?.id)
        _ = scheduler.handle(.stepStarted(id3), facts: Self.facts(pending: true))   // nothing left to hold
        let stop = scheduler.handle(.ended(.bargeIn), facts: Self.facts())
        #expect(Self.finishes(stop).first?.text
            == "stopped during step 1 of 3 (barge-in), paused once for an approval")

        var again = started(pending: true).scheduler
        let a1 = try #require(Self.enqueued(again.handle(.recheck, facts: Self.facts())).first?.id)
        _ = again.handle(.stepStarted(a1), facts: Self.facts(pending: true))
        let a2 = try #require(Self.enqueued(again.handle(.recheck, facts: Self.facts())).first?.id)
        _ = again.handle(.stepEnded(a1, cancelled: false), facts: Self.facts())
        _ = again.handle(.stepStarted(a2), facts: Self.facts())
        let end = again.handle(.ended(.turnEnded), facts: Self.facts())
        #expect(Self.finishes(end).first?.text
            == "stopped during step 2 of 3 (turn ended), paused 2 times for approvals")
    }

    @Test("an end the host reports names the first step not heard to the end, and the reason",
          arguments: [
              (PresentationStopReason.bargeIn, "barge-in"),
              (.continuation, "continuation"),
              (.turnEnded, "turn ended"),
              (.sessionEnded, "session ended"),
          ])
    func hostEnds(_ sample: (PresentationStopReason, String)) throws {
        let begun = started()
        var scheduler = begun.scheduler
        let id1 = try #require(begun.first)
        let id2 = try #require(Self.enqueued(scheduler.handle(.stepStarted(id1), facts: Self.facts())).first?.id)
        _ = scheduler.handle(.stepEnded(id1, cancelled: false), facts: Self.facts())
        _ = scheduler.handle(.stepStarted(id2), facts: Self.facts())
        let end = scheduler.handle(.ended(sample.0), facts: Self.facts())
        #expect(Self.finishes(end).map(\.text) == ["stopped during step 2 of 3 (\(sample.1))"])
        // Exactly once: the cancelled end and the drop that follow a barge-in
        // find nothing to finish.
        #expect(scheduler.handle(.stepEnded(id2, cancelled: true), facts: Self.facts()) == [])
        #expect(scheduler.handle(.ended(.sessionEnded), facts: Self.facts()) == [])
        #expect(!scheduler.isActive)
    }

    /// natter#211: what the host's note to the agent is built from. Stopped
    /// while step 2 plays, step 2 had started; stopped after step 1 ended but
    /// before step 2 started, it had not; a completed one reached nowhere.
    @Test("a stopped result says which step it stopped in, whether that step had started, and its say")
    func reachedStep() throws {
        let begun = started()
        var playing = begun.scheduler
        let id1 = try #require(begun.first)
        let id2 = try #require(Self.enqueued(playing.handle(.stepStarted(id1), facts: Self.facts())).first?.id)
        _ = playing.handle(.stepEnded(id1, cancelled: false), facts: Self.facts())
        var between = playing
        _ = playing.handle(.stepStarted(id2), facts: Self.facts())

        let cut = try #require(Self.finishes(playing.handle(.ended(.bargeIn), facts: Self.facts())).first)
        #expect(cut.reached == .init(step: 2, started: true, say: "Then its caller."))
        let gap = try #require(Self.finishes(between.handle(.ended(.bargeIn), facts: Self.facts())).first)
        #expect(gap.text == "stopped during step 2 of 3 (barge-in)")
        #expect(gap.reached == .init(step: 2, started: false, say: "Then its caller."))

        var whole = PresentationScheduler()
        let one = PresentationScript(steps: [PresentationStep(say: "Only this.")])
        let id = try #require(Self.enqueued(whole.handle(.start(one), facts: Self.facts())).first?.id)
        _ = whole.handle(.stepStarted(id), facts: Self.facts())
        let done = try #require(Self.finishes(whole.handle(.stepEnded(id, cancelled: false), facts: Self.facts())).first)
        #expect(done.completed)
        #expect(done.reached == nil)
    }

    @Test("a cancelled end the host did not report first still stops it, as a barge-in")
    func cancelledEndIsABargeIn() throws {
        let begun = started()
        var scheduler = begun.scheduler
        let id1 = try #require(begun.first)
        _ = scheduler.handle(.stepStarted(id1), facts: Self.facts())
        let end = scheduler.handle(.stepEnded(id1, cancelled: true), facts: Self.facts())
        #expect(Self.finishes(end).map(\.text) == ["stopped during step 1 of 3 (barge-in)"])
    }

    @Test("a step the pipeline dropped stops the presentation, naming that step")
    func droppedStepStops() throws {
        let begun = started()
        var scheduler = begun.scheduler
        let id1 = try #require(begun.first)
        let id2 = try #require(Self.enqueued(scheduler.handle(.stepStarted(id1), facts: Self.facts())).first?.id)
        let end = scheduler.handle(.stepDropped(id2), facts: Self.facts())
        #expect(Self.finishes(end).map(\.text) == ["stopped during step 2 of 3 (step 2 could not be spoken)"])
    }

    @Test("the wall-clock cap stops it at 120 s, not before")
    func capStops() throws {
        let begun = started()
        var scheduler = begun.scheduler
        let id1 = try #require(begun.first)
        _ = scheduler.handle(.stepStarted(id1), facts: Self.facts())
        let before = Self.facts(now: Self.t0.addingTimeInterval(PresentationLimits.wallClockCap - 0.25))
        #expect(scheduler.handle(.recheck, facts: before) == [])
        let at = Self.facts(now: Self.t0.addingTimeInterval(PresentationLimits.wallClockCap))
        #expect(Self.finishes(scheduler.handle(.recheck, facts: at)).map(\.text)
            == ["stopped during step 1 of 3 (timed out)"])
    }

    @Test("a second start while one is running is refused and leaves the first untouched")
    func secondStartRefused() throws {
        let begun = started()
        var scheduler = begun.scheduler
        let id1 = try #require(begun.first)
        #expect(scheduler.handle(.start(Self.three), facts: Self.facts()) == [.refused("already presenting")])
        #expect(Self.enqueued(scheduler.handle(.stepStarted(id1), facts: Self.facts())).map(\.step) == [2])
    }

    @Test("a script over a limit is refused before anything is spoken")
    func invalidScriptRefused() {
        var scheduler = PresentationScheduler()
        let nine = PresentationScript(steps: (1...9).map { PresentationStep(say: "Step \($0).") })
        let effects = scheduler.handle(.start(nine), facts: Self.facts())
        guard case .refused(let message)? = effects.first, effects.count == 1 else {
            Issue.record("expected one .refused, got \(effects)"); return
        }
        #expect(message.contains("at most 8 steps"))
        #expect(!scheduler.isActive)
    }

    @Test("a turn epoch that moved stops it at the next enqueue instead of queueing a step the pipeline would drop")
    func movedEpochStops() throws {
        let begun = started()
        var scheduler = begun.scheduler
        let id1 = try #require(begun.first)
        let effects = scheduler.handle(.stepStarted(id1), facts: Self.facts(speechEpoch: 5))
        #expect(Self.enqueued(effects).isEmpty)
        #expect(Self.finishes(effects).map(\.text) == ["stopped during step 1 of 3 (turn ended)"])
    }

    @Test("a start outside a turn ends at once rather than speaking into no turn")
    func startOutsideATurn() {
        var scheduler = PresentationScheduler()
        let effects = scheduler.handle(.start(Self.three), facts: Self.facts(inTurn: false))
        #expect(Self.enqueued(effects).isEmpty)
        #expect(Self.finishes(effects).map(\.text) == ["stopped during step 1 of 3 (turn ended)"])
    }

    @Test("signals for utterances that are not its steps are ignored")
    func foreignIDsIgnored() throws {
        var scheduler = started().scheduler
        let other = SpeechID()
        #expect(scheduler.handle(.stepStarted(other), facts: Self.facts()) == [])
        #expect(scheduler.handle(.stepEnded(other, cancelled: true), facts: Self.facts()) == [])
        #expect(scheduler.handle(.stepDropped(other), facts: Self.facts()) == [])
        #expect(scheduler.isActive)
    }

    @Test("with nothing running, every input is a no-op")
    func idleIsInert() {
        var scheduler = PresentationScheduler()
        let id = SpeechID()
        for input: PresentationInput in [
            .stepStarted(id), .stepEnded(id, cancelled: false), .stepDropped(id), .recheck,
            .ended(.bargeIn),
        ] {
            #expect(scheduler.handle(input, facts: Self.facts()) == [])
        }
    }
}
