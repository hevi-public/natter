/// Server side. Everything security-relevant about approvals, harness-neutral:
/// `ApprovalPhrasing` (spokenAnnouncement / lead-in / anchor / `riskSuffix`,
/// moved verbatim — the only producer of `spokenAnnouncement`),
/// `ApprovalPolicy` (always-allow rules, deny-all on interrupt/teardown,
/// `mayAnswer(via:holdsAudio:)`), `ApprovalQueue`, `ApprovalVoiceAnswer.parse`,
/// the `ArgumentParaphraser` protocol with `ApprovalNarrator`
/// (FoundationModels, `#if canImport`) and the 0.8 s race, and
/// `ApprovalNarrationPreview` for `natter narrate`. A separate module because
/// `verify-narration.sh`, #46 and #81 are about exactly this and it must be
/// testable with no harness and no actor.
///
/// Empty on purpose: the target exists so the dependency graph is enforced
/// before any code moves in (plan Phase 0.2).
public enum NatterApprovalsModule {
    public static let version = 1
}
