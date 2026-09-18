import Foundation
import NatterProtocol

// ClientStatus — `ChatStatus` composed client-side (plan §1.3, §B.7; PR 6.3).
//
// Until the pivot, `status` was one stored field on `ChatEngine` that eleven places
// wrote: the lifecycle paths, two reducer `.status` effects, three client ones. §1.3
// splits it — "`status` is composed client-side from `stateCore.phase` + local audio
// facts" — and that is what this does. The `.status` effects are gone: the server
// absorbs the reducer's (see `SessionServer.publish`) and `VoiceClient` no longer
// emits any, so there is exactly one producer of the value the app displays, and it
// is a function rather than a sequence of writes.
//
// The composition is a table and the table is the contract, so it is written out
// here and pinned by `ClientStatusCompositionTests` row for row. Every row maps onto
// the situation today's code put the same value in:
//
// | client phase | speaking | conversation phase | ChatStatus | the same situation before 6.3 |
// |---|---|---|---|---|
// | `.stopped`     | —   | —                   | `.idle`            | `stop()` writing `.idle`; a never-started engine |
// | `.starting`    | —   | —                   | `.starting`        | `commitStart()` writing `.starting` |
// | `.installing`  | —   | —                   | `.installing(text)`| `ensureLocalVoicesInstalled` |
// | `.failed(m)`   | —   | —                   | `.failed(m)`       | `failAndStop` / a failed `startPipeline` |
// | `.running`     | yes | anything            | `.speaking`        | `.status(.speaking)` from `spokenStart`, and a `turnDone` that deliberately published NOTHING while audio was still playing |
// | `.running`     | no  | nil (not subscribed)| `.starting`        | the window between `commitStart` and the pipeline being up |
// | `.running`     | no  | `.launching`        | `.starting`        | (never emitted today; the harness launch is inside `startPipeline`) |
// | `.running`     | no  | `.idle`             | `.listening`       | `.status(.listening)` from `runStartPipeline`, `turnDone`, `bargeIn`, `continuation`, `finishOpeningMic`, and `spokenEnd` with no turn |
// | `.running`     | no  | `.working`          | `.thinking`        | `.status(.thinking)` from `send`, and `spokenEnd` during a turn |
// | `.running`     | no  | `.awaitingApproval` | `.thinking`        | a parked ask published no status at all, so `.thinking` (set by the send) stood — the same value |
// | `.running`     | no  | `.failed`           | `.failed(…)`       | `claudeFailed` → `.fail` effect → `failAndStop`, which sets `.failed(m)` through the client phase; this row only covers the instant between the two |
//
// Why `.awaitingApproval` is `.thinking` and not a status of its own: the only
// honest answer is "what the app showed before", and before, nothing wrote a status
// when an ask parked. A new value would be a behaviour change smuggled in as a
// refactor. §7.5's typed payloads are where a distinct phase belongs, with a view
// that renders it.

/// The client's own lifecycle — the half of `ChatStatus` no conversation can know
/// about, because it is about this device's pipeline.
public enum ClientPhase: Sendable, Equatable {
    /// Not started, or stopped.
    case stopped
    /// `start()` has committed; the pipeline is not up yet.
    case starting
    /// One-time local-voice provisioning, with its progress line.
    case installing(InstallProgress)
    /// The pipeline is up.
    case running
    /// This device cannot continue (`failAndStop`).
    case failed(EngineFailure)
}

public enum ClientStatus {
    /// The one producer of the value the app displays. See the table above.
    public static func compose(
        phase: ClientPhase, speaking: Bool, conversation: ConversationPhase?,
        failure: EngineFailure? = nil
    ) -> ChatStatus {
        switch phase {
        case .stopped: return .idle
        case .starting: return .starting
        case .installing(let progress): return .installing(progress)
        case .failed(let failure): return .failed(failure)
        case .running:
            if speaking { return .speaking }
            switch conversation {
            case .none, .some(.launching): return .starting
            case .some(.idle): return .listening
            case .some(.working), .some(.awaitingApproval): return .thinking
            case .some(.failed):
                return .failed(failure ?? EngineFailure(kind: .harnessDied, message: "the conversation failed"))
            }
        }
    }
}
