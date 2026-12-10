import Foundation
import NatterAgent
import NatterProtocol
import Testing
@testable import NatterApp
@testable import NatterComposition

/// Which agent a conversation launches, and what changes with it (ADR 0023):
/// the factory, the names the system prompt calls the display tools by, and
/// the model argument.
struct HarnessSelectionTests {
    @Test("a conversation runs Claude Code unless it says otherwise, and stores nothing for the default")
    func claudeIsTheDefault() {
        var config = ChatConfig()
        #expect(config.harness == .claudeCLI)
        #expect(config.conversation.harness == nil)
        config.harness = .copilotCLI
        #expect(config.conversation.harness == .copilotCLI)
        config.harness = .claudeCLI
        #expect(config.conversation.harness == nil)
    }

    @Test("each harness kind has its own factory", arguments: HarnessKind.allCases)
    func factoryPerKind(kind: HarnessKind) {
        #expect(harnessFactory(for: kind).kind == kind)
    }

    @Test("a Claude conversation's prompt is the same bytes whether or not the harness is spelled out")
    func claudePromptUnchanged() {
        var config = ChatConfig()
        config.capability = .fullAgent
        config.displayMCPConfigPath = "/tmp/natter-display/mcp-config.json"
        let implicit = PipelineBackends.systemPrompt(for: config)
        config.harness = .claudeCLI
        #expect(PipelineBackends.systemPrompt(for: config) == implicit)
        #expect(implicit == voiceSystemPrompt + voiceCodingAddendum
            + PipelineBackends.displayToolsAddendum + PipelineBackends.displayRoutingAddendum)
    }

    @Test("a Copilot conversation's prompt names the display tools Copilot's way, and never Claude's")
    func copilotPromptNamesItsOwnTools() {
        var config = ChatConfig()
        config.harness = .copilotCLI
        config.displayMCPConfigPath = "/tmp/natter-display/mcp-config.json"
        let prompt = PipelineBackends.systemPrompt(for: config)
        #expect(prompt.hasPrefix(voiceSystemPrompt))
        for tool in [DisplayMCP.showDiffToolName, DisplayMCP.presentToolName,
                     DisplayMCP.showToolName, DisplayMCP.showFileToolName] {
            #expect(prompt.contains("natter-display-\(tool)"), "\(tool)")
        }
        #expect(!prompt.contains("mcp__"))
        // One text, two spellings: swapping the names back gives Claude's.
        var claude = config
        claude.harness = .claudeCLI
        #expect(prompt.replacingOccurrences(of: "natter-display-", with: "mcp__natter-display__")
            == PipelineBackends.systemPrompt(for: claude))
    }

    @Test("without a display channel a Copilot conversation's prompt is the voice prompt alone")
    func copilotWithoutChannel() {
        var config = ChatConfig()
        config.harness = .copilotCLI
        #expect(PipelineBackends.systemPrompt(for: config) == voiceSystemPrompt)
    }

    @Test("natter's model name goes to Claude and is withheld from Copilot")
    func modelIsClaudes() {
        var config = ChatConfig()
        config.model = "sonnet"
        #expect(PipelineBackends.launchModel(for: config) == "sonnet")
        config.harness = .copilotCLI
        #expect(PipelineBackends.launchModel(for: config) == nil)
    }

    /// A session id is the agent's own: Copilot cannot load Claude's, nor the
    /// other way round. The app's per-chat picker goes through this.
    @Test("a chat that changes agent resumes nothing; one that keeps its agent resumes the freshest id")
    func switchingAgentsStartsANewSession() {
        #expect(AppModel.resumeSessionID(harnessChanged: true, final: "live", stored: "old") == nil)
        #expect(AppModel.resumeSessionID(harnessChanged: false, final: "live", stored: "old") == "live")
        #expect(AppModel.resumeSessionID(harnessChanged: false, final: nil, stored: "old") == "old")
    }

    /// Owner decision, 2026-12-02 (ADR 0023 decision 5).
    @Test("Copilot offers no Full agent, and a level it does not offer is narrowed, never widened")
    func copilotHasNoFullAgent() {
        #expect(HarnessKind.claudeCLI.capabilityLevels == CapabilityLevel.allCases)
        #expect(HarnessKind.copilotCLI.capabilityLevels == [.readOnly, .editWorkspace])
        #expect(HarnessKind.copilotCLI.clamped(.fullAgent) == .editWorkspace)
        for level in CapabilityLevel.allCases {
            #expect(HarnessKind.claudeCLI.clamped(level) == level)
            if level != .fullAgent { #expect(HarnessKind.copilotCLI.clamped(level) == level) }
        }
    }

    @Test("the settings list shows every agent's rules, Claude Code's first, each under its own agent")
    func standingRulesAreListedPerAgent() {
        let rules = SettingsSheet.standingRules([.copilotCLI: ["Edit", "Bash"], .claudeCLI: ["Read"]])
        #expect(rules.map(\.id) == ["claudeCLI/Read", "copilotCLI/Bash", "copilotCLI/Edit"])
        #expect(SettingsSheet.standingRules([:]).isEmpty)
    }

    @Test("the harness survives the stored record, and a record without one is Claude's")
    func storedRecord() throws {
        var conversation = ConversationConfig()
        let before = try JSONEncoder().encode(conversation)
        #expect(!String(decoding: before, as: UTF8.self).contains("harness"))
        conversation.harness = .copilotCLI
        let data = try JSONEncoder().encode(conversation)
        #expect(try JSONDecoder().decode(ConversationConfig.self, from: data).harness == .copilotCLI)
        #expect(try JSONDecoder().decode(ConversationConfig.self, from: before).resolvedHarness == .claudeCLI)
        // A harness a later build added costs the field, not the conversation.
        let unknown = Data(#"{"capability":"edit","harness":"someFutureCLI"}"#.utf8)
        let decoded = try JSONDecoder().decode(ConversationConfig.self, from: unknown)
        #expect(decoded.harness == nil)
        #expect(decoded.capability == .editWorkspace)
    }
}
