/// Client side. Since PR 3.2 (plan §3): `UtteranceAssembler`
/// (UtteranceAssembler.swift) — dedup of re-delivered recognizer finals
/// (`dedupNormalize`/`dedupWords`/`dedupMerge`/`appendFinalDeduped`), the
/// backchannel set, the gated-tail duplicate test, the finals/volatile/
/// partial accumulation, `takeUtterance`/`promoteAndTake`, the
/// `pendingSpeechText` derivation, and the continuation restore of
/// `lastSentFinals`. State: `finals`, `volatileText`, `lastActivity`,
/// `lastSentUtterance`, `lastSentFinals` — see the type doc for why
/// `lastActivity` moved in too.
///
/// `ChatEngine.handle(_:)` keeps the interception order (approval answer →
/// backchannel → gated tail → barge-in) in the `.transcript` case itself;
/// this module supplies only the predicates and the state each step reads.
///
/// Still elsewhere in ChatEngine (not this PR's scope): `announcementEcho`/
/// `isOwnAnnouncementEcho` and `echoCooldownUntil` — the own-announcement
/// echo window is a distinct, later move (plan §1.1's "221, 2704, 2718–2722"
/// row), not among the functions PR 3.2 named.
public enum NatterUtteranceModule {
    public static let version = 1
}
