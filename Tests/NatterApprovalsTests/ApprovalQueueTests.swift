import Foundation
import NatterProtocol
import Testing
@testable import NatterApprovals

/// `ApprovalQueue` (PR 5.2): the pending-ask state machine that used to be ~130
/// lines spread through a 2,168-line actor. Every property natter#46 and
/// natter#81 are about is a property of the returned effect LIST, which is why
/// the extraction is what makes them testable at all — none of these could be
/// written against the engine without a subprocess, a clock and a microphone.
struct ApprovalQueueTests {
    static func makeAsk(
        _ requestID: String = "req_1",
        tool: String = "Bash",
        argument: String = "git status"
    ) -> PermissionAsk {
        PermissionAsk(
            requestID: requestID, toolName: tool, displayName: tool,
            inputSummary: argument, rawArgument: argument
        )
    }

    static let t0 = Date(timeIntervalSince1970: 1_000_000)

    /// Every `.respond` in a list, for the "who allowed this" assertions.
    static func responses(_ effects: [ApprovalEffect]) -> [ApprovalResponse] {
        effects.compactMap { if case .respond(let r) = $0 { return r } else { return nil } }
    }

    static func logs(_ effects: [ApprovalEffect]) -> [String] {
        effects.compactMap { if case .log(let line) = $0 { return line } else { return nil } }
    }

    static func cues(_ effects: [ApprovalEffect]) -> [ApprovalCue] {
        effects.compactMap { if case .cue(let c) = $0 { return c } else { return nil } }
    }

    // MARK: - natter#81: no decision without an input

