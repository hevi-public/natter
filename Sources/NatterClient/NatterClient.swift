/// Client side. Everything about the DEVICE: the audio graph and the recognizer
/// behind their protocols, the TTS pipeline and the interruption epoch, the
/// voice gate and its calibration, the mic gate's policy, the utterance
/// assembler, the cue player and both schedulers, the tick watchdog and
/// heartbeat, the reply chunker, the device factories (`ClientBackends`), and
/// this client's own view of the conversation reduced from the wire
/// (`ClientProjection` → `ClientViewState`, today's `UISnapshot`) published
/// through `ViewStatePublisher`'s coalescing stream plus the `latest` rescue
/// box; `ConversationViewModel` (today's `EngineViewModel`, same apply order
/// and rescue path) and `EngineLifecycleCoordinator`.
///
/// **What is NOT here, against plan §1.6.** That section makes this module's
/// `VoiceClient` an `actor` running "the single merged event loop"; the loop is
/// `NatterComposition.VoiceSession`'s instead, and `VoiceClient` is a `final
/// class` that actor owns and calls synchronously. The reason is the effect
/// vocabulary: the host applies `[ConversationEffect]` and `[ApprovalEffect]`
/// beside `[ClientEffect]`, and §1.2 forbids a client module importing
/// NatterConversation or NatterApprovals, so the host is a both-halves module by
/// construction. ADR 0012 records the decision and what changes when the
/// network transport arrives. Nothing about this module's contents depends on
/// it: every step here returns effects and takes `now`, which is what lets the
/// host be an actor on either side of the seam.
public enum NatterClientModule {
    public static let version = 1
}
