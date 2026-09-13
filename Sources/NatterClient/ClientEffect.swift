import Foundation
import NatterProtocol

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
    /// (`scripts/check-log-vocabulary.sh`), which is why it is built where the
    /// numbers in it are known rather than reconstructed by the host.
    case log(String)

    /// One user turn is ready to leave. The host names the `ExchangeID` and runs
    /// the conversation's half (`ChatEngine.sendUtterance`); 6.3 has the client
    /// sending `ClientMessage.utterance` itself.
    case send(utterance: String, segments: [String])

    /// The user cut the assistant off. `cause` is the trace's `via=` text.
    case bargeIn(cause: String)

    /// The user had not finished — reclaim the exchange.
    case continuation(cause: String)

    /// Publish a status. The host keeps its own `if running` guard: a status
    /// written after teardown would contradict what `stop()` returned (H1).
    case status(ChatStatus)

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
    /// Asks parked on the user, for the hold cue and the thinking ladder.
    public var pendingApprovalCount: Int

    public init(
        inTurn: Bool, sentenceCount: Int, audioFinishedCount: Int,
        endOfSpeechCuePending: Bool, startedAt: Date, pendingApprovalCount: Int
    ) {
        self.inTurn = inTurn
        self.sentenceCount = sentenceCount
        self.audioFinishedCount = audioFinishedCount
        self.endOfSpeechCuePending = endOfSpeechCuePending
        self.startedAt = startedAt
        self.pendingApprovalCount = pendingApprovalCount
    }
}
