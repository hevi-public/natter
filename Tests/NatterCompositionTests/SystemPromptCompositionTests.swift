import Foundation
import NatterAgent
import NatterProtocol
import Testing
@testable import NatterComposition

/// `PipelineBackends.systemPrompt(for:)` (natter#204, 2026-09-28): the voice
/// rules exactly as `ClaudeCLIHarness` states them, and appended sentences
/// naming the display tools (`show` since natter#206 phase B) — only when this
/// launch has a display channel.
struct SystemPromptCompositionTests {
    @Test("without a display channel the prompt is the voice prompt, unchanged, at every capability")
    func noChannelNoSentence() {
        var config = ChatConfig()
        config.displayMCPConfigPath = nil
        config.capability = .readOnly
        #expect(PipelineBackends.systemPrompt(for: config) == voiceSystemPrompt)
        config.capability = .fullAgent
        #expect(PipelineBackends.systemPrompt(for: config) == voiceSystemPrompt + voiceCodingAddendum)
    }

    @Test("with a display channel the display sentences are appended after the voice rules, naming every tool in full")
    func channelAppendsTheSentence() {
        var config = ChatConfig()
        config.displayMCPConfigPath = "/tmp/natter-display/mcp-config.json"
        for capability in [CapabilityLevel.readOnly, .fullAgent] {
            config.capability = capability
            let base = capability == .fullAgent ? voiceSystemPrompt + voiceCodingAddendum : voiceSystemPrompt
            let prompt = PipelineBackends.systemPrompt(for: config)
            #expect(prompt.hasPrefix(base), "the voice rules come first and are untouched")
            let sentence = String(prompt.dropFirst(base.count))
            #expect(sentence == PipelineBackends.displayToolsAddendum)
        }
        let sentence = PipelineBackends.displayToolsAddendum
        #expect(sentence.hasPrefix(" "), "appended to a sentence that ends with a full stop")
        #expect(sentence.contains("mcp__natter-display__show_diff"))
        #expect(sentence.contains("mcp__natter-display__present"))
        #expect(sentence.contains("already showed"), "a question about something shown is answered by showing it again")
        #expect(sentence.contains("mcp__natter-display__show with the markdown template"),
                "natter#206 phase B: show is named in full, with the template to use for reading matter")
        #expect(sentence.contains("mcp__natter-display__show_file for a workspace file"),
                "natter#205: show_file is named in full, and present can drive its panel")
        #expect(sentence.contains("with the graph, chart or timeline template for a diagram, numbers or a trace they should see"),
                "natter#215: one clause for the d3 templates")
        // Only the templates the agent may choose: `diff` and `code` are natter's own, opened by show_diff and show_file.
        for template in CanvasTemplateName.agentSelectable where template != .markdown {
            #expect(sentence.contains(template.rawValue), "the addendum names the \(template) template")
        }
        #expect(!sentence.contains("\n"))
    }
}
