import Foundation
import NatterProtocol
import NatterSupport

// ApprovalQueue — the pending-ask state machine, extracted from ChatEngine in
// PR 5.2 (plan §3 Phase 5; the lines named there are 2646–2777, 2101–2141,
// 1599–1621, 2065–2069).
//
// A value type with no clock, no actor, no harness and no audio. Every
// operation takes whatever `now` it needs and returns an ordered
// `[ApprovalEffect]` the caller applies; the engine supplies the four things
// only it can (the harness handle, the cue player, the TTS pipeline, the
// recorder) and keeps the one genuinely unstructured piece, the 0.8 s narration
// race, for the reason recorded at `ChatEngine.narrate`.
//
// Why a value type and an effect list rather than a protocol the engine
// implements: the two properties this module exists to hold are properties of
// the LIST, not of any call site. "Time alone never answers an ask" (natter#81)
// is checkable by driving every time-dependent operation and reading the
// effects; "a fragment of our own announcement is never an answer" is checkable
// by feeding the parser every window of an announcement. Neither is checkable
// through a mock harness, and both were previously only true by inspection of a
// 130-line stretch of a 2,168-line actor.

// MARK: - decisions (natter#81, ADR 0010 §2)

/// How a human answer arrived. The plan calls this `DecisionVia`; the name here
/// is `DecisionSource` so the call site reads `source: .voice` rather than
/// `via: .voice` inside a type already named `DecisionInput`.
///
/// The raw values ARE the flight-recorder vocabulary: `perm allowOnce Bash
/// via=voice` is grepped by `scripts/verify-permission.sh` and pinned in
/// `Tests/NatterTraceTests/Fixtures/legacy-log-vocabulary.txt`, so renaming a
/// case is a probe change, not a refactor.
///
/// Deliberately only the three channels that exist today. `DecisionVia`'s
/// `policy`/`interrupt`/`teardown`/`timeout` cases from plan §D.4 are NOT here:
/// a standing rule and a deny-all are not answers given by a person, and giving
/// them a `DecisionSource` would make `DecisionInput` constructible for them —
/// which is the exact hole natter#81 is. They are `Authority` cases instead.
public enum DecisionSource: String, Sendable, Equatable, CaseIterable, Codable {
    /// A short spoken answer, parsed by `ApprovalVoiceAnswer`.
    case voice
    /// The same words typed into the CLI or the app's text field.
    case typed
    /// The approval card's buttons, or the CLI's y/a/n keys.
    case ui
}

/// The only thing `ApprovalQueue.decide` accepts.
///
/// There is no other way to reach a `.respond` that allows, except a standing
/// "always allow" rule the user created at an earlier ask. So no timer, no
/// default, no error handler and no reconnection replay can produce an approval
/// (natter#81: an approval was accepted that nobody gave). A compiler-checked
/// version of the rule, as ADR 0010 asks for — "a convention does not fail the
/// build, a type does".
///
/// `ClientID` is not here yet: there is one client, in-process, and inventing an
/// id before the transport exists would be a field nothing could be wrong about.
/// It joins this struct in plan 6.1 with the audio lease.
public struct DecisionInput: Sendable, Equatable {
    public let requestID: String
    public let decision: PermissionDecision
    public let source: DecisionSource

    public init(requestID: String, decision: PermissionDecision, source: DecisionSource) {
        self.requestID = requestID
        self.decision = decision
        self.source = source
    }
}

/// One settled ask on its way out of the reducer: what was asked, what was
/// decided, and how the answer arrived.
///
/// The payload of `.decided`, and the whole of what a persistence or audit
/// consumer needs — which is the point (PR 5.2b). Before `.decided` existed, a
/// decision only became visible to the app when the app itself had produced it,
/// so an "always allow" said out loud or typed was never written to
/// `PermissionRuleStore` and was forgotten at the next launch.
///
/// Plan §D.4's wire `ApprovalResolved` carries `id` rather than the whole ask,
/// plus `byClient` and `at`. It carries the ask here because the rule store
/// records `friendlyName` and `inputSummary` alongside the decision; `byClient`
/// waits for a `ClientID` to mean something.
///
/// Since PR 5.4 the wire twin exists as `NatterProtocol.ApprovalResolved`, so the
/// two share a name and a module qualifier tells them apart (the handful of sites
/// that see both spell `NatterProtocol.ApprovalResolved`). They are genuinely two
/// things — this one is what `PermissionRuleStore` records, that one is what every
/// client is told — and they converge when 7.4 splits the rule store out.
public struct ApprovalResolved: Sendable, Equatable {
    public let ask: PermissionAsk
    public let decision: PermissionDecision
    /// How the answer arrived. `allowAlways` is persisted for every one of them
    /// — the rule ADR 0010 §4 states and PR 5.2b finally carries out.
    public let source: DecisionSource

