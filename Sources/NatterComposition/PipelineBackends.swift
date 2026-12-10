import Foundation
import NatterAgent
import NatterAudio
import NatterClient
import NatterProtocol
import NatterSpeech
import NatterSupport

// MARK: - the host's replaceable edges (plan §3 PR 0.6)

/// The agent backends, one per `HarnessKind` (ADR 0023). `let`s rather than a
/// fresh value per launch because they are stateless.
private let claudeHarnessFactory = ClaudeCLIHarnessFactory()
private let copilotHarnessFactory = CopilotCLIHarnessFactory()

/// The factory for a conversation's harness. A switch, so a third kind does
/// not compile until it has one.
func harnessFactory(for kind: HarnessKind) -> any AgentHarnessFactory {
    switch kind {
    case .claudeCLI: return claudeHarnessFactory
    case .copilotCLI: return copilotHarnessFactory
    }
}

/// Factories for the four things `VoiceSession.startPipeline` builds that need
/// a device, a model or a process: the audio graph, the recognizer, the
/// synthesizer and the agent harness — plus the two startup prerequisites
/// that only exist for a live machine (the microphone TCC prompt and the
/// local-voice venv). `.live` is today's construction, byte-for-byte in what
/// it logs; `.headless` runs the whole session on a Mac with no microphone and
/// no speakers (`natter chat --headless`), against the real `claude`.
///
/// Three of the four moved to `NatterClient.ClientBackends` in PR 8.1 and are
/// reached through `client` here: they are client-side factories, and §1.2 puts them
/// beside the client. The agent factory could not follow — it spawns a
/// `NatterAgent.AgentHarness`, which is a SERVER concern a client module may not
/// import — so what is left on this type is that factory plus the composition of the
/// two halves, which is exactly what this target is for.
///
/// `harness` takes the whole `ChatConfig` (the launch spec is built from the
/// per-conversation half plus `resumeSessionID`, which `VoiceSession` overwrites at
/// every launch with the id `SessionServer.launchHarness` picked — natter#165); the
/// client factories take `ClientAudioConfig`, and the forwarding accessors below
/// hand them that half.
///
/// Stored properties are internal on purpose: tests (`@testable`) assemble
/// their own mix (null audio + `ScriptedHarness`), product code picks one of
/// the two presets — an injectable harness is not something an app-level
/// caller should be able to swap.
public struct PipelineBackends: Sendable {
    /// One live agent session (PR 2.2: `NatterAgent.AgentHarness`, whose events
    /// are `HarnessEvent` — the vocabulary the host's pump maps one to one).
    typealias Harness = any AgentHarness

    /// The three device factories and the two live-machine prerequisites
    /// (`NatterClient.ClientBackends`).
    var client: ClientBackends
    var harness: @Sendable (ChatConfig) throws -> Harness

    init(client: ClientBackends, harness: @escaping @Sendable (ChatConfig) throws -> Harness) {
        self.client = client
        self.harness = harness
    }

    /// The flat seam a test assembles its own mix through (`@testable`): null audio
    /// and a scripted recognizer beside a `ScriptedHarness`. Kept when PR 8.1 split
    /// the struct in two, because the one caller that mixes a client fake and an
    /// agent fake in a single breath should not have to spell the split — and
    /// because a test target would otherwise need an edge to NatterClient purely to
    /// name `ClientBackends`.
    init(
        microphoneAuthorization: @escaping @Sendable () async throws -> Void,
        provisionsLocalVoices: Bool,
        speechSource: @escaping @Sendable (ClientAudioConfig) async throws -> any SpeechSource,
        audio: @escaping @Sendable () throws -> any AudioBackend,
        harness: @escaping @Sendable (ChatConfig) throws -> Harness,
        synthesizer: @escaping @Sendable (ClientAudioConfig) throws -> any Synthesizer
    ) {
        self.init(
            client: ClientBackends(
                microphoneAuthorization: microphoneAuthorization,
                provisionsLocalVoices: provisionsLocalVoices,
                speechSource: speechSource,
                audio: audio,
                synthesizer: synthesizer),
            harness: harness)
    }

