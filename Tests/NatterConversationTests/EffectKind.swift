import NatterApprovals
import NatterConversation
import NatterProtocol

/// Every `ConversationEffect` case, named.
///
/// The two exhaustive switches below are the point of this file: adding a case
/// to `ConversationEffect` fails to COMPILE here, so neither the readable
/// transition-table rows nor the "no effect kind requires an await" assertion can
/// silently stop covering the vocabulary. That assertion is what ADR 0009 trades
/// a per-conversation actor for — an effect that could only be carried out by
/// suspending would put an `await` back into the event path (hazard G2).
enum EffectKind: String, CaseIterable, Sendable {
    case harnessSend, harnessInterrupt
    case replyText, replyFlush, replyDiscard
    case stopSpeaking, turnEnded
    case status, log, fail
    case approval, emit, rearmApprovalHold
}

extension ConversationEffect {
    var kind: EffectKind {
        switch self {
        case .harnessSend: return .harnessSend
        case .harnessInterrupt: return .harnessInterrupt
        case .replyText: return .replyText
        case .replyFlush: return .replyFlush
        case .replyDiscard: return .replyDiscard
        case .stopSpeaking: return .stopSpeaking
        case .turnEnded: return .turnEnded
        case .status: return .status
        case .log: return .log
        case .fail: return .fail
        case .approval: return .approval
        case .emit: return .emit
        case .rearmApprovalHold: return .rearmApprovalHold
        }
    }

    /// Can a host only carry this effect out by suspending?
    ///
    /// Every answer is no, and each one is a fact about a named seam rather than
    /// an opinion:
    /// - `harnessSend`/`harnessInterrupt`: `AgentHarness`'s control methods are
    ///   synchronous and non-throwing by contract, exactly so the reducer's host
    ///   stays await-free (`AgentHarness` doc, plan §1.5).
    /// - `replyText`/`replyFlush`/`replyDiscard`: string work plus
    ///   `SpeechPipeline.enqueue`, which is a stream `yield`.
    /// - `stopSpeaking`/`turnEnded`: `Epoch.bump`, `AudioBackend.stopPlayback`,
    ///   a gate write and a `CuePlayer.play` — all fire-and-forget (L2: the cue
    ///   has to keep sounding while the MainActor is frozen).
    /// - `status`/`log`: an actor-local assignment and a recorder call.
    /// - `fail`: `failAndStop`, which is `stopInternal` — itself await-free (G3).
    /// - `approval`: `ApprovalEffect`'s own applier, where the one asynchronous
    ///   thing (narration) is SPAWNED as a child task and not awaited.
    /// - `emit`: a `ServerMessage` into a subscriber's stream, which is an
    ///   `AsyncStream.Continuation.yield` — non-blocking by construction, and the
    ///   reason §1.6 can say the server's effects are "synchronous harness writes,
    ///   stream yields, recorder calls, store calls". Ignored outright today
    ///   (PR 5.4).
    /// - `rearmApprovalHold`: a value-type scheduler call.
    var requiresAwait: Bool {
        switch kind {
        case .harnessSend, .harnessInterrupt,
             .replyText, .replyFlush, .replyDiscard,
             .stopSpeaking, .turnEnded,
             .status, .log, .fail,
             .approval, .emit, .rearmApprovalHold:
            return false
        }
    }
}