    public init(ask: PermissionAsk, decision: PermissionDecision, source: DecisionSource) {
        self.ask = ask
        self.decision = decision
        self.source = source
    }
}

// MARK: - effects

/// The sound an approval makes. `Earcons.Cue.Approval` by another name, because
/// `Earcons` is in NatterCues — a CLIENT module, which plan §1.2 forbids a
/// server module from importing. The engine maps these one-to-one; the mapping
/// is an exhaustive `switch`, so a case added here fails the build rather than
/// going silent.
public enum ApprovalCue: String, Sendable, Equatable, CaseIterable {
    case requested
    case waiting
    case granted
    case denied
}

/// What authorises a response to the gated agent.
///
/// Every `.respond` effect carries one, and `ApprovalResponse` has no public
/// initialiser — the three factories live beside `ApprovalQueue` in this file
/// and are `fileprivate`. So "which human input allowed this tool to run?" has
/// an answer for every response the queue can possibly emit, and the answer is
/// in the value rather than in the call stack.
public enum ApprovalAuthority: Sendable, Equatable {
    /// A person answered this ask, now, through this channel.
    case user(DecisionSource, PermissionDecision)
    /// A standing "always allow" rule: a person answered an EARLIER ask for this
    /// tool name and asked not to be asked again (`PermissionRuleStore`). Allows,
    /// and can only allow.
    case standingRule
    /// Everything parked was refused together — an interruption, a continuation
    /// repair, or teardown. Denies, and can only deny: "never proceed on timeout,
    /// only deny" (plan §5, ADR 0010 §2).
    case refusedAll(reason: String, message: String)
}

/// One answer to the agent's `can_use_tool`, with the authority for it.
public struct ApprovalResponse: Sendable, Equatable {
    public let requestID: String
    public let authority: ApprovalAuthority

    /// Derived, never stored: there is no initialiser that takes a bare `Bool`,
    /// so a `true` cannot be written without naming what allowed it.
    public var allow: Bool {
        switch authority {
        case .user(_, let decision): return decision.isAllow
        case .standingRule: return true
        case .refusedAll: return false
        }
    }

    /// What the agent is told. Byte-identical to what `ChatEngine.resolve` /
    /// `denyPendingApprovals` passed before the extraction.
    public var message: String? {
        switch authority {
        case .user(_, let decision): return decision.isAllow ? nil : "The user denied this tool."
        case .standingRule: return nil
        case .refusedAll(_, let message): return message
        }
    }

    fileprivate init(requestID: String, authority: ApprovalAuthority) {
        self.requestID = requestID
        self.authority = authority
    }
}

/// What the caller must do, in the order given. Nothing here performs I/O; the
/// engine's `apply(_:)` is the only place an effect becomes an action.
public enum ApprovalEffect: Sendable, Equatable {
    /// Unblock the parked agent turn. The only effect that can let a tool run.
    case respond(ApprovalResponse)
    /// Speak a line. Always `.announcement` today; the type travels so the
    /// engine's voice selection and the mute-tail rule keep their one input.
    case speak(line: String, type: SpeechType)
    /// Play an earcon, subject to the caller's `auditoryCues` setting.
    case cue(ApprovalCue)
    /// Open a transcript turn pair if the conversation has none
    /// (`ChatEngine.appendTurnsIfNeeded`). A separate effect because the
    /// deny-all path deliberately does NOT do this and the other two do —
    /// folding it into `.notice` would have silently changed one of them.
    case openTurn
    /// Append a visible notice line to the transcript.
    case notice(String)
    /// Write one flight-recorder line, verbatim. The text is the probes' API
    /// (`scripts/check-log-vocabulary.sh`), which is why it is built here rather
    /// than reconstructed by the caller.
    case startNarration(PermissionAsk)
    case cancelNarration
    case log(String)
    /// This ask is settled, by this person, through this channel. The hook PR
    /// 5.2b hangs persistence on, so an "always allow" is recorded whichever way
    /// it was answered — the bug the red test in Phase 0.1 was written for.
    ///
    /// Emitted only by `decide(_:)`: a standing rule is already persisted (it is
    /// where the auto-allow came from) and a deny-all is not a decision anyone
    /// made, so neither re-records. Keeps the rule store's history exactly what
    /// it was before — answers people gave — rather than filling it with
    /// machine-made entries.
    case decided(ApprovalResolved)
}

