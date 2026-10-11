import Foundation
import NatterProtocol

/// Everything the agent says, in order.
///
/// The case list is `ClaudeStream.StreamEvent`'s, verbatim (PR 2.2, plan §3):
/// the provisional 0.6 protocol had to be generic over its event type because
/// `PermissionAsk` still lived in SpeechChatCore; it is in NatterProtocol
/// since PR 2.1, so the vocabulary can be concrete.
///
/// It is still Claude-shaped. The harness-neutral vocabulary of the design doc
/// (§D.1: `toolStarted(ToolActivityRef)`, `approvalRequested(ToolInvocation)`,
/// `artifact`, `turnDone(TurnOutcome)` with an `.interrupted` outcome) arrives
/// with NatterConversation in Phase 5, where the engine's event enum and its
/// flight-recorder lines change together; renaming a case here alone would
/// change a trace line the `verify-*.sh` probes grep for and nothing else.
public enum HarnessEvent: Sendable {
    /// The session's init event. `model` is what the CLI actually
    /// resolved the launch argument to — the only way to learn what an
    /// alias like "sonnet" means today.
    case ready(session: String, model: String?)
    case delta(String)
    case blockDone
    /// The agent called a tool, with the argument read the way a
    /// `permissionAsk`'s is (`ClaudePermissionRequest.rawArgument`), so the
    /// transcript line and the approval describe the call from the same
    /// fields (natter#167). `fileEdit` is the call's input as a file change
    /// when it is one (Edit, MultiEdit, Write), for the Changes window; nil
    /// otherwise (ADR 0017).
    case toolUse(
        name: String, rawArgument: String, rawArgumentIsStructured: Bool,
        fileEdit: FileEdit? = nil)
    /// A tool needs the user's permission. The subprocess PARKS the turn
    /// until `respond(permission:...)` answers — verified: an ask held
    /// for 20s then allowed still ran the tool in the same turn.
    case permissionAsk(PermissionAsk)
    /// The CLI withdrew a pending ask (its turn was interrupted).
    case permissionCancelled(requestID: String)
    case turnDone(isError: Bool, message: String?)
    case died(String)
}

/// One live agent session: a process (or a script, in tests) that streams
/// `HarnessEvent`s and takes four control calls.
///
/// This is the design doc's `HarnessSession` (§D.1) under the name PR 0.6 gave
/// it; `AgentHarnessFactory` below is that document's `AgentHarness`. The pair
/// keeps its 0.6 names so the engine's call sites and `ScriptedHarness` did
/// not have to be rewritten twice; Phase 5 renames them with the vocabulary
/// change, when `Conversation` owns the session.
///
/// Every control method is synchronous and non-throwing on purpose: the
/// engine's `handle(_:)` and `stopInternal()` have zero awaits (G2/G3,
/// docs/archive/actor-refactor-spec.md Part C), so writes are fire-and-forget and a
/// failure comes back as `.died` or `.turnDone(isError: true)` instead.
public protocol AgentHarness: AnyObject, Sendable {
    /// Everything the agent says, in order; finishes when the session ends.
    var events: AsyncStream<HarnessEvent> { get }

    /// One user turn: the user's words, and natter's own `notes` to the agent
    /// ahead of them (natter#211). Each note is the harness's to keep apart
    /// from the user's words on the wire — `ClaudeCLIHarness` sends each as its
    /// own text block before the user's — and none of them is ever part of
    /// what natter shows as the user's turn.
    func send(_ text: String, notes: [String])

    /// Answers a parked tool-permission request. `message` is the denial text
    /// the model sees; ignored when `allow` is true.
    ///
    /// A bare `Bool`, because this is the agent's wire and this module sits below
    /// `NatterApprovals`. Production calls it from one place,
    /// `SessionServer.harnessRespond(_:)`, which takes an `ApprovalResponse` and
    /// so cannot pass on an `allow` that nobody gave (natter#140);
    /// `scripts/check-architecture.py` rule 8 fails the build on a second
    /// production caller.
    func respond(permission requestID: String, allow: Bool, message: String?)

    /// Asks the agent to stop generating the current turn.
    func interrupt()

    /// Ends the session; `events` finishes some time after.
    func shutdown()
}

extension AgentHarness {
    /// One user turn with no note from natter.
    public func send(_ text: String) {
        send(text, notes: [])
    }
}

/// Which agent a harness drives. `copilotCLI` (design doc §D.1) arrives with
/// the second harness (plan §1.7), not before: an unused case is a claim about
/// code that does not exist.
public enum HarnessKind: String, Codable, Sendable {
    case claudeCLI
}

