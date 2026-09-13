import Foundation
import NatterSupport

/// Client side. Pure textual utterance assembly, moved verbatim out of
/// `ChatEngine` (plan §3 PR 3.2): dedup of re-delivered recognizer finals,
/// the backchannel set, the gated-tail duplicate test, `takeUtterance`, the
/// `pendingSpeechText` derivation, and the continuation restore of
/// `lastSentFinals`. No behaviour change — every method below is the
/// engine's old private function or inline block with `finals`/`volatileText`
/// etc. read from `self` instead of the actor.
///
/// `ChatEngine.handle(_:)` keeps the interception order (approval answer →
/// backchannel → gated tail → barge-in) and the ordering of calls into this
/// struct exactly as it was; this type only supplies the predicates and the
/// state each step reads or writes.
///
/// `lastActivity` moved in with `finals`/`volatileText`: every write site but
/// one is on the text side (a transcript event's dedup-compared text change,
/// `sendUtterance`, `openMic`, `claudeTurnDone`) — the exception is
/// `spokenEnd`, which also touches it because a turn's speech finishing is
/// itself "activity". It is read back by the (VoiceGate/3.3) endpoint
/// arbiter as `textIdle`, but nothing about ITS OWN update logic needs mic
/// levels or calibration, so it stays with the text state whose changes it
/// is timing.
public struct UtteranceAssembler: Sendable {
    /// Finalized recognizer segments not yet sent, oldest first.
    public var finals: [String] = []
    /// The in-flight (not yet finalized) recognizer tail, shown but not sent.
    public var volatileText: String = ""
    /// Last time accumulated text meaningfully changed (see `accumulate`) or
    /// a turn/utterance boundary was crossed — the "how long has the user
    /// been silent" clock the endpoint arbiter reads as `textIdle`.
    public var lastActivity: Date
    /// The utterance last handed to `sendUtterance`, kept so a resumed
    /// thought before any reply audio is heard can reclaim it (continuation).
    public var lastSentUtterance: String = ""
    /// The segments (pre-join) behind `lastSentUtterance` — restored verbatim
    /// on continuation so the recognizer's extended re-emission of the last
    /// segment still matches the dedup's prefix check instead of duplicating
    /// words.
    public var lastSentFinals: [String] = []

    public init(now: Date) {
        self.lastActivity = now
    }

    // MARK: - dedup

    /// Lowercased alphanumerics only, so "Hello.text," and "hello text" compare equal.
    ///
    /// The body moved to `NatterSupport.SpokenText.normalizedForComparison` in PR
    /// 5.2: `ApprovalQueue`'s own-announcement echo window needs the same
    /// comparison, and a server module may not import this client one — see that
    /// file for why a second copy was the wrong answer. This spelling stays
    /// because every call site and test in this module uses it.
    public static func dedupNormalize(_ text: String) -> String {
        SpokenText.normalizedForComparison(text)
    }

    /// Pure hesitation fillers, stripped before prefix comparison — the
    /// recognizer's re-recognition of the same audio freely inserts or drops
    /// them ("Okay, now, uh, it seems" vs "Okay, now it seems"), and a single
    /// insertion inside the first four words defeated the exact-match
    /// re-emission detector, welding duplicate clauses into the utterance
    /// (audited against a real trace).
    private static let fillerWords: Set<String> = ["uh", "um", "uhm", "erm", "er", "eh", "ah"]

    public static func dedupWords(_ text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { !fillerWords.contains($0) }
    }

    /// `finals` with `text` merged in (replacing, dropping or appending). A
    /// new final whose leading words substantially match the previous
    /// segment (4+ identical words after filler-stripping, or the whole
    /// previous segment) is the recognizer re-delivering that audio —
    /// extended or slightly re-worded — so it replaces the segment.
    public static func dedupMerge(_ finals: [String], appending text: String) -> [String] {
        var finals = finals
        guard let last = finals.last else {
            finals.append(text)
            return finals
        }
        let lastWords = Self.dedupWords(last)
        let newWords = Self.dedupWords(text)
        var common = 0
        while common < lastWords.count, common < newWords.count,
              lastWords[common] == newWords[common] {
            common += 1
        }
        // 4+ identical leading words (or the whole previous segment, when it
        // is shorter than that) means re-emitted audio, not new speech —
        // re-recognition can diverge later in the segment ("a qu text" vs
        // "a context"), so no requirement on how much of the segment matches.
        let substantial = common >= 4 || (common == lastWords.count && common >= 1)
        if substantial, newWords.count >= lastWords.count {
            finals[finals.count - 1] = text          // extended / re-worded re-emission
        } else if substantial || Self.dedupNormalize(last).hasSuffix(Self.dedupNormalize(text)) {
            // shorter re-emission of audio the previous segment already covers
        } else {
            finals.append(text)
        }
        return finals
    }

    /// Appends a finalized segment, treating a re-emission of the previous
    /// segment as a replacement rather than a duplicate (see `dedupMerge`).
    public mutating func appendFinalDeduped(_ text: String) {
        finals = Self.dedupMerge(finals, appending: text)
    }

    // MARK: - backchannels

    /// Short conversational acknowledgments, matched on normalized text.
    /// Heard while a reply is playing or pending they are the user following
    /// along — never an interruption, never message content. "no" is absent
    /// deliberately: disagreement is a legitimate barge-in.
    private static let backchannels: Set<String> = [
        "mmhmm", "mmhm", "mhm", "mhmm", "hmm", "hm", "mm", "mmm", "uhhuh",
        "uhhum", "uhuh", "aha", "ah", "ahh", "oh", "ooh", "yeah", "yep",
        "yes", "yup", "ya", "ok", "okay", "right", "sure", "isee", "gotit",
        "cool", "nice", "alright", "exactly", "true", "interesting", "wow",
    ]

