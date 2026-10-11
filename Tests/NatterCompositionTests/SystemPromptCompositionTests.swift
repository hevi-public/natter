import Foundation
import NatterAgent
import NatterProtocol
import NatterSpeech
import Testing
@testable import NatterApp
@testable import NatterComposition

/// `PipelineBackends.systemPrompt(for:)` (natter#204, 2026-09-28): the voice
/// rules exactly as `ClaudeCLIHarness` states them, and appended sentences
/// naming the display tools (`show` since natter#206 phase B) and, since
/// ADR 0021 (2026-10-09), where a reply's code stops and those tools start —
/// only when this launch has a display channel.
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

    @Test("with a display channel the display sentences, then the routing sentence, are appended after the voice rules, naming every tool in full")
    func channelAppendsTheSentence() {
        var config = ChatConfig()
        config.displayMCPConfigPath = "/tmp/natter-display/mcp-config.json"
        for capability in [CapabilityLevel.readOnly, .fullAgent] {
            config.capability = capability
            let base = capability == .fullAgent ? voiceSystemPrompt + voiceCodingAddendum : voiceSystemPrompt
            let prompt = PipelineBackends.systemPrompt(for: config)
            #expect(prompt.hasPrefix(base), "the voice rules come first and are untouched")
            let sentence = String(prompt.dropFirst(base.count))
            #expect(sentence == PipelineBackends.displayToolsAddendum + PipelineBackends.displayRoutingAddendum)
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

    /// Hevi's live check of 2026-10-03 (natter#215): asked to draw an OAuth flow
    /// and narrate it with highlights, the agent said `present` only highlights
    /// lines in files, so it could not highlight a graph's node. That had been
    /// false since natter#205 and #215. The first description of `present` is
    /// where the model read "lines" and stopped, so this pins that sentence, not
    /// the addendum as a whole.
    @Test("the first sentence about present says it highlights what a panel shows, so the model does not take it for lines-only")
    func presentIsIntroducedAsDrivingPanels() throws {
        let addendum = PipelineBackends.displayToolsAddendum
        let stop = try #require(addendum.range(of: ". "), "the addendum has more than one sentence")
        let first = String(addendum[..<stop.lowerBound])
        #expect(first.contains(DisplayMCP.qualifiedName(DisplayMCP.presentToolName)),
                "the first sentence is the one that introduces present")
        #expect(first.contains("walk them through changes, or a panel you showed, with"))
        #expect(first.contains("highlighting lines of the diff or what the panel shows"))
        for target in ["a file's lines", "a graph's node", "a chart's series", "a timeline's range"] {
            #expect(first.contains(target), "present's first description lacks \(target)")
        }
        #expect(first.contains("a panel step names its panel and a focus"))
        #expect(!first.contains("its lines are highlighted"), "the lines-only description is gone")
    }

    // MARK: ADR 0021, part B

    /// Hevi, 2026-10-09: "chat should only show smaller snippets … everything else
    /// should be through the artifacts". The size and where the rest goes are the
    /// display channel's: without it, a tool that is not there would be named.
    @Test("the snippet size and where anything bigger goes appear only with a display channel; the short-snippet rule is always there")
    func routingNeedsAChannel() {
        var config = ChatConfig()
        for capability in [CapabilityLevel.readOnly, .fullAgent] {
            config.capability = capability

            config.displayMCPConfigPath = nil
            let without = PipelineBackends.systemPrompt(for: config)
            #expect(without.contains("keep each one a short snippet"), "\(capability): kept short either way")
            #expect(!without.contains("ten lines"), "\(capability)")
            #expect(!without.contains("Display window"), "\(capability)")
            #expect(!without.contains("mcp__natter-display__"), "\(capability)")
            #expect(!without.contains("After showing something"), "\(capability): nothing is shown without the tools")

            config.displayMCPConfigPath = "/tmp/natter-display/mcp-config.json"
            let with = PipelineBackends.systemPrompt(for: config)
            #expect(with.contains("keep each one a short snippet"), "\(capability)")
            #expect(with.contains("Code or a table in a reply stays a short snippet, about ten lines"), "\(capability)")
            #expect(with.contains("After showing something, say in one sentence what is there."), "\(capability)")
            #expect(with.hasSuffix(PipelineBackends.displayRoutingAddendum), "\(capability): the last thing the agent reads")
        }
    }

    @Test("each kind of thing too big for a reply is sent to its own display tool, by its full name")
    func routingNamesEachTool() {
        let routing = PipelineBackends.displayRoutingAddendum
        let routes = [
            ("a file with ", DisplayMCP.showFileToolName, ","),
            ("a change you made with ", DisplayMCP.showDiffToolName, " (or "),
            ("long text or data with ", DisplayMCP.showToolName, ","),
            ("a walkthrough with ", DisplayMCP.presentToolName, "."),
        ]
        for (purpose, tool, after) in routes {
            #expect(routing.contains(purpose + DisplayMCP.qualifiedName(tool) + after), "\(purpose)\(tool)")
        }
        // 2026-10-10, from the independent review of part B: a change may also be walked through.
        #expect(routing.contains("(or " + DisplayMCP.qualifiedName(DisplayMCP.presentToolName)
                                 + " when you walk them through it)"))
        #expect(routing.hasPrefix(" "), "appended to a sentence that ends with a full stop")
        #expect(!routing.contains("\n"))
        #expect(routing.contains("never pasted into the reply"))
        #expect(routing.hasSuffix("After showing something, say in one sentence what is there."),
                "the last thing the agent reads about the display")
    }

    /// The prompt names the tag in one place and the bubble leaves it out in
    /// another (`ReplySay`, NatterSpeech since natter#251), in two modules that
    /// cannot import each other. This is the one place they meet.
    @Test("the tag the prompt asks the agent to write is the one the bubble leaves out")
    func theTagTheBubbleLeavesOut() throws {
        let example = try #require(voiceSystemPrompt.range(of: "<say>…</say>"), "the prompt shows the tag")
        let tag = String(voiceSystemPrompt[example])
        let reply = "Here you go.\n\n```\nSELECT 1;\n```\n" + tag.replacingOccurrences(of: "…", with: "This selects one.") + "\n"
        #expect(ReplySay(reply).shown == "Here you go.\n\n```\nSELECT 1;\n```\n\n")
        #expect(ReplyReading.shown(reply) == "Here you go.\nSELECT 1;")
    }

    /// The prompt tells the agent never to put the tag inside a sentence (2026-10-10,
    /// from the independent review of part B), because neither half reads it there:
    /// the filter would speak it as text and the bubble shows it as text. This is the
    /// bubble's half of that, taken from the prompt's own example of the tag.
    @Test("a tag inside a sentence, which the prompt forbids, is text to the bubble and shown as it is")
    func aTagInsideASentenceIsText() throws {
        let example = try #require(voiceSystemPrompt.range(of: "<say>…</say>"), "the prompt shows the tag")
        let tag = String(voiceSystemPrompt[example]).replacingOccurrences(of: "…", with: "this lists the files")
        let inside = "First, " + tag + " and then it is done."
        #expect(ReplySay(inside).shown == inside)
        #expect(ReplySay(inside).removed.isEmpty)
        #expect(voiceSystemPrompt.contains("Never put it inside a sentence."))
    }
}
