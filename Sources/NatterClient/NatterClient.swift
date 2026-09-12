/// Client side. `actor VoiceClient`: holds the transport, subscribes,
/// claims/renews the audio lease, runs the single merged event loop (today's
/// `handle(_:)` minus server concerns), wires Audio → VoiceGate → Utterance →
/// `ClientMessage.utterance`, receives deltas → chunker → synthesizer →
/// playback with `SpeechEpoch`, drives cues, and produces `ClientViewState`
/// (today's `UISnapshot`) through the coalescing stream plus the
/// `latestViewState` rescue box; `ConversationViewModel` (today's
/// `EngineViewModel`, same apply order and rescue path).
///
/// Empty on purpose: the target exists so the dependency graph is enforced
/// before any code moves in (plan Phase 0.2).
public enum NatterClientModule {
    public static let version = 1
}