    // The five accessors `startPipeline` reads, so its call sites are unchanged by
    // the split and the per-device half is selected in one place.
    var microphoneAuthorization: @Sendable () async throws -> Void { client.microphoneAuthorization }
    var provisionsLocalVoices: Bool { client.provisionsLocalVoices }
    var recordsSpeechTiming: Bool { client.recordsSpeechTiming }
    func speechSource(_ config: ChatConfig) async throws -> any SpeechSource {
        try await client.speechSource(config.audio)
    }
    func audio() throws -> any AudioBackend { try client.audio() }
    func synthesizer(_ config: ChatConfig) throws -> any Synthesizer {
        try client.synthesizer(config.audio)
    }

    /// Today's construction, unchanged: the `ClaudeCLIHarness` launch spec beside
    /// `ClientBackends.live`'s devices.
    public static let live = PipelineBackends(
        client: .live,
        harness: { config in
            // The system prompt is composed HERE, by the caller, exactly as
            // `ClaudeStream.init` composed it before PR 2.2; a `PromptLibrary`
            // takes the job over with #52/#53 (NatterAgent module comment).
            try harnessFactory(for: config.harness).launch(HarnessLaunchSpec(
                model: launchModel(for: config),
                resumeSessionID: config.resumeSessionID,
                workspaceDirectory: config.workspaceDirectory,
                capability: config.harness.clamped(config.capability),
                privateFolders: config.privateFolders,
                systemPrompt: systemPrompt(for: config),
                // ADR 0018, natter#202 phase B: nil unless `VoiceSession.startPipeline`
                // resolved a `DisplayChannel` from `config.displayOptions` —
                // see `HarnessLaunchSpec.displayMCPConfigPath`'s own doc
                // comment for why nil here adds no launch flag at all.
                displayMCPConfigPath: config.displayMCPConfigPath
            ))
        }
    )

    /// The system prompt a launch gets: `voiceSystemPrompt`, plus
    /// `voiceCodingAddendum` for `.fullAgent` (both `ClaudeCLIHarness`'s),
    /// plus `displayToolsAddendum` and `displayRoutingAddendum` when this launch
    /// has a display channel. Pure, so it is tested without launching `claude`.
    ///
    /// The channel is `displayMCPConfigPath`, not `config.displayOptions`: it is
    /// set only once the channel exists, so a launch whose setup failed is not
    /// told about tools it does not have (ADR 0021 decision 8 says "configured").
    ///
    /// The display sentences name the tools as the conversation's harness shows
    /// them to its model (`DisplayMCP.qualifiedName(_:for:)`, ADR 0023): for
    /// Claude Code they are the two constants below, byte for byte.
    static func systemPrompt(for config: ChatConfig) -> String {
        var prompt = config.capability == .fullAgent
            ? voiceSystemPrompt + voiceCodingAddendum
            : voiceSystemPrompt
        if config.displayMCPConfigPath != nil {
            let harness = config.harness
            let naming: (String) -> String = { DisplayMCP.qualifiedName($0, for: harness) }
            prompt += displayToolsText(naming: naming) + displayRoutingText(naming: naming)
        }
        return prompt
    }

    /// The model a launch asks its harness for. `ConversationConfig.model` is a
    /// Claude tier alias or id, and the app fills in its own Claude default, so
    /// it means nothing to Copilot: a Copilot conversation runs the model
    /// Copilot itself is set to (its `/model`, or `COPILOT_MODEL`) until natter
    /// has a model list per harness (ADR 0023 decision 6).
    static func launchModel(for config: ChatConfig) -> String? {
        switch config.harness {
        case .claudeCLI: return config.model
        case .copilotCLI: return nil
        }
    }

