import NatterClient
import NatterProtocol
import NatterSpeech

/// What one conversation runs with, as the CLI and the app still spell it.
///
/// ## A composition, since PR 7.4b (ADR 0011, plan §1.4 and §5)
///
/// It held the device and the conversation in one struct until PR 7.4b: TTS
/// engine, voice, locale, pause and new-thought seconds, AEC, barge-in and mic
/// mode describe the MACHINE; model, capability, workspace and private folders
/// describe the CONVERSATION. Once there are several clients (ADR 0001) "which
/// voice" is a property of the device holding audio and "which model in which
/// workspace" is a property of the conversation every client is looking at, so
/// the two are now separate types with separate homes and separate files on disk:
///
///  - `conversation` — `NatterProtocol.ConversationConfig`, on the wire,
///    persisted with the conversation;
///  - `audio` — `NatterClient.ClientAudioConfig`, never on the wire, persisted
///    once per device in `preferences.json`.
///
/// What is left directly on this type is the two SEED-ONLY fields, which are config
/// at neither level: `resumeSessionID` becomes a server-held record on the
/// conversation and `alwaysAllowedTools` becomes server policy in the rule store.
/// Plan §1.4 has both leaving with the façade at 8.1 and neither did: the façade is
/// gone and this type is not part of it — it is the COMPOSITION of the two halves,
/// which is what `NatterComposition` is for, and what those two fields still seed is
/// a `SessionServer` built in `VoiceSession.init`. They leave when the app creates a
/// conversation through `ClientMessage.createConversation` instead of constructing a
/// session per selection, which is the same change that deletes `EngineFinalState`.
///
/// The flat accessors below forward to whichever half owns each field, so every
/// call site that says `config.micMode` — CLI flag parsing, `AppModel`,
/// `SettingsSheet`'s `$draft.micMode` bindings — compiles and behaves unchanged.
/// They are computed rather than stored on purpose: a stored copy beside the two
/// halves would be a third place a value can live, which is the `ChatConfig` /
/// `ConversationConfigSnapshot` drift this PR exists to end.
///
/// `Equatable` since PR 7.4b, which is what let `AppModel.apply` stop comparing
/// two throwaway `ConversationConfigSnapshot`s to decide whether the engine needs
/// rebuilding.
public struct ChatConfig: Sendable, Equatable {
    /// The per-conversation half: model, capability, workspace, private folders,
    /// prompt overrides.
    public var conversation: ConversationConfig
    /// The per-device half: engine, voice, locale, mic mode, timings, AEC,
    /// barge-in, cues.
    public var audio: ClientAudioConfig
    /// Resume an existing agent session. Seed only, and not config: the
    /// conversation's own `claudeSessionID` is the canonical source, and
    /// `AppModel` fills this in from the authoritative final state at every
    /// construction site. It seeds the session's server, which resumes it only
    /// until the harness reports an id of its own; a restart of the same session
    /// resumes that live id instead (`SessionServer.launchHarness`, natter#165).
    public var resumeSessionID: String?
    /// Tools the user has already chosen "always allow" for. Seed only — the
    /// engine keeps its own copy and grows it during the session; the rule store
    /// owns persistence (see `PermissionRuleStore`). Deliberately NOT persisted
    /// with the conversation, so a stale record cannot resurrect a rule the user
    /// has since revoked.
    public var alwaysAllowedTools: Set<String>
    /// Where to bind this session's agent-driven display socket, and the
    /// built `natter-display-mcp` helper's path (ADR 0018, natter#202 phase
    /// B). Seed only, like `resumeSessionID`/`alwaysAllowedTools` above:
    /// never persisted, never sent on the wire — it names a filesystem
    /// location and a binary on THIS machine, which means nothing on
    /// another one or in a stored conversation record. nil (the `natter`
    /// CLI's choice) means no display channel for the session; `AppModel`
    /// is the only caller that sets it today. See `VoiceSession.startPipeline`.
    public var displayOptions: DisplayOptions?
    /// The `--mcp-config` file path `VoiceSession.startPipeline` resolves from
    /// `displayOptions` once its `DisplayChannel` exists, or nil if
    /// `displayOptions` was nil or setup failed. Also seed-adjacent, but in
    /// the OTHER direction from every other field here: nothing constructs
    /// a `ChatConfig` with this already set — `VoiceSession` fills it in on
    /// its own copy before handing that copy to `PipelineBackends.harness`,
    /// which is the one reader (`HarnessLaunchSpec.displayMCPConfigPath`).
    /// Kept on `ChatConfig` rather than as a separate parameter because
    /// `PipelineBackends.harness` takes exactly one argument, the whole
    /// config, the same reason `resumeSessionID` is overwritten in place
    /// rather than passed alongside it.
    public var displayMCPConfigPath: String?