/// What a harness can do, so a conversation degrades explicitly instead of
/// silently (design doc §D.1). Only `ClaudeCLIHarness` fills it in today, and
/// nothing reads it yet — the conversation-side handling of a missing
/// capability (a notice on launch without `promptsForApproval`, conventions
/// prepended to the first send without `acceptsSystemPrompt`) is Phase 5.
public struct HarnessCapabilities: Sendable, Equatable {
    /// `claude --resume <id>`.
    public var resumesSessions: Bool
    /// A control request that stops the current turn.
    public var interrupts: Bool
    /// `--permission-prompt-tool stdio` or an equivalent: asks reach us
    /// instead of being auto-denied.
    public var promptsForApproval: Bool
    public var streamsDeltas: Bool
    public var reportsToolUse: Bool
    /// `--append-system-prompt`.
    public var acceptsSystemPrompt: Bool
    /// The harness has a Natter-artifact tool it can call. Nothing does yet.
    public var emitsArtifacts: Bool

    public init(
        resumesSessions: Bool,
        interrupts: Bool,
        promptsForApproval: Bool,
        streamsDeltas: Bool,
        reportsToolUse: Bool,
        acceptsSystemPrompt: Bool,
        emitsArtifacts: Bool
    ) {
        self.resumesSessions = resumesSessions
        self.interrupts = interrupts
        self.promptsForApproval = promptsForApproval
        self.streamsDeltas = streamsDeltas
        self.reportsToolUse = reportsToolUse
        self.acceptsSystemPrompt = acceptsSystemPrompt
        self.emitsArtifacts = emitsArtifacts
    }
}

/// What to launch a session with. The fields are exactly what `ClaudeStream`'s
/// initialiser took (plus the system prompt, which it composed itself), so
/// PR 2.2 is a move and not a redesign; `ModelChoice` and a structured
/// `SystemPrompt` (design doc §D.1) wait for #52/#53.
public struct HarnessLaunchSpec: Sendable, Equatable {
    /// Exact claude model id or an alias; nil = the harness's own default.
    public var model: String?
    public var resumeSessionID: String?
    /// Pins the subprocess cwd; nil = this process's.
    public var workspaceDirectory: String?
    public var capability: CapabilityLevel
    /// Folders the session may never read, at any capability level.
    public var privateFolders: [String]
    /// Composed by the caller and passed through verbatim — today that is
    /// `voiceSystemPrompt` plus, for `.fullAgent`, `voiceCodingAddendum`
    /// (see `ClaudeCLIHarness`), plus, when `displayMCPConfigPath` is set, the
    /// sentences naming the display tools by their full MCP names and, after
    /// them, where a reply's code stops and those tools start
    /// (`PipelineBackends.systemPrompt(for:)` in NatterComposition, natter#204,
    /// 2026-09-28; the second part ADR 0021, 2026-10-09). A `PromptLibrary`
    /// composes it from editable files once #52/#53 land.
    public var systemPrompt: String

    /// The `--mcp-config` file for this session's agent-driven display
    /// channel (ADR 0018, natter#202) — `DisplayChannel.configFilePath`, a
    /// file `NatterAgent` never opens or interprets, only hands to `claude`.
    /// nil is safe to default: it adds NO launch flag at all
    /// (`ClaudeCLIHarness.restrictionArguments`), so every existing launch
    /// spec is unaffected until a caller opts in — unlike `capability` and
    /// `privateFolders` below, a nil here cannot widen what the agent may
    /// DO, only whether one additional, auto-approved, non-approval-path
    /// tool exists at all.
    public var displayMCPConfigPath: String?

    /// `capability`, `privateFolders` and `systemPrompt` carry no defaults
    /// deliberately: defaulting the first two is how a launch site silently
    /// ends up with a wider capability or an empty deny list (security
    /// checklist question 9). Only the genuinely optional fields — the
    /// model, the session to resume, the workspace, and the display config
    /// path (see its own doc comment above) — may be omitted.
    public init(
        model: String? = nil,
        resumeSessionID: String? = nil,
        workspaceDirectory: String? = nil,
        capability: CapabilityLevel,
        privateFolders: [String],
        systemPrompt: String,
        displayMCPConfigPath: String? = nil
    ) {
        self.model = model
        self.resumeSessionID = resumeSessionID
        self.workspaceDirectory = workspaceDirectory
        self.capability = capability
        self.privateFolders = privateFolders
        self.systemPrompt = systemPrompt
        self.displayMCPConfigPath = displayMCPConfigPath
    }
}

/// Spawns sessions of one kind. The design doc calls this `AgentHarness`
/// (§D.1); see the naming note on `AgentHarness` above.
public protocol AgentHarnessFactory: Sendable {
    var kind: HarnessKind { get }
    var capabilities: HarnessCapabilities { get }
    func launch(_ spec: HarnessLaunchSpec) throws -> any AgentHarness
}