/// What a transcript did to a parked ask.
public enum VoiceAnswerOutcome: Sendable, Equatable {
    /// Nothing is parked; the approval interception does not apply.
    case noPendingAsk
    /// Our own announcement, back through the microphone. Drop the event
    /// entirely — it must neither answer the prompt nor reach the barge-in
    /// branch, which would deny the prompt the app just asked. `log` is non-nil
    /// only for finals: the recognizer emits a volatile per word, and logging
    /// each one buried the trace (9 lines for one sentence, observed).
    case ownAnnouncementEcho(log: String?)
    /// A real answer for the ask at the head of the queue. The caller clears its
    /// recognizer state and hands this straight to `decide(_:)`.
    case answer(DecisionInput)
    /// Not an answer; the utterance belongs to the conversation.
    case notAnAnswer
}

// MARK: - the queue

/// Tool-permission asks parked on the user, oldest first, plus the two pieces of
/// state that protect them: the tool names a standing rule already covers, and
/// the announcement we most recently spoke.
///
/// The agent's turn is blocked on each pending ask, so `pending` is the
/// difference between "waiting for you" and "stuck".
public struct ApprovalQueue: Sendable {
    /// Oldest first. Only the head is ever announced or answered by voice.
    public private(set) var pending: [PermissionAsk] = []

    /// Tools answered with "always allow": seeded from the app's persisted rules
    /// and grown in-session, so the same prompt never repeats. Survives
    /// `reset()` — it is the user's standing intent, not session state.
    public private(set) var alwaysAllowed: Set<String>

    /// The approval announcement we just spoke, normalized, and how long its echo
    /// may still be arriving. The announcement ends in "allow it?", and with AEC
    /// residue the recognizer can hand that phrase straight back (the known
    /// self-barge-in path) — approving on it would let the app approve itself. A
    /// fragment of our own announcement is refused inside this window; a user's
    /// "yes" is unaffected, being absent from it.
    private var announcementEcho: (normalized: String, until: Date)?

    /// Which ask the in-flight narration belongs to, so a newly-announced ask
    /// does not leave the previous one's model call running behind it and a
    /// withdrawn ask takes its narration with it. The `Task` itself stays in the
    /// engine: it is not state, it is a running thing.
    public private(set) var narratingRequestID: String?

    /// How long after an announcement its echo may still be arriving. Was a bare
    /// `6` at ChatEngine.swift:2011. Sized by the observed lag of a FINAL for the
    /// announcement's own audio ("a few seconds after it plays", headless probe),
    /// with room for the recognizer to be slow; a user's answer never matches the
    /// announcement text, so a generous window costs nothing.
    public static let announcementEchoWindow: TimeInterval = 6

    public init(alwaysAllowed: Set<String> = []) {
        self.alwaysAllowed = alwaysAllowed
    }

    // MARK: asks

    /// A new ask from the agent: auto-allowed by a standing rule, or parked.
    public mutating func ask(_ ask: PermissionAsk) -> [ApprovalEffect] {
        // Already granted forever: answer immediately and say so in the
        // transcript, so an auto-approval is never invisible. No cue — the user
        // is not being asked anything, and an earcon for something they need not
        // act on is noise.
        if alwaysAllowed.contains(ask.toolName) {
            return [
                .respond(ApprovalResponse(requestID: ask.requestID, authority: .standingRule)),
                .log("perm auto-allow \(ask.toolName)"),
                .openTurn,
                .notice("[\(ask.friendlyName) — allowed automatically]"),
            ]
        }
        pending.append(ask)
        var effects: [ApprovalEffect] = [.cue(.requested)]
        // Only the first pending ask is announced: a burst of parallel tool calls
        // must not turn into a burst of speech, and an ask queued behind the one
        // on screen must not restart the hold already counting for it. (That
        // re-arm lives in `narrationResult`, which runs when the question is
        // actually queued rather than merely started.)
        if pending.count == 1 {
            effects += startNarration(for: ask)
        }
        return effects
    }

