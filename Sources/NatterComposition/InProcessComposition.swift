import Foundation
import NatterAgent
import NatterApprovals
import NatterClient
import NatterCues
import NatterProtocol
import NatterSupport
import NatterTrace

// InProcessComposition — the one place the two halves are put together
// (plan §3 PR 6.4, §1.1; ADR 0003).
//
// Since the pivot there is a server half and a client half, and §1.2 forbids either
// one importing the other: the only target allowed to see both is this library, which
// is the whole reason it exists (ADR 0012). So the composition lives here, as a named
// function rather than as a static on one of the halves — `ChatEngine.make` used to be
// that function, and a factory hanging off the host reads as "the engine makes the
// pair", which is backwards: the pair is made, and the host is one of the things in
// it. The deprecated forwarder PR 6.4 left on the host went with PR 8.1.
//
// It does what it always did, in the order it always did it, because every step is
// load-bearing:
//   - the view model is SEEDED at construction (H9), with the same normalisation the
//     engine applies, so a restored conversation never renders blank and selecting it
//     does not bump `updatedAt`;
//   - the pump is attached to the engine's stream AND to its rescue box, which are
//     not redundant (H2/H8): the stream feeds a queued job that starves when the
//     MainActor does, the box feeds the synchronous drain from the view's own event
//     monitor;
//   - the view model's UI-lag diagnostics are routed back into the engine's flight
//     recorder, so freeze forensics stay on one timeline.
//
// Pairing them by hand is what this exists to prevent: an engine with an unseeded
// view model, or a view model attached to the previous engine, are both silent bugs
// that look like freezes.
//
// When the transport is a socket this is where the client stops being built beside
// the server and starts being given a `WebSocketClientTransport` instead; nothing
// above it changes, which is the point of naming it now.

public enum InProcessComposition {
    /// One `SessionServer` + one `VoiceClient` + one link + one recorder, inside one
    /// `VoiceSession`, with a seeded view model attached to it.
    ///
    /// The parameters are the engine's, unchanged: `restoredTranscript` pre-populates
    /// the transcript for display (it is not re-sent to the agent),
    /// `restoredPendingSpeech` carries recognized-but-unsent words across an engine
    /// swap, `clock`/`tickSource` are every time read and the 250 ms tick (tests pass
    /// the manual pair), `backends` builds the four devices, `traceSinks` replaces the
    /// environment-resolved recorder sinks, `cues` plays the earcons, and
    /// `onApprovalResolved` is called once for every ask the user settles whichever
    /// channel answered it (ADR 0010 §4).
    @MainActor
    public static func make(
        config: ChatConfig,
        restoredTranscript: [ChatTurn] = [],
        restoredPendingSpeech: String? = nil,
        clock: any EngineClock = SystemClock(),
        tickSource: any TickSource = ThreadTickSource(),
        backends: PipelineBackends = .live,
        traceSinks: [any TraceSink]? = nil,
        cues: any CuePlayer = SystemCuePlayer(),
        onApprovalResolved: (@Sendable (NatterApprovals.ApprovalResolved) -> Void)? = nil
    ) -> (engine: VoiceSession, viewModel: ConversationViewModel) {
        let viewModel = ConversationViewModel(seed: VoiceSession.seedSnapshot(
            restoredTranscript: restoredTranscript,
            restoredPendingSpeech: restoredPendingSpeech,
            bargeIn: config.bargeIn
        ))
        let engine = VoiceSession(
            config: config,
            restoredTranscript: restoredTranscript,
            restoredPendingSpeech: restoredPendingSpeech,
            clock: clock,
            tickSource: tickSource,
            backends: backends,
            traceSinks: traceSinks,
            cues: cues,
            onApprovalResolved: onApprovalResolved
        )
        viewModel.attach(to: engine.snapshots, rescue: engine.latestSnapshot)
        // The VM's UI-lag instrumentation lands in the SAME flight recorder as the
        // engine's own lines. `noteExternal` is nonisolated and yields an `.appNote`,
        // whose handler only log()s — no UI state touched, so no snapshot emission and
        // no feedback loop. Lines yielded while the engine is not running are dropped,
        // as for the waker's stats.
        viewModel.diagnostics = { [weak engine] line in engine?.noteExternal(line) }
        return (engine, viewModel)
    }
}
