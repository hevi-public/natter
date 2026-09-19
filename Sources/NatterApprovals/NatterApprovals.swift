/// Server side. Everything security-relevant about approvals, harness-neutral.
///
/// Since PR 5.1 (plan §3 Phase 5):
///   - `ApprovalPhrasing.swift` — the `extension PermissionAsk` holding
///     `spokenAnnouncement(object:)` (the ONLY producer of a spoken
///     announcement), `spokenLeadIn`, `spokenObjectFallback`, `spokenAnchor`,
///     `commandProgram`, the `RiskClause` table and `riskSuffix(spoken:)` —
///     the risk clauses natter#46 is about, moved byte-identical with their
///     comments. The `deterministic:` dedup rule moved with them and was
///     deleted on 2026-09-19 (natter#154): every raised clause now speaks.
///     The same change added `commandIsPartlySpoken` and the ", and more of
///     the command" marker (`INV-S46-partial-spoken`), so that the silence
///     left when NO clause is raised cannot be heard as "I read all of this".
///   - `ApprovalVoiceAnswer.swift` — since PR 6.3 only the two typealiases: the
///     word lists, the normaliser, the 4-word limit and the own-announcement
///     echo window moved to `NatterSupport` (`ApprovalVoiceAnswer`,
///     `AnnouncementEcho`) so the client can classify an utterance where it
///     hears it, while this module keeps the authority question. ADR 0010's
///     amendment of 2026-09-13 records why.
///   - `ApprovalNarrator.swift` + `FirstAnswer.swift` +
///     `ApprovalNarrationPreview.swift` — the on-device paraphraser behind
///     `#if canImport(FoundationModels)`, its rejection rules, the single-shot
///     race the 0.8 s deadline is built from — `NarrationRace`, which moved in
///     from `ChatEngine.narrate` in PR 6.3 — and the `narrate` preview.
///   - `PermissionRuleStore.swift` — the persisted always-allow rules and
///     decision history (was `ToolPermissionStore`).
///
/// Since PR 5.2: `ApprovalQueue.swift` — the pending-ask state machine,
/// `DecisionInput`/`DecisionSource` (natter#81: no decision without an input
/// naming how it was given) and the `ApprovalEffect` list the engine applies.
///
/// A separate module because `scripts/verify-narration.sh`, natter#46 and
/// natter#81 are about exactly this, and it has to be testable with no
/// harness, no audio and no actor — see `Tests/NatterApprovalsTests`.
///
/// Still owed here (plan §1.1, §D.4): `ApprovalPolicy` with
/// `mayAnswer(via:holdsAudio:)` and the `ArgumentParaphraser` protocol, which
/// arrive with the audio lease and the wire-carried `ApprovalRequest`; and the
/// `PermissionRuleStore` split into NatterPersistence (PR 7.4).
public enum NatterApprovalsModule {
    public static let version = 1
}