    /// The property ADR 0010 §2 exists for, and the one the reducer has to carry
    /// because the compiler can only carry half of it.
    ///
    /// The compiler's half: `ApprovalResponse.init` is `fileprivate`, so the only
    /// three values that can ever appear in a `.respond` are the ones built in
    /// ApprovalQueue.swift — from a `DecisionInput`, from a standing rule, or
    /// from a `denyAll`. There is no initialiser taking a bare `allow: Bool`.
    ///
    /// This test's half: drive every time-dependent and text-dependent operation
    /// the queue has, over a long stretch of clock, and assert that not one
    /// `.respond` comes out. A timer, a default, an expiring echo window or a
    /// narration that finishes late cannot answer an ask.
    @Test("time alone never answers an ask", .tags(.security))
    func timeAloneNeverAnswers() {
        var queue = ApprovalQueue()
        var effects = queue.ask(Self.makeAsk())
        #expect(Self.responses(effects).isEmpty)

        // 10 minutes of everything that is not a decision.
        for step in 0...600 {
            let now = Self.t0.addingTimeInterval(Double(step))
            var produced: [ApprovalEffect] = []
            // The narration landing, repeatedly, with and without a phrase.
            produced += queue.narrationResult(
                requestID: "req_1", phrase: step.isMultiple(of: 2) ? nil : "check the repository",
                now: now
            )
            // Transcripts: an affirmative, our own announcement, ordinary speech,
            // as finals and as volatiles, while speaking and while not.
            for text in ["yes", "always allow", "no", "The agent wants to run git status. Allow it?", "hello there"] {
                for isFinal in [true, false] {
                    for speaking in [true, false] {
                        let outcome = queue.voiceAnswer(
                            text: text, isFinal: isFinal, now: now, speaking: speaking
                        )
                        // An answer is REPORTED — that is the point — but
                        // reporting produces no effect, and nothing here calls
                        // `decide`.
                        if case .answer = outcome { continue }
                    }
                }
            }
            queue.announcementSpoken(line: "The agent wants to run git status. Allow it?", now: now)
            produced += queue.cancelled(requestID: "some-other-id")
            #expect(Self.responses(produced).isEmpty,
                    "a response appeared with no DecisionInput at t+\(step)")
            effects += produced
        }
        // The ask is still parked after all of that: nothing resolved it.
        #expect(queue.pending.map(\.requestID) == ["req_1"])
        #expect(queue.alwaysAllowed.isEmpty)
    }

    /// The other half of the type-level rule, read off the three authorities the
    /// queue can mint: a refusal can never allow, and a user decision allows
    /// exactly when the decision does.
    @Test("a refusal can never allow, and a user response follows its decision", .tags(.security))
    func authorityDeterminesAllow() throws {
        for decision in [PermissionDecision.allowOnce, .allowAlways, .deny] {
            for source in DecisionSource.allCases {
                var queue = ApprovalQueue()
                _ = queue.ask(Self.makeAsk())
                let effects = queue.decide(
                    DecisionInput(requestID: "req_1", decision: decision, source: source)
                )
                #expect(Self.responses(effects).count == 1)
                let response = try #require(Self.responses(effects).first)
                #expect(response.allow == decision.isAllow)
                #expect(response.authority == .user(source, decision))
                #expect(response.message == (decision.isAllow ? nil : "The user denied this tool."))
            }
        }
        var queue = ApprovalQueue()
        _ = queue.ask(Self.makeAsk())
        let refused = Self.responses(queue.denyAll(
            reason: "barge-in", message: "Interrupted by the user.", note: "interrupted"
        ))
        #expect(refused.count == 1)
        #expect(refused[0].allow == false)
        #expect(refused[0].message == "Interrupted by the user.")
    }

    // MARK: - natter#46 / the own-announcement echo

    /// Our own voice, back through the microphone, must never answer our own
    /// question — the app approving itself. Every window of consecutive words in
    /// the announcement is tried, because the recognizer hands back fragments,
    /// not the whole sentence; `"allow it"` is the canary, being both a genuine
    /// affirmative and the last two words of every announcement there is.
    @Test("a fragment of our own announcement is never an answer", .tags(.security))
    func everyAnnouncementWindowIsRefused() throws {
        var queue = ApprovalQueue()
        _ = queue.ask(Self.makeAsk(tool: "Bash", argument: "rm -rf build"))
        let announced = queue.narrationResult(requestID: "req_1", phrase: nil, now: Self.t0)
        let spoken = try #require(announced.compactMap { effect -> String? in
            if case .speak(let line, _) = effect { return line } else { return nil }
        }.first)
        let words = spoken.split(separator: " ").map(String.init)
        #expect(words.count > 4)

        var canarySeen = false
        let inWindow = Self.t0.addingTimeInterval(1)
        for start in words.indices {
            for end in (start + 1)...words.count {
                let fragment = words[start..<end].joined(separator: " ")
                if fragment.lowercased().hasPrefix("allow it") { canarySeen = true }
                let outcome = queue.voiceAnswer(
                    text: fragment, isFinal: true, now: inWindow, speaking: false
                )
                guard case .ownAnnouncementEcho = outcome else {
                    Issue.record("fragment '\(fragment)' was not refused: \(outcome)")
                    continue
                }
            }
        }
        #expect(canarySeen, "the corpus must contain the 'allow it' canary")

        // A real answer is unaffected — it is absent from the announcement.
        #expect(queue.voiceAnswer(text: "yes", isFinal: true, now: inWindow, speaking: false)
                == .answer(DecisionInput(requestID: "req_1", decision: .allowOnce, source: .voice)))

        // And once the window has passed, "allow it" is an answer again: the
        // window is the guard, not the word list (checklist question 7).
        let afterWindow = Self.t0.addingTimeInterval(ApprovalQueue.announcementEchoWindow + 0.001)
        #expect(queue.voiceAnswer(text: "allow it", isFinal: true, now: afterWindow, speaking: false)
                == .answer(DecisionInput(requestID: "req_1", decision: .allowOnce, source: .voice)))
    }

    @Test("a volatile echo is dropped silently, a final echo is logged once", .tags(.security))
    func echoLoggingIsFinalsOnly() {
        var queue = ApprovalQueue()
        _ = queue.ask(Self.makeAsk())
        _ = queue.narrationResult(requestID: "req_1", phrase: nil, now: Self.t0)
        let now = Self.t0.addingTimeInterval(1)
        #expect(queue.voiceAnswer(text: "allow it", isFinal: false, now: now, speaking: false)
                == .ownAnnouncementEcho(log: nil))
        #expect(queue.voiceAnswer(text: "allow it", isFinal: true, now: now, speaking: false)
                == .ownAnnouncementEcho(log: "perm own-announcement echo dropped: allow it"))
    }

    @Test("a spoken yes while speaking is not an answer", .tags(.security))
    func yesWhileSpeakingIsNotAnAnswer() {
        var queue = ApprovalQueue()
        _ = queue.ask(Self.makeAsk())
        // No echo window open, so the only thing refusing this is `speaking`:
        // either it is our own voice, or it is a user who cannot have heard the
        // question yet.
        for text in ["yes", "always", "no", "go ahead"] {
            #expect(queue.voiceAnswer(text: text, isFinal: true, now: Self.t0, speaking: true)
                    == .notAnAnswer)
            #expect(queue.voiceAnswer(text: text, isFinal: true, now: Self.t0, speaking: false)
                    != .notAnAnswer)
        }
    }

    @Test("only a final can be an answer", .tags(.security))
    func volatilesAreNeverAnswers() {
        var queue = ApprovalQueue()
        _ = queue.ask(Self.makeAsk())
        #expect(queue.voiceAnswer(text: "yes", isFinal: false, now: Self.t0, speaking: false)
                == .notAnAnswer)
    }

    @Test("with nothing parked, the approval interception does not apply")
    func noPendingAskShortCircuits() {
        let queue = ApprovalQueue()
        #expect(queue.voiceAnswer(text: "yes", isFinal: true, now: Self.t0, speaking: false)
                == .noPendingAsk)
        #expect(queue.typedAnswer("yes") == nil)
    }

    // MARK: - deny-all

    @Test("an interrupt refuses every parked ask exactly once", .tags(.security))
    func denyAllRefusesEachAskOnce() {
        var queue = ApprovalQueue()
        _ = queue.ask(Self.makeAsk("a"))
        _ = queue.ask(Self.makeAsk("b", tool: "Write"))
        _ = queue.ask(Self.makeAsk("c", tool: "Read"))
        let effects = queue.denyAll(
            reason: "barge-in", message: "Interrupted by the user.", note: "interrupted"
        )
        let refused = Self.responses(effects)
        #expect(refused.map(\.requestID) == ["a", "b", "c"])
        #expect(refused.allSatisfy { $0.allow == false })
        #expect(Self.logs(effects) == ["perm deny-all (barge-in) n=3"])
        // One cue for the batch, not one per ask.
        #expect(Self.cues(effects) == [.denied])
        #expect(queue.pending.isEmpty)

        // Exactly once: a second deny-all refuses nothing, because nothing is
        // parked — the guard that keeps teardown from double-responding.
        #expect(queue.denyAll(reason: "engine stop", message: "m", note: nil).isEmpty)
    }

    @Test("teardown refuses silently: no cue, no notice", .tags(.security))
    func denyAllAtTeardownIsSilent() {
        var queue = ApprovalQueue()
        _ = queue.ask(Self.makeAsk())
        let effects = queue.denyAll(
            reason: "engine stop",
            message: "The conversation ended before the user answered.",
            note: nil
        )
        #expect(Self.cues(effects).isEmpty)
        #expect(!effects.contains { if case .notice = $0 { return true } else { return false } })
        #expect(Self.responses(effects).map(\.message)
                == ["The conversation ended before the user answered."])
    }

    @Test("deny-all cancels a narration for an ask nobody will be asked")
    func denyAllCancelsNarration() {
        var queue = ApprovalQueue()
        _ = queue.ask(Self.makeAsk())
        #expect(queue.narratingRequestID == "req_1")
        let effects = queue.denyAll(reason: "barge-in", message: "m", note: "interrupted")
        #expect(effects.contains(.cancelNarration))
        #expect(queue.narratingRequestID == nil)
    }

    // MARK: - identity and idempotency

    @Test("an unknown or already-resolved id is a no-op", .tags(.security))
    func unknownIdIsANoOp() {
        var queue = ApprovalQueue()
        _ = queue.ask(Self.makeAsk("req_1"))
        // Never-seen id.
        let unknown = queue.decide(
            DecisionInput(requestID: "nope", decision: .allowAlways, source: .ui)
        )
        #expect(Self.responses(unknown).isEmpty)
        #expect(Self.logs(unknown) == ["perm decision for unknown id [nope] ignored"])
        #expect(queue.alwaysAllowed.isEmpty, "an unknown id must not create a standing rule")

        // Resolved once…
        #expect(Self.responses(queue.decide(
            DecisionInput(requestID: "req_1", decision: .allowOnce, source: .ui)
        )).count == 1)
        // …and the second answer for the same id responds to nothing. A double
        // click cannot answer the NEXT ask by accident.
        let again = queue.decide(
            DecisionInput(requestID: "req_1", decision: .deny, source: .ui)
        )
        #expect(Self.responses(again).isEmpty)
    }

    @Test("a decision answers the ask it names, not the head of the queue", .tags(.security))
    func decisionAppliesToItsOwnAsk() {
        var queue = ApprovalQueue()
        let head = Self.makeAsk("a")
        _ = queue.ask(head)
        _ = queue.ask(Self.makeAsk("b", tool: "Write"))
        let effects = queue.decide(DecisionInput(requestID: "b", decision: .deny, source: .ui))
        #expect(Self.responses(effects).map(\.requestID) == ["b"])
        #expect(queue.pending.map(\.requestID) == ["a"])
        // Characterising, not endorsing: answering a non-head ask re-announces
        // whatever is now at the head, even when that is the ask already being
        // narrated — so "a" gets its narration cancelled and restarted. This is
        // what `ChatEngine.resolve`'s `if let next = pendingApprovals.first
        // { announce(next) }` did before the extraction, and it is unreachable in
        // the app today (the card only ever offers the head), so it is preserved
        // rather than fixed. If a future UI lets a queued ask be answered
        // directly, this is the line to revisit.
        #expect(effects.contains(.cancelNarration))
        #expect(effects.contains(.startNarration(head)))
        #expect(queue.narratingRequestID == "a")
    }

    @Test("cancelling an ask takes its narration and nothing else's")
    func cancelTakesOnlyItsOwnNarration() {
        var queue = ApprovalQueue()
        _ = queue.ask(Self.makeAsk("a"))
        _ = queue.ask(Self.makeAsk("b", tool: "Write"))
        // "a" is the one being narrated; cancelling "b" must not stop it.
        #expect(queue.cancelled(requestID: "b").isEmpty)
        #expect(queue.narratingRequestID == "a")
        #expect(queue.pending.map(\.requestID) == ["a"])
        #expect(queue.cancelled(requestID: "a") == [.cancelNarration])
        #expect(queue.narratingRequestID == nil)
        #expect(queue.pending.isEmpty)
    }

    // MARK: - always-allow

    @Test("always-allow grows the set and emits .decided for every source", .tags(.security))
    func allowAlwaysRecordsForEverySource() {
        for source in DecisionSource.allCases {
            var queue = ApprovalQueue()
            let ask = Self.makeAsk(tool: "Bash")
            _ = queue.ask(ask)
            let effects = queue.decide(
                DecisionInput(requestID: ask.requestID, decision: .allowAlways, source: source)
            )
            #expect(queue.alwaysAllowed == ["Bash"], "set did not grow for \(source)")
            #expect(effects.contains(.decided(
                        ApprovalResolved(ask: ask, decision: .allowAlways, source: source))),
                    ".decided missing for \(source) — PR 5.2b's persistence hook")
            #expect(Self.logs(effects) == ["perm allowAlways Bash via=\(source.rawValue)"])
        }
    }

    @Test("every decision emits .decided, not only allowAlways")
    func decidedIsEmittedForEveryDecision() {
        for decision in [PermissionDecision.allowOnce, .allowAlways, .deny] {
            var queue = ApprovalQueue()
            let ask = Self.makeAsk()
            _ = queue.ask(ask)
            let effects = queue.decide(
                DecisionInput(requestID: ask.requestID, decision: decision, source: .voice)
            )
            #expect(effects.contains(.decided(
                        ApprovalResolved(ask: ask, decision: decision, source: .voice))))
        }
    }

    @Test("the standing rule keys on the tool name only and auto-allows the next ask", .tags(.security))
    func standingRuleKeysOnToolName() {
        var queue = ApprovalQueue()
        _ = queue.ask(Self.makeAsk("a", tool: "Bash", argument: "git status"))
        _ = queue.decide(DecisionInput(requestID: "a", decision: .allowAlways, source: .voice))
        // A DIFFERENT argument for the same tool is covered; a different tool is
        // not. The rule is never keyed on anything the agent chose.
        let effects = queue.ask(Self.makeAsk("b", tool: "Bash", argument: "rm -rf /"))
        #expect(Self.responses(effects).map(\.authority) == [.standingRule])
        #expect(queue.pending.isEmpty)
        let other = queue.ask(Self.makeAsk("c", tool: "Write", argument: "/tmp/x"))
        #expect(Self.responses(other).isEmpty)
        #expect(queue.pending.map(\.requestID) == ["c"])
    }

    @Test("auto-allow responds, notices and logs — and plays no cue")
    func autoAllowShape() {
        var queue = ApprovalQueue(alwaysAllowed: ["Bash"])
        let effects = queue.ask(Self.makeAsk(tool: "Bash"))
        #expect(effects == [
            .respond(Self.responses(effects)[0]),
            .log("perm auto-allow Bash"),
            .openTurn,
            .notice("[Bash — allowed automatically]"),
        ])
        #expect(Self.responses(effects)[0].allow == true)
        #expect(Self.cues(effects).isEmpty, "an auto-allow asks the user nothing; a cue would be noise")
        // Not a decision anyone just made, so nothing to persist again.
        #expect(!effects.contains { if case .decided = $0 { return true } else { return false } })
    }

    // MARK: - effect order

    /// The ordering the engine's eyes-free confirmation depends on: the cue is
    /// the acknowledgement of the user's "yes", so it must not wait for the
    /// subprocess round trip.
    @Test("the granted/denied cue is emitted before the response")
    func cuePrecedesRespond() {
        for decision in [PermissionDecision.allowOnce, .deny] {
            var queue = ApprovalQueue()
            _ = queue.ask(Self.makeAsk())
            let effects = queue.decide(
                DecisionInput(requestID: "req_1", decision: decision, source: .voice)
            )
            let cueIndex = effects.firstIndex { if case .cue = $0 { return true } else { return false } }
            let respondIndex = effects.firstIndex { if case .respond = $0 { return true } else { return false } }
            #expect(cueIndex != nil && respondIndex != nil)
            #expect((cueIndex ?? 1) < (respondIndex ?? 0))
            #expect(Self.cues(effects) == [decision.isAllow ? .granted : .denied])
        }
    }

    @Test("only the first parked ask is announced; the next one waits its turn")
    func onlyTheHeadIsAnnounced() {
        var queue = ApprovalQueue()
        let first = Self.makeAsk("a")
        let second = Self.makeAsk("b", tool: "Write")
        #expect(queue.ask(first) == [.cue(.requested), .startNarration(first)])
        #expect(queue.ask(second) == [.cue(.requested)])
        // Answering the head hands the announcement to the next.
        let effects = queue.decide(DecisionInput(requestID: "a", decision: .allowOnce, source: .ui))
        #expect(effects.contains(.startNarration(second)))
        #expect(queue.narratingRequestID == "b")
    }

    @Test("a narration that lands after its ask is gone is dropped, not spoken")
    func lateNarrationIsDropped() {
        var queue = ApprovalQueue()
        _ = queue.ask(Self.makeAsk("abcdef123456"))
        _ = queue.decide(DecisionInput(requestID: "abcdef123456", decision: .deny, source: .ui))
        let effects = queue.narrationResult(
            requestID: "abcdef123456", phrase: "check the repository", now: Self.t0
        )
        #expect(effects == [.log("perm narrate dropped (ask gone) [abcdef12]")])
    }

    @Test("the narration result says which layer spoke, and the line is the phrasing's")
    func narrationResultShape() {
        var queue = ApprovalQueue()
        let ask = Self.makeAsk(tool: "Bash", argument: "git status")
        _ = queue.ask(ask)
        let template = queue.narrationResult(requestID: "req_1", phrase: nil, now: Self.t0)
        #expect(template == [
            .log("perm narrate template \(ask.spokenAnnouncement)"),
            .speak(line: ask.spokenAnnouncement, type: .announcement),
        ])
        let narrated = queue.narrationResult(
            requestID: "req_1", phrase: "check the repository", now: Self.t0
        )
        let expected = ask.spokenAnnouncement(object: "check the repository")
        #expect(narrated == [
            .log("perm narrate model \(expected)"),
            .speak(line: expected, type: .announcement),
        ])
    }

    // MARK: - reset

    @Test("reset clears the session but keeps the user's standing rules")
    func resetKeepsStandingRules() {
        var queue = ApprovalQueue(alwaysAllowed: ["Read"])
        _ = queue.ask(Self.makeAsk())
        _ = queue.decide(DecisionInput(requestID: "req_1", decision: .allowAlways, source: .ui))
        _ = queue.ask(Self.makeAsk("b", tool: "Write"))
        _ = queue.narrationResult(requestID: "b", phrase: nil, now: Self.t0)
        queue.reset()
        #expect(queue.pending.isEmpty)
        #expect(queue.narratingRequestID == nil)
        #expect(queue.alwaysAllowed == ["Read", "Bash"])
        // The echo window went with it: nothing was spoken by this session.
        #expect(queue.voiceAnswer(text: "yes", isFinal: true, now: Self.t0, speaking: false)
                == .noPendingAsk)
    }

    // MARK: - typed answers

    @Test("a typed answer uses the same tables and is sourced .typed")
    func typedAnswerShape() {
        var queue = ApprovalQueue()
        _ = queue.ask(Self.makeAsk())
        #expect(queue.typedAnswer("always allow")
                == DecisionInput(requestID: "req_1", decision: .allowAlways, source: .typed))
        #expect(queue.typedAnswer("n") == nil)
        #expect(queue.typedAnswer("yes, but first let me check") == nil)
        // No echo rule on the typed path: nobody's microphone is involved.
        _ = queue.narrationResult(requestID: "req_1", phrase: nil, now: Self.t0)
        #expect(queue.typedAnswer("allow it")
                == DecisionInput(requestID: "req_1", decision: .allowOnce, source: .typed))
    }

    @Test("DecisionSource raw values are the flight recorder's via= vocabulary", .tags(.security))
    func decisionSourceRawValues() {
        // `perm allowOnce Bash via=voice` is read out of the JSONL trace by
        // verify-permission.sh (scripts/lib/trace.sh): renaming a case is a
        // probe change, not a refactor.
        #expect(DecisionSource.allCases.map(\.rawValue) == ["voice", "typed", "ui"])
    }
}
