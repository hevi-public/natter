import Foundation
import NatterProtocol
import NatterTrace

/// What the host must do after a `VoiceClient` step, in the order given.
///
/// The same shape as `ApprovalEffect` (PR 5.2) and `ConversationEffect` (5.3),
/// for the same two reasons: the ORDER is the behaviour, and a client that
/// returned nothing would have to reach the recorder and the server itself —
/// which would mean holding a closure that mutates the engine actor's state from
/// outside the actor.
///
/// There is no `.cue` case. `VoiceClient` owns the `CuePlayer` (plan §1.4 puts
/// both cue schedulers and the player on the client), so a cue is something it
/// does, not something it asks for. `.log` is here because the flight recorder is
/// shared with the server and becomes one injected recorder at 6.3.
public enum ClientEffect: Sendable, Equatable {
    /// One flight-recorder line, verbatim. The text is the probes' API
    /// (CONVENTIONS.md §5: typed events are the probes' API; `scripts/lib/trace.sh`
    /// reads them since PR 8.5), which is why it is built where the numbers in it
    /// are known rather than reconstructed by the host.
    case log(String)

    /// One typed flight-recorder event. The direction `.log` is migrating in
    /// (CONVENTIONS.md §5: the `.raw` count must only go down); a client module
    /// may name `EventKind` because NatterTrace is a shared leaf every module
    /// already depends on (`architecture/modules.json`).
    case record(EventKind)

    /// One transcript row addressed to the user — what the app shows when
    /// something happened that no reply will mention (today: audio recovery gave
    /// up). The host posts it through `SessionServer.postNotice`, the same path
    /// the local-voice install progress takes, so the server remains the only
    /// producer of a transcript row (INV-TRANSCRIPT-one-producer-per-row) and the
    /// client's copy is told about it in the same breath.
    case notice(String)

    /// One user turn is ready to leave. The host names the `ExchangeID` and sends
    /// `ClientMessage.utterance` over the link; `source` is how the words arrived,
    /// which only this side knows (§B.3's `Utterance.Source`).
    case send(utterance: String, segments: [String], source: Utterance.Source)

    /// The user cut the assistant off. `cause` is the trace's `via=` text.
    case bargeIn(cause: String)

    /// The user had not finished — reclaim the exchange.
    case continuation(cause: String)

    /// A human answered the ask at the head of the queue, out loud or by typing.
    ///
    /// The client classified it — it heard the utterance, it holds the window over
    /// the announcement it spoke, and a spoken "yes" has to be consumed here before
    /// it can become a barge-in (ADR 0010's amendment of 2026-09-13). The host turns
    /// it into `ClientMessage.approvalDecision` and the SERVER decides whether it is
    /// allowed: `via: .voice` only from the audio-lease holder, never one captured
    /// while our own voice was playing. A refusal comes back as an `Ack` and a
    /// `perm voice rejected …` line, never as a decision.
    ///
    /// (There is no `.status` case any more: the client composes its own
    /// `ChatStatus` from `stateCore.phase` plus its audio facts — `ClientStatus` —
    /// so a status is something it IS, not something it asks for.)
    case approvalAnswer(requestID: String, decision: PermissionDecision, via: DecisionVia)

    /// The pipeline cannot continue (`ChatEngine.failAndStop`).
    case fail(String)

    /// "Call me back once everything before this has happened."
    ///
    /// The one effect that is not a thing the host does but a thing the host must
    /// let the CLIENT finish, and it exists because an ordered list is the only
    /// honest way to express it: `openMic` decides that pressing to talk over a
    /// playing reply is an interrupt, and the gate refresh, the silence bookkeeping
    /// and the published status that follow must all see the state the interrupt
    /// leaves behind (`speaking == false`, the playback mute cleared). Computing
    /// them before the `.bargeIn` the host has not carried out yet would publish
    /// `.speaking` over a reply that has just been cancelled.
    case finishOpeningMic

    /// "Now fold this transcript into the accumulated utterance." Same device as
    /// `.finishOpeningMic` and load-bearing for the same reason, with the data
    /// carried rather than remembered: a continuation REPLACES `finals` with the
    /// segments it reclaims (`UtteranceAssembler.restoreForContinuation`), so text
    /// accumulated before it would be thrown away — and the preview the
    /// accumulation computes depends on `inTurn`, which the interrupt has just
    /// changed. Both are why the host re-reads the turn facts when it applies this.
    case accumulate(text: String, isFinal: Bool)

    /// The typed counterpart: merge one typed line into the accumulated finals and
    /// send what that makes. After the interrupt, for the same reason — it appends
    /// to `finals`, which a continuation would otherwise overwrite.
    case appendTyped(String)
}

/// What the client needs to know about the turn the SERVER owns.
///
/// The same device as `ConversationEvent`'s `SpeechFacts`, in the other
/// direction: these four live in `ConversationState` today, every one of them is
/// marked CLIENT there, and they travel with the call rather than being mirrored
/// where they could drift. They move into `VoiceClient` when the client owns its
/// own turn accounting (6.3), and this type goes with them.
public struct TurnFacts: Sendable, Equatable {
    /// Is the agent working on a turn?
    public var inTurn: Bool
    /// Sentences queued for this turn (`VoiceClient.speak` is the only writer).
    public var sentenceCount: Int
    /// Reply sentences fully played since the send — "has the user actually heard
    /// an answer", which is what bounds a continuation.
    public var audioFinishedCount: Int
    /// Armed at send, disarmed by the end-of-speech cue or a barge-in.
    public var endOfSpeechCuePending: Bool
    /// When the send happened, for the continuation window.
    public var startedAt: Date

    /// (`pendingApprovalCount` was here until PR 6.3: the client has its own view of
    /// the parked asks now — `ClientProjection` — so a count handed in beside it
    /// would be a second copy of the same fact.)
    public init(
        inTurn: Bool, sentenceCount: Int, audioFinishedCount: Int,
        endOfSpeechCuePending: Bool, startedAt: Date
    ) {
        self.inTurn = inTurn
        self.sentenceCount = sentenceCount
        self.audioFinishedCount = audioFinishedCount
        self.endOfSpeechCuePending = endOfSpeechCuePending
        self.startedAt = startedAt
    }
}
