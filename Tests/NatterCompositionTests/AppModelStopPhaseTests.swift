import Foundation
import Testing
@testable import NatterApp
import NatterClient

/// natter#43: the model half of the Stop button's acknowledgement. The coordinator's
/// own suite (`EngineLifecycleStopPhaseTests`, NatterClientTests) pins the state
/// machine against a fake engine; this pins that `AppModel.stop()` — what the button
/// calls — publishes it to the views in the same MainActor stretch as the tap, over
/// the real `VoiceSession` the app builds.
///
/// Hermetic in the way `AppModelApprovalRecordingTests` is: all three stores live in
/// a temp folder (`TempAppSupport`), the engine is never started (constructing one
/// touches no hardware or process until `start()`), and stopping a never-started
/// engine is the cheap no-op of ledger row N5, so the stop's teardown returns at once
/// and no audio is needed.
struct AppModelStopPhaseTests {
    @Test("Stop publishes stopping before it returns, and the confirmed stop clears it")
    @MainActor
    func stopIsAcknowledgedSynchronously() async {
        await TempAppSupport().withModel { model, _ in
            #expect(model.stopPhase == .none)

            model.stop()
            #expect(model.stopPhase == .stopping)   // no await since the tap

            // The chain op hops to the engine's actor and back. Polled, capped at ~1s,
            // so a stop that never confirms fails here rather than hanging the run.
            for _ in 0..<200 where model.stopPhase != .none {
                try? await Task.sleep(for: .milliseconds(5))
            }
            #expect(model.stopPhase == .none)
        }
    }
}
