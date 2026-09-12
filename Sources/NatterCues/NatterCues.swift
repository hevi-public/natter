/// Client side. After PR 1.2: `Earcons` (Earcons.swift, moved verbatim from
/// SpeechChatCore incl. the measurement comments) behind `CuePlayer`
/// (`SystemCuePlayer` here; `RecordingCuePlayer` lives in NatterTestSupport
/// since a product target may not depend on test support).
/// After PR 1.3 also the two schedulers — `ThinkingCueScheduler` and
/// `ApprovalHoldCueScheduler`, pure state machines over
/// `(inputs, now) -> [CueAction]` — and `CueTimings`, which holds the twelve
/// tunables that were `private static` members of `ChatEngine` and reproduces
/// the `SPEECHCHAT_THINK_CUE_SCALE` seam as `scaled(by:)`. The engine still
/// reads the env var and still prints `thinkCueScale=`; NatterSupport is the
/// long-term home for that read (plan §1.1).
public enum NatterCuesModule {
    public static let version = 1
}
