/// The composition layer: the one place a server object and a client object
/// coexist (plan §1.2 — "app: NatterApp, natter — the only places a server and a
/// client object coexist"). It replaced `SpeechChatCore` in PR 8.1 and holds four
/// things:
///
///   - `actor VoiceSession` — the host of the single merged event loop, the flight
///     recorder, the three effect appliers and the startup/teardown sequence. It was
///     `ChatEngine`: the whole pipeline until 6.2, a façade over the two halves from
///     6.3, and since 8.1 just the host, because the typealias files that made the
///     old target something to import are gone.
///   - `ChatConfig` — `ConversationConfig` (server/wire) + `ClientAudioConfig`
///     (device) + the two seed-only fields, which is a composition of both halves
///     and therefore belongs here.
///   - `PipelineBackends` — `NatterClient.ClientBackends` plus the agent factory
///     (the client half split out in 8.1; a client module may not import
///     NatterAgent).
///   - `InProcessComposition.make` — one `SessionServer`, one `VoiceClient`, one
///     synchronous `InProcessLink` and one seeded `ConversationViewModel`, paired
///     atomically (N3/H9).
///
/// Plus `EngineFinalState` and its lifecycle conformances, and the one cross-module
/// `ApprovalNarrationPreview.run(toolName:inputJSON:)` that needs NatterAgent and
/// NatterApprovals in the same file.
///
/// **Why the host is not in NatterClient**, which plan §1.6 and the target
/// architecture §E.1 both nominate for it: the host applies `[ConversationEffect]`
/// and `[ApprovalEffect]` beside `[ClientEffect]`, in three exhaustive switches over
/// two SERVER modules' vocabularies, and §1.2 forbids a client module importing
/// NatterConversation or NatterApprovals. ADR 0012 records the decision, the
/// alternatives, and what changes when the network transport arrives.
///
/// Only the executables (`speechtest`, `SpeechChatApp`) and their test targets may
/// depend on this module; the check enforces it through
/// `architecture/modules.json`.
public enum NatterCompositionModule {
    public static let version = 1
}