    /// The agent withdrew an ask (its turn was interrupted). Drop it —
    /// responding to a withdrawn id is a no-op on its side anyway.
    public mutating func cancelled(requestID: String) -> [ApprovalEffect] {
        pending.removeAll { $0.requestID == requestID }
        // Its narration goes with it, and only its own: nothing else would stop
        // it, because this path can empty `pending` and `denyAll` — the only
        // other cancel site, including at teardown — returns early when the list
        // is already empty.
        guard narratingRequestID == requestID else { return [] }
        narratingRequestID = nil
        return [.cancelNarration]
    }

    // MARK: decisions

    /// Answers one ask. The only way to an approval, besides a standing rule.
    public mutating func decide(_ input: DecisionInput) -> [ApprovalEffect] {
        // A stale id (double click, a card the agent already withdrew) is simply
        // not found — never an error.
        guard let ask = pending.first(where: { $0.requestID == input.requestID }) else {
            return [.log("perm decision for unknown id [\(input.requestID.prefix(8))] ignored")]
        }
        let decision = input.decision
        pending.removeAll { $0.requestID == ask.requestID }
        if decision == .allowAlways { alwaysAllowed.insert(ask.toolName) }
        var effects: [ApprovalEffect] = [
            // Before the respond() round trip: eyes-free, the confirmation is the
            // answer landing, and it has to follow the user's "yes" immediately
            // enough to read as a response to it. Approved and denied are
            // deliberately different sounds — "did it register" and "which way
            // did it go" are the same question when you can't see the card.
            .cue(decision.isAllow ? .granted : .denied),
            .respond(ApprovalResponse(
                requestID: ask.requestID, authority: .user(input.source, decision)
            )),
            .log("perm \(decision.rawValue) \(ask.toolName) via=\(input.source.rawValue)"),
            .decided(ApprovalResolved(ask: ask, decision: decision, source: input.source)),
            .openTurn,
            .notice("[\(ask.friendlyName) — \(decision.displayName.lowercased())]"),
        ]
        // The next queued ask (parallel tool calls) gets its own announcement.
        if let next = pending.first {
            effects += startNarration(for: next)
        }
        return effects
    }

    /// Refuses everything still parked, so the agent is never left waiting — and
    /// a resumed session has no dangling tool_use. Used by barge-in, continuation
    /// repair, and teardown.
    ///
    /// `note` is nil only at teardown, where the transcript is about to be
    /// settled and a trailing notice would be noise. Everywhere else the user
    /// must be able to see that their interruption also refused a tool — a
    /// silently-dropped prompt looks like the app forgot the question.
    public mutating func denyAll(reason: String, message: String, note: String?) -> [ApprovalEffect] {
        guard !pending.isEmpty else { return [] }
        var effects: [ApprovalEffect] = [.log("perm deny-all (\(reason)) n=\(pending.count)")]
        // Once for the batch, not per ask, and on exactly the condition the
        // visible note uses: an interruption that also refused a tool must not be
        // silent, but teardown (note == nil) has no one left to tell.
        if note != nil { effects.append(.cue(.denied)) }
        for ask in pending {
            effects.append(.respond(ApprovalResponse(
                requestID: ask.requestID,
                authority: .refusedAll(reason: reason, message: message)
            )))
            if let note { effects.append(.notice("[\(ask.friendlyName) — denied (\(note))]")) }
        }
        pending.removeAll()
        announcementEcho = nil
        // Nothing is left to announce. `narrationResult` would refuse anyway (its
        // ask is gone), but a model call still running for a question no one will
        // be asked is pure waste.
        if narratingRequestID != nil {
            narratingRequestID = nil
            effects.append(.cancelNarration)
        }
        return effects
    }

    // MARK: voice and typed answers

