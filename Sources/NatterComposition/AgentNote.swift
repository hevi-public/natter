import NatterDisplay

// MARK: - natter's own note to the agent (natter#211, ADR 0018 item 7)
//
// A barge-in during `present` interrupts the agent's turn, and the CLI then
// discards natter's tool result, so the agent never learns which step the
// user heard (verified against CLI 2.1.274, 2026-09-28). natter owns the
// user's next turn, so it says so there: as its own text block ahead of the
// user's words, never inside them, and never in natter's own transcript.
// Decided 2026-10-03 (Hevi: "do the tidier option"; no retried tool calls, no
// re-sent turn).

/// One thing natter tells the agent ahead of the user's next words.
///
/// One case today. natter#17 ("tell the agent what was actually heard" for
/// ordinary reply speech) would be a second case with its own `text`, carried
/// the same way.
enum AgentNote: Sendable, Equatable {
    /// A presentation the user cut off. `step` is 1-based, as the trace and
    /// the tool result count it; `stepStarted` says whether its audio had
    /// started; `say` is the step's text, carried because "step 2" alone
    /// means nothing to the model once its context has been compacted.
    case presentationCutOff(step: Int, of: Int, stepStarted: Bool, say: String)

    /// The note a presentation's end leaves, or nil.
    ///
    /// Only a barge-in or a continuation leaves one. Those two are the user
    /// cutting in: natter interrupts the agent's turn, the CLI throws the tool
    /// result away, and the user's next words follow. The other ends leave
    /// none. A completed presentation, or one cut by the cap or a dropped
    /// step, is answered by the tool result itself. The turn ending under a
    /// presentation is the CLI ending it, not the user. A session that ends
    /// has no next turn on this harness to carry a note.
    init?(after result: PresentationResult) {
        guard case .stopped(_, let reason) = result.outcome,
              reason == .bargeIn || reason == .continuation,
              let reached = result.reached
        else { return nil }
        self = .presentationCutOff(
            step: reached.step, of: result.stepCount, stepStarted: reached.started, say: reached.say)
    }

    /// The text block the agent reads: short, factual, bracketed and signed,
    /// so it never reads as the user's words.
    var text: String {
        switch self {
        case .presentationCutOff(let step, let count, let started, let say):
            let lead = started
                ? "during step \(step) of \(count), while the user was hearing: \"\(say)\"."
                : "before step \(step) of \(count) began playing; that step was to say: \"\(say)\"."
            let firstUnheard = started ? step + 1 : step
            let unheard: String
            switch count - firstUnheard {
            case ..<0: unheard = ""
            case 0: unheard = " Step \(count) was not spoken."
            default: unheard = " Steps \(firstUnheard)–\(count) were not spoken."
            }
            return "[natter: the user interrupted your presentation \(lead)\(unheard)]"
        }
    }

    /// What the trace records when the note goes out: the position, never
    /// the text (the step's `say` is in the agent's own `present` call).
    var traceEvent: (step: Int, of: Int, stepStarted: Bool) {
        switch self {
        case .presentationCutOff(let step, let count, let started, _): (step, count, started)
        }
    }
}