    public init(
        conversation: ConversationConfig = ConversationConfig(),
        audio: ClientAudioConfig = ClientAudioConfig(),
        resumeSessionID: String? = nil,
        alwaysAllowedTools: Set<String> = [],
        displayOptions: DisplayOptions? = nil
    ) {
        self.conversation = conversation
        self.audio = audio
        self.resumeSessionID = resumeSessionID
        self.alwaysAllowedTools = alwaysAllowedTools
        self.displayOptions = displayOptions
        self.displayMCPConfigPath = nil
    }

    // MARK: - the flat surface the call sites use

    /// Which synthesis backend speaks (PR 4.4: was a bare String).
    public var ttsEngine: TTSEngine {
        get { audio.ttsEngine }
        set { audio.ttsEngine = newValue }
    }
    /// Engine-specific voice name.
    public var ttsVoice: String? {
        get { audio.ttsVoice }
        set { audio.ttsVoice = newValue }
    }
    /// STT locale; nil = current.
    public var localeID: String? {
        get { audio.localeID }
        set { audio.localeID = newValue }
    }
    /// Open mic / push-to-talk / toggle.
    public var micMode: MicMode {
        get { audio.micMode }
        set { audio.micMode = newValue }
    }
    /// Silence that ends an utterance.
    public var pauseSeconds: Double {
        get { audio.pauseSeconds }
        set { audio.pauseSeconds = newValue }
    }
    /// Continuation window after a send.
    public var newThoughtSeconds: Double {
        get { audio.newThoughtSeconds }
        set { audio.newThoughtSeconds = newValue }
    }
    /// Voice processing on the input node.
    public var echoCancellation: Bool {
        get { audio.echoCancellation }
        set { audio.echoCancellation = newValue }
    }
    /// May the MIC interrupt the assistant.
    public var bargeIn: BargeInMode {
        get { audio.bargeIn }
        set { audio.bargeIn = newValue }
    }
    /// Soft sounds for the conversation states.
    public var auditoryCues: Bool {
        get { audio.auditoryCues }
        set { audio.auditoryCues = newValue }
    }
    /// Model alias or exact id; nil = the caller's default (CLI: no `--model`
    /// flag; app: the configured default).
    public var model: String? {
        get { conversation.model }
        set { conversation.model = newValue }
    }
    /// Which agent runs the conversation; Claude Code unless set (ADR 0023).
    public var harness: HarnessKind {
        get { conversation.resolvedHarness }
        set { conversation.harness = newValue == .claudeCLI ? nil : newValue }
    }
    /// Pins the agent subprocess cwd.
    public var workspaceDirectory: String? {
        get { conversation.workspaceDirectory }
        set { conversation.workspaceDirectory = newValue }
    }
    /// How far the agent may reach.
    public var capability: CapabilityLevel {
        get { conversation.capability }
        set { conversation.capability = newValue }
    }
    /// Folders the session may never read, at any capability level. Enforced via
    /// permission deny rules (Read tool) and, for the full-agent level,
    /// additionally via the OS sandbox's denyRead (shell commands).
    public var privateFolders: [String] {
        get { conversation.privateFolders }
        set { conversation.privateFolders = newValue }
    }
    /// #52/#53 placeholder; always nil today.
    public var promptOverrides: PromptOverrides? {
        get { conversation.promptOverrides }
        set { conversation.promptOverrides = newValue }
    }

    /// Declaration: `NatterProtocol.ConversationConfig.defaultPrivateFolders`.
    /// Kept spelled on this type because `SettingsSheet`'s "Reset to defaults"
    /// and the characterization tests name it here.
    public static let defaultPrivateFolders = ConversationConfig.defaultPrivateFolders

    /// "Has a setting the user can edit changed?" — the two halves, ignoring the
    /// two seed-only fields. Exactly the scope `ConversationConfigSnapshot`
    /// equality had when `AppModel.apply` used it to decide whether an Apply
    /// needs an engine rebuild; a `resumeSessionID` differing between a draft and
    /// the live config is not a settings change and must not restart a session.
    public func sameSettings(as other: ChatConfig) -> Bool {
        conversation == other.conversation && audio == other.audio
    }
}

/// What a caller hands `ChatConfig` so `VoiceSession` can offer the agent a
/// display channel (ADR 0018, natter#202 phase B). Two plain strings, not
/// `NatterDisplay` types: this module (`NatterComposition`) is the one place
/// that imports `NatterDisplay` to actually build a `DisplayChannel`, but
/// `ChatConfig` itself is read by callers (`AppModel`, the `natter` CLI)
/// that should not need that import just to name a directory and a path.
public struct DisplayOptions: Sendable, Equatable {
    /// A short, per-app directory the socket is bound inside — `sun_path` is
    /// 104 bytes on Darwin, so this must not be a long path (see
    /// `DisplaySocketServer`'s doc comment and ADR 0018's corrected note).
    /// `VoiceSession` creates a session-scoped socket file inside it, not
    /// this directory itself.
    public var socketDirectory: String
    /// The built `natter-display-mcp` binary's path.
    public var helperExecutablePath: String

    public init(socketDirectory: String, helperExecutablePath: String) {
        self.socketDirectory = socketDirectory
        self.helperExecutablePath = helperExecutablePath
    }
}