    /// Classifies a transcript against the parked asks. Non-mutating on purpose:
    /// this cannot settle anything, it can only report that the caller has a
    /// `DecisionInput` to hand to `decide(_:)`. One of the two halves of "time
    /// alone never answers an ask" — the other is that `ApprovalResponse` has no
    /// public initialiser.
    ///
    /// `isFinal` is a parameter rather than a `finalText:` label because the
    /// own-announcement echo must be dropped for VOLATILES too: a volatile of our
    /// own voice that reached the barge-in branch would cancel the announcement
    /// the app is waiting on an answer to.
    public func voiceAnswer(
        text: String, isFinal: Bool, now: Date, speaking: Bool
    ) -> VoiceAnswerOutcome {
        guard !pending.isEmpty else { return .noPendingAsk }
        if isOwnAnnouncementEcho(text, now: now) {
            return .ownAnnouncementEcho(
                log: isFinal ? "perm own-announcement echo dropped: \(String(text.prefix(40)))" : nil
            )
        }
        // Finals only, and never while our own voice is playing: a "yes" heard
        // under the announcement is either the announcement or a user who cannot
        // yet have heard the question.
        guard isFinal, !speaking, let answer = ApprovalVoiceAnswer.parse(text) else {
            return .notAnAnswer
        }
        return .answer(DecisionInput(
            requestID: pending[0].requestID, decision: answer.decision, source: .voice
        ))
    }

    /// A typed line, which has no echo risk: the same word tables, the head of
    /// the queue, `source: .typed`. nil when the line is not an answer and
    /// belongs to the conversation.
    public func typedAnswer(_ text: String) -> DecisionInput? {
        guard let ask = pending.first, let answer = ApprovalVoiceAnswer.parse(text) else {
            return nil
        }
        return DecisionInput(requestID: ask.requestID, decision: answer.decision, source: .typed)
    }

    private func isOwnAnnouncementEcho(_ text: String, now: Date) -> Bool {
        guard let echo = announcementEcho, now < echo.until else { return false }
        let candidate = SpokenText.normalizedForComparison(text)
        return !candidate.isEmpty && echo.normalized.contains(candidate)
    }

    // MARK: announcing

    private mutating func startNarration(for ask: PermissionAsk) -> [ApprovalEffect] {
        var effects: [ApprovalEffect] = []
        if narratingRequestID != nil { effects.append(.cancelNarration) }
        narratingRequestID = ask.requestID
        effects.append(.startNarration(ask))
        return effects
    }

    /// The narration race finished (with a phrase, or with nothing in time).
    /// Composes the announcement and remembers what was said so the recognizer
    /// cannot feed it back to us as an answer.
    ///
    /// `phrase`, not `line`: the line is composed HERE, by
    /// `spokenAnnouncement(object:)`, which is the only producer of a spoken
    /// announcement (ADR 0010 §1). A caller that passed a finished line in would
    /// be a second producer, and #46 is what a second producer costs.
    public mutating func narrationResult(
        requestID: String, phrase: String?, now: Date
    ) -> [ApprovalEffect] {
        if narratingRequestID == requestID { narratingRequestID = nil }
        // The narrator's head start is time the user can act in: a spoken "yes",
        // a click, a withdrawn request and a barge-in all land through the same
        // actor. Asking about an ask that is no longer the one in front of the
        // user is worse than not asking at all.
        guard let ask = pending.first, ask.requestID == requestID else {
            return [.log("perm narrate dropped (ask gone) [\(requestID.prefix(8))]")]
        }
        let line = ask.spokenAnnouncement(object: phrase)
        announcementSpoken(line: line, now: now)
        return [
            .log("perm narrate \(phrase == nil ? "template" : "model") \(line)"),
            .speak(line: line, type: .announcement),
        ]
    }

    /// Opens the echo window for a line we are about to speak. Called by
    /// `narrationResult`; public so the window is a named, directly testable
    /// operation rather than a side effect of one.
    public mutating func announcementSpoken(line: String, now: Date) {
        announcementEcho = (
            SpokenText.normalizedForComparison(line),
            now.addingTimeInterval(Self.announcementEchoWindow)
        )
    }

    // MARK: teardown

    /// Session state back to empty. `alwaysAllowed` deliberately survives: it is
    /// seeded from the persisted rules and from decisions the user made, and
    /// `ChatEngine.stopInternal` never cleared it either.
    ///
    /// Assumes the caller has already refused what was parked (`denyAll`), which
    /// is the order `stopInternal` uses: answer the agent, then forget.
    public mutating func reset() {
        pending.removeAll()
        announcementEcho = nil
        narratingRequestID = nil
    }
}