    public static func isBackchannel(_ text: String) -> Bool {
        backchannels.contains(dedupNormalize(text))
    }

    // MARK: - pending speech

    /// Recognized-but-unsent speech (finalized segments plus the volatile
    /// tail) — what an engine swap would otherwise destroy. nil when empty.
    public var pendingSpeechText: String? {
        var pieces = finals
        if !volatileText.isEmpty { pieces.append(volatileText) }
        let joined = pieces.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return joined.isEmpty ? nil : joined
    }

    // MARK: - take / promote

    // Only finalized text is ever sent. Volatile text is display-only: the
    // recognizer will re-deliver that same audio as a final shortly after,
    // so sending it would duplicate the words when a continuation merges.
    public mutating func takeUtterance() -> (utterance: String, segments: [String])? {
        let segments = finals
        let utterance = segments.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        finals.removeAll()
        return utterance.isEmpty ? nil : (utterance, segments)
    }

    /// The shared tail of a forced send / gated flush / endpoint fire:
    /// promotes any pending volatile text into `finals` (through the dedup
    /// gate, so a raw append can't weld duplicates in) and hands back
    /// everything accumulated. `promotedVolatile` is non-nil only when there
    /// was a volatile tail to promote — the endpoint-fire caller logs it
    /// ("PROMOTE volatile at endpoint: …"), the forceSend/flush callers don't.
    public mutating func promoteAndTake() -> (utterance: String, segments: [String], promotedVolatile: String?)? {
        var promoted: String?
        if !volatileText.isEmpty {
            promoted = volatileText
            appendFinalDeduped(volatileText)
            volatileText = ""
        }
        guard let taken = takeUtterance() else { return nil }
        return (taken.utterance, taken.segments, promoted)
    }

    // MARK: - gated tail

    /// Tail results for PRE-close audio, arriving after the gated send (the
    /// recognizer lags by seconds): re-recognition of audio the send already
    /// covered, not new input, so it must never strand or re-trigger.
    public func isGatedTailDuplicate(_ text: String) -> Bool {
        !lastSentUtterance.isEmpty
            && Self.dedupNormalize(text).count >= 10
            && Self.dedupNormalize(lastSentUtterance).contains(Self.dedupNormalize(text))
    }

    // MARK: - accumulation (the `.transcript` case's finals/volatile/partial block)

    /// Result of feeding one transcript event through the accumulator.
    public struct AccumulationOutcome: Sendable {
        /// True when `lastActivity` was just bumped — i.e. the text actually
        /// changed (compared normalized) rather than re-emitting the same
        /// volatile the recognizer had already reported.
        public let activityBumped: Bool
        /// The joined preview (`finals` + the volatile tail) to show on the
        /// partial-text line, computed only while no turn is in flight —
        /// nil otherwise, meaning "leave partialText alone".
        public let partialPreview: String?
    }

    /// The finals/volatile/partial accumulation shared by every `.transcript`
    /// path that reaches it: bump `lastActivity` on real (not re-emitted)
    /// text growth, fold a final through the dedup gate or hold the volatile
    /// tail, then recompute the partial-text preview while idle.
    public mutating func accumulate(text: String, isFinal: Bool, inTurn: Bool, now: Date) -> AccumulationOutcome {
        var activityBumped = false
        // Empty volatile updates (background noise the recognizer decides
        // isn't words) must not reset the silence timer, or a noisy room
        // keeps postponing the send forever. Only *changed* text counts as
        // activity — compared normalized, because some recognizer states
        // re-emit the same volatile with punctuation/whitespace wobble at up
        // to ~70Hz (field trace), which must not keep postponing the send
        // forever either.
        if !text.isEmpty, isFinal || Self.dedupNormalize(text) != Self.dedupNormalize(volatileText) {
            lastActivity = now
            activityBumped = true
        }
        if isFinal {
            if !text.isEmpty {
                // The recognizer sometimes re-emits finals covering audio it
                // already finalized (speech continuing through a short
                // pause) — with punctuation, capitalization, and even small
                // word differences from re-recognition. Word-level fuzzy
                // matching decides whether the new final replaces the
                // previous segment or genuinely extends the utterance.
                appendFinalDeduped(text)
            }
            volatileText = ""
        } else {
            volatileText = text
        }
        var partialPreview: String?
        if !inTurn {
            // Show everything accumulated so far (finalized segments plus
            // the in-flight volatile tail), so a long multi-sentence
            // utterance stays visible while it's being spoken.
            var pieces = finals
            if !volatileText.isEmpty { pieces.append(volatileText) }
            partialPreview = pieces.joined(separator: " ")
        }
        return AccumulationOutcome(activityBumped: activityBumped, partialPreview: partialPreview)
    }

    // MARK: - continuation

    /// The user resumed talking right after an eager send, before the reply
    /// got anywhere — they weren't done. Restores the original finalized
    /// segments (not the joined string) so the recognizer's extended
    /// re-emission of the last segment still matches the dedup's prefix
    /// check instead of duplicating words, and hands back the text that goes
    /// straight onto the preview line. Clears `lastSentUtterance`/
    /// `lastSentFinals` — the reclaimed send is gone.
    public mutating func restoreForContinuation() -> String {
        let restored = lastSentUtterance
        finals = lastSentFinals.isEmpty ? [lastSentUtterance] : lastSentFinals
        lastSentUtterance = ""
        lastSentFinals.removeAll()
        return restored
    }
}
