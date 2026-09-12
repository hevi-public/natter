/// Client side. After PR 1.2: `Earcons` (Earcons.swift, moved verbatim from
/// SpeechChatCore incl. the measurement comments) behind `CuePlayer`
/// (`SystemCuePlayer` here; `RecordingCuePlayer` lives in NatterTestSupport
/// since a product target may not depend on test support).
/// Still to move in (plan §1.1): `ThinkingCueScheduler` and
/// `ApprovalHoldCueScheduler` as pure reducers over `(inputs, now) ->
/// [CueAction]` with `CueTimings` replacing the eleven static tunables and the
/// `SPEECHCHAT_THINK_CUE_SCALE` seam (PR 1.3).
public enum NatterCuesModule {
    public static let version = 1
}
