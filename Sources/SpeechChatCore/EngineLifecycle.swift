import Foundation
import NatterClient

// The engine's side of the app's lifecycle seam (plan §3 PR 7.1).
//
// `EngineLifecycleCoordinator` (NatterClient) runs every start/stop in the app against
// two protocols rather than against this type, so the state machine is testable in a
// Swift 6 module with a fake engine. The conformances live HERE and not in the app
// because both types do: declaring them beside their types keeps them non-retroactive
// and keeps the app free of glue.
//
// Both disappear with `EngineFinalState` itself, once the client subscribes to a
// conversation instead of being rebuilt per selection (plan §B.7).

/// Re-export so the app keeps naming the coordinator through `SpeechChatCore`, the
/// way it names `EngineViewModel` (ClientReexports.swift): the alternative is a
/// `SpeechChatApp → NatterClient` edge added for one type that 8.1 deletes again.
/// Declaration: NatterClient/EngineLifecycleCoordinator.swift.
public typealias EngineLifecycleCoordinator = NatterClient.EngineLifecycleCoordinator

extension EngineFinalState: LifecycleFinalState {
    /// `status` is the pre-teardown read, so `.failed` here means the engine had
    /// already died on its own when the swap stopped it — the input to the veto that
    /// stops a config tweak resurrecting it (H5).
    public var diedOnItsOwn: Bool {
        if case .failed = status { return true }
        return false
    }

    public var unsentSpeech: String? { pendingSpeechText }
}

/// `beginStart()` is the fast-bounded commit the chain is allowed to await; the
/// unbounded pipeline startup is the engine's own fire-and-forget task (R3).
extension ChatEngine: LifecycleEngine {
    public typealias FinalState = EngineFinalState
}
