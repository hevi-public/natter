import Foundation
import NatterProtocol
import Testing
@testable import NatterAgent

/// Pins `HarnessLaunchSpec` → argv: the order the flags were built in inside the
/// former `ClaudeStream.init` before PR 2.2 extracted them, because the CLI is
/// order-sensitive in places (`--settings` must follow its flag, the system
/// prompt must be the value of the last one) and because an argv golden is the
/// cheapest way to notice a moved flag.
struct LaunchArgumentsTests {
    private func arguments(
        _ spec: HarnessLaunchSpec, resolvedExecutable: Bool = true
    ) -> [String] {
        ClaudeCLIHarness.launchArguments(spec, resolvedExecutable: resolvedExecutable)
    }

    @Test("a fully specified read-only launch composes exactly this argv")
    func golden() {
        let spec = HarnessLaunchSpec(
            model: "sonnet",
            resumeSessionID: "7c1c7d3e",
            workspaceDirectory: "/tmp",
            capability: .readOnly,
            privateFolders: [],
            systemPrompt: "PROMPT"
        )
        #expect(arguments(spec) == [
            "-p",
            "--model", "sonnet",
            "--resume", "7c1c7d3e",
            "--permission-prompt-tool", "stdio",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--include-partial-messages",
            "--verbose",
            "--append-system-prompt", "PROMPT",
        ])
    }

    @Test("no model and no resume id means neither flag appears")
    func defaultsOmitFlags() {
        let spec = HarnessLaunchSpec(capability: .readOnly, privateFolders: [], systemPrompt: "P")
        #expect(arguments(spec) == [
            "-p",
            "--permission-prompt-tool", "stdio",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--include-partial-messages",
            "--verbose",
            "--append-system-prompt", "P",
        ])
    }

    /// Without a resolved executable we go through `/usr/bin/env`, so `claude`
    /// is argv[0] and everything else shifts by one.
    @Test("the env fallback puts claude first and changes nothing else")
    func envFallback() {
        let spec = HarnessLaunchSpec(capability: .readOnly, privateFolders: [], systemPrompt: "P")
        #expect(arguments(spec, resolvedExecutable: false)
            == ["claude"] + arguments(spec))
    }

    @Test("the restriction flags sit between the resume id and the stream-json tail")
    func restrictionFlagsInTheMiddle() {
        let spec = HarnessLaunchSpec(
            model: "m", resumeSessionID: "s", capability: .fullAgent,
            privateFolders: ["/nowhere/private"], systemPrompt: "P"
        )
        let args = arguments(spec)
        let restrictions = ClaudeCLIHarness.restrictionArguments(
            capability: .fullAgent,
            privateFolders: ["/nowhere/private"],
            workspaceDirectory: nil
        )
        #expect(args.firstIndex(of: "--permission-prompt-tool") == 5)   // -p, --model m, --resume s
        #expect(elidingSettingsJSON(Array(args[5..<(5 + restrictions.count)]))
            == elidingSettingsJSON(restrictions))
        #expect(args.suffix(8) == [
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--include-partial-messages",
            "--verbose",
            "--append-system-prompt", "P",
        ])
    }

    /// The `--settings` value is a JSON object whose key order
    /// `JSONSerialization` does not promise, so two calls can differ as
    /// strings while meaning the same thing; `RestrictionArgumentsTests` is
    /// where its content is pinned.
    private func elidingSettingsJSON(_ arguments: [String]) -> [String] {
        guard let at = arguments.firstIndex(of: "--settings"), at + 1 < arguments.count else {
            return arguments
        }
        var elided = arguments
        elided[at + 1] = "<settings>"
        return elided
    }

    @Test("the system prompt is passed through byte for byte, however long")
    func promptVerbatim() {
        let composed = voiceSystemPrompt + voiceCodingAddendum
        let spec = HarnessLaunchSpec(capability: .fullAgent, privateFolders: [], systemPrompt: composed)
        #expect(arguments(spec).last == composed)
    }

    /// The caller composes `voice + addendum` for `.fullAgent` (PipelineBackends),
    /// which only reads correctly because the addendum opens with a space. A
    /// trimmed constant would run two sentences together.
    @Test("the coding addendum starts with the space that joins it to the base prompt")
    func addendumJoinsCleanly() {
        #expect(voiceCodingAddendum.hasPrefix(" "))
        #expect(!voiceSystemPrompt.hasSuffix(" "))
        #expect((voiceSystemPrompt + voiceCodingAddendum)
            .contains("what it does. You may use your tools"))
    }

    // MARK: the display channel (ADR 0018, natter#202)

    @Test("a nil displayMCPConfigPath (the default) leaves the argv byte-identical to before it existed")
    func nilDisplayMCPConfigPathIsInvisible() {
        let spec = HarnessLaunchSpec(
            model: "sonnet", resumeSessionID: "7c1c7d3e", workspaceDirectory: "/tmp",
            capability: .readOnly, privateFolders: [], systemPrompt: "PROMPT")
        #expect(arguments(spec) == [
            "-p",
            "--model", "sonnet",
            "--resume", "7c1c7d3e",
            "--permission-prompt-tool", "stdio",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--include-partial-messages",
            "--verbose",
            "--append-system-prompt", "PROMPT",
        ])
    }

    @Test("a displayMCPConfigPath adds --mcp-config right after --permission-prompt-tool stdio")
    func displayMCPConfigPathAddsTheFlagInPlace() {
        let spec = HarnessLaunchSpec(
            capability: .readOnly, privateFolders: [], systemPrompt: "P",
            displayMCPConfigPath: "/private/tmp/nd-1/mcp-config.json")
        let args = arguments(spec)
        #expect(args == [
            "-p",
            "--permission-prompt-tool", "stdio",
            "--mcp-config", "/private/tmp/nd-1/mcp-config.json",
            "--allowedTools", "mcp__natter-display",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--include-partial-messages",
            "--verbose",
            "--append-system-prompt", "P",
        ])
    }
}