    /// Sentences telling the agent the display tools exist and when to use
    /// them (natter#204, 2026-09-28; natter#206 phase B added the third, for
    /// `show`, on 2026-10-03; natter#205 added one clause to it, for `show_file`
    /// and present's panel steps, and natter#215 another, for the d3 templates,
    /// the same day). The second came from Hevi's live test the
    /// same day: asked "what did you say in step two?" after a presentation, the
    /// agent answered in words and re-showed the lines only when asked to. By their full `mcp__natter-display__…` names, because the
    /// CLI defers MCP tools behind ToolSearch, and a model that does not know a
    /// tool's name does not go looking for it (the probe's model searched
    /// before its first call). The first sentence names panels since Hevi's live
    /// check of 2026-10-03 (natter#215, ADR 0019 item 6): the agent had read
    /// `present` as lines-only and declined to narrate a graph. Appended, never
    /// woven into the voice rules: it adds tools, it does not change how
    /// replies are written. Only when `displayMCPConfigPath` is set — without a
    /// channel the tools do not exist.
    static let displayToolsAddendum = displayToolsText(naming: { DisplayMCP.qualifiedName($0) })

    /// `displayToolsAddendum`, with each tool named by `name` (ADR 0023): the
    /// sentences are one text, and only the spelling of a tool's name is the
    /// harness's.
    static func displayToolsText(naming name: (String) -> String) -> String {
        """
         You can show the user the workspace diff with \
        \(name(DisplayMCP.showDiffToolName)), and walk them through \
        changes, or a panel you showed, with \
        \(name(DisplayMCP.presentToolName)), which speaks each short \
        step aloud while highlighting lines of the diff or what the panel shows (a file's \
        lines, a graph's node, a chart's series, a timeline's range); a panel step names \
        its panel and a focus. Prefer present when \
        explaining changes you made. When the user asks about something you already \
        showed, show it again with present instead of only answering in words. Use \
        \(name(DisplayMCP.showToolName)) with the markdown template \
        for a document, notes or a summary the user should read, with the graph, chart \
        or timeline template for a diagram, numbers or a trace they should see, and \
        \(name(DisplayMCP.showFileToolName)) for a workspace file, whose \
        panel present's steps can then highlight.
        """
    }

    /// Where a reply's code and tables stop and the display tools start (ADR 0021
    /// decision 8, 2026-10-09; Hevi: "chat should only show smaller snippets …
    /// everything else should be through the artifacts"). The voice rules already
    /// say a block in a reply is a short snippet; this adds the size, and where
    /// anything bigger goes, by full tool names for the reason `displayToolsAddendum`
    /// gives. Appended after it, since it names the same four tools, and only with
    /// the tools: without a channel a size limit would point at nothing. The
    /// tools' own descriptions call the place they show things the Display window.
    ///
    /// Reworded 2026-10-10, from the independent review of part B: "a change you
    /// made" may go to `present` as well as `show_diff` (`displayToolsAddendum`
    /// says to prefer `present` when explaining changes, and the two now point the
    /// same way), and the last sentence asks for one spoken sentence on what was
    /// shown. Both are channel-only: they name the tools.
    static let displayRoutingAddendum = displayRoutingText(naming: { DisplayMCP.qualifiedName($0) })

    /// `displayRoutingAddendum`, with each tool named by `name`.
    static func displayRoutingText(naming name: (String) -> String) -> String {
        """
         Code or a table in a reply stays a short snippet, about ten lines; \
        anything longer is shown in the Display window instead, never pasted into the \
        reply: a file with \(name(DisplayMCP.showFileToolName)), a \
        change you made with \(name(DisplayMCP.showDiffToolName)) (or \
        \(name(DisplayMCP.presentToolName)) when you walk them through \
        it), long text or data with \(name(DisplayMCP.showToolName)), a \
        walkthrough with \(name(DisplayMCP.presentToolName)). After \
        showing something, say in one sentence what is there.
        """
    }

    /// No microphone, no speakers, no local voices — and the real `claude`.
    /// What `scripts/verify-typed.sh --headless` runs.
    public static let headless = PipelineBackends(client: .headless, harness: live.harness)
}
