import Foundation
import NatterAgent
import NatterProtocol
import Testing

/// Pins `ClaudeCLIHarness.restrictionArguments`: the one function that turns a
/// capability level and the private-folder list into claude launch flags.
/// Enforcement lives in Claude Code and the Seatbelt sandbox; this is the
/// contract we hand them. Moved here with the function in PR 2.2; the
/// assertions are unchanged, and the suite is tagged `.security` now that
/// `Tags.swift` exists in this target (the checklist already treated it as
/// one: `docs/SECURITY-REVIEW-CHECKLIST.md` question 9).
@Suite(.tags(.security))
struct RestrictionArgumentsTests {
    /// Absolute, non-existent paths: no `~` expansion and nothing on disk
    /// to standardise against, so the expectations are exact.
    static let privateFolders = ["/nowhere/private/Documents", "/nowhere/private/.ssh"]

    private func arguments(
        _ capability: CapabilityLevel,
        privateFolders: [String] = privateFolders,
        workspace: String? = nil,
        displayMCPConfigPath: String? = nil
    ) -> [String] {
        ClaudeCLIHarness.restrictionArguments(
            capability: capability, privateFolders: privateFolders, workspaceDirectory: workspace,
            displayMCPConfigPath: displayMCPConfigPath)
    }

    /// The value following `flag`, if present.
    private func value(of flag: String, in arguments: [String]) -> String? {
        guard let at = arguments.firstIndex(of: flag), at + 1 < arguments.count else { return nil }
        return arguments[at + 1]
    }

    private func settings(in arguments: [String]) throws -> [String: Any] {
        let json = try #require(value(of: "--settings", in: arguments))
        return try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    @Test("every level routes permission asks to us over stdio", arguments: CapabilityLevel.allCases)
    func permissionPromptToolAlways(level: CapabilityLevel) {
        let args = arguments(level)
        #expect(args.prefix(2) == ["--permission-prompt-tool", "stdio"])
    }

    @Test("read-only pre-grants nothing")
    func readOnlyGrantsNothing() {
        let args = arguments(.readOnly)
        #expect(!args.contains("--allowedTools"))
        #expect(!args.contains("--permission-mode"))
        #expect(!args.contains("--disallowedTools"))
    }

    @Test("edit-workspace accepts edits and nothing more")
    func editWorkspace() {
        let args = arguments(.editWorkspace)
        #expect(value(of: "--permission-mode", in: args) == "acceptEdits")
        #expect(!args.contains("--allowedTools"))
        #expect(!args.contains("--disallowedTools"))
    }

    @Test("full-agent allows the tool set, denies destructive rm and enables the sandbox")
    func fullAgent() throws {
        let args = arguments(.fullAgent)
        #expect(value(of: "--permission-mode", in: args) == "acceptEdits")
        #expect(value(of: "--allowedTools", in: args) == "Bash,Read,Edit,Write,Glob,Grep")
        #expect(value(of: "--disallowedTools", in: args) == "Bash(rm -rf *)")
        let sandbox = try #require(try settings(in: args)["sandbox"] as? [String: Any])
        #expect(sandbox["enabled"] as? Bool == true)
        #expect(sandbox["allowUnsandboxedCommands"] as? Bool == false)
        #expect(sandbox["filesystem"] as? [String: [String]] == ["denyRead": Self.privateFolders])
    }

    @Test("every private folder yields an exact and a subtree Read deny rule", arguments: CapabilityLevel.allCases)
    func denyRulesPerFolder(level: CapabilityLevel) throws {
        let permissions = try #require(try settings(in: arguments(level))["permissions"] as? [String: [String]])
        let deny = try #require(permissions["deny"])
        for folder in Self.privateFolders {
            #expect(deny.contains("Read(/\(folder))"))
            #expect(deny.contains("Read(/\(folder)/**)"))
        }
        #expect(deny.count == Self.privateFolders.count * 2)
    }

    @Test("a workspace inside a private folder skips that folder only")
    func workspaceInsidePrivateFolderSkipsIt() throws {
        let args = arguments(.fullAgent, workspace: "/nowhere/private/Documents/project")
        let permissions = try #require(try settings(in: args)["permissions"] as? [String: [String]])
        #expect(permissions["deny"] == ["Read(//nowhere/private/.ssh)", "Read(//nowhere/private/.ssh/**)"])
        let sandbox = try #require(try settings(in: args)["sandbox"] as? [String: Any])
        #expect(sandbox["filesystem"] as? [String: [String]] == ["denyRead": ["/nowhere/private/.ssh"]])
    }

    @Test("a workspace that IS the private folder skips it too")
    func workspaceEqualToPrivateFolderSkipsIt() throws {
        let args = arguments(.readOnly, privateFolders: ["/nowhere/private/Documents"], workspace: "/nowhere/private/Documents")
        #expect(!args.contains("--settings"))
    }

    @Test("a sibling path that merely shares a prefix is still denied")
    func prefixSiblingStillDenied() throws {
        let args = arguments(.readOnly, privateFolders: ["/nowhere/private/Doc"], workspace: "/nowhere/private/Documents")
        let permissions = try #require(try settings(in: args)["permissions"] as? [String: [String]])
        #expect(permissions["deny"] == ["Read(//nowhere/private/Doc)", "Read(//nowhere/private/Doc/**)"])
    }

    @Test("tilde expands to the home directory")
    func tildeExpands() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let args = arguments(.readOnly, privateFolders: ["~/.zsh_history"])
        let permissions = try #require(try settings(in: args)["permissions"] as? [String: [String]])
        #expect(permissions["deny"] == ["Read(/\(home)/.zsh_history)", "Read(/\(home)/.zsh_history/**)"])
    }

    @Test("no private folders and no sandbox means no --settings at all")
    func noSettingsWhenNothingToSay() {
        #expect(!arguments(.readOnly, privateFolders: []).contains("--settings"))
        #expect(!arguments(.editWorkspace, privateFolders: []).contains("--settings"))
        // full-agent always carries the sandbox block.
        #expect(arguments(.fullAgent, privateFolders: []).contains("--settings"))
    }

    /// The whole argument list per capability, byte for byte.
    ///
    /// The property this pins is "a capability never widens by phrase"
    /// (`docs/SECURITY-REVIEW-CHECKLIST.md` question 9): the function's
    /// parameters are a `CapabilityLevel`, the user's private-folder list and
    /// the workspace path — there is nothing in its signature the agent's
    /// output can reach, and the per-level flag set is fixed. A golden list
    /// fails on an added flag as loudly as on a removed one, which a
    /// `contains` assertion does not.
    @Test("the flags per capability are exactly these", arguments: CapabilityLevel.allCases)
    func goldenPerCapability(level: CapabilityLevel) throws {
        let deny = """
        {"permissions":{"deny":["Read(//nowhere/private/Documents)",\
        "Read(//nowhere/private/Documents/**)","Read(//nowhere/private/.ssh)",\
        "Read(//nowhere/private/.ssh/**)"]}}
        """
        let denyAndSandbox = """
        {"permissions":{"deny":["Read(//nowhere/private/Documents)",\
        "Read(//nowhere/private/Documents/**)","Read(//nowhere/private/.ssh)",\
        "Read(//nowhere/private/.ssh/**)"]},"sandbox":\
        {"allowUnsandboxedCommands":false,"enabled":true,\
        "filesystem":{"denyRead":["/nowhere/private/Documents","/nowhere/private/.ssh"]}}}
        """
        let golden: [String]
        switch level {
        case .readOnly:
            golden = ["--permission-prompt-tool", "stdio", "--settings", deny]
        case .editWorkspace:
            golden = [
                "--permission-prompt-tool", "stdio",
                "--permission-mode", "acceptEdits",
                "--settings", deny,
            ]
        case .fullAgent:
            golden = [
                "--permission-prompt-tool", "stdio",
                "--permission-mode", "acceptEdits",
                "--allowedTools", "Bash,Read,Edit,Write,Glob,Grep",
                "--disallowedTools", "Bash(rm -rf *)",
                "--settings", denyAndSandbox,
            ]
        }
        #expect(try sortingSettingsKeys(arguments(level)) == golden)
    }

    // MARK: the display channel (ADR 0018, natter#202)

    @Test(
        "with a display config path, every level keeps --permission-prompt-tool stdio, the private-folder deny rules, and adds --mcp-config plus mcp__natter-display in --allowedTools",
        arguments: CapabilityLevel.allCases
    )
    func displayChannelAddsMCPConfigAndAllowedTool(level: CapabilityLevel) throws {
        let args = arguments(level, displayMCPConfigPath: "/private/tmp/nd-1/mcp-config.json")
        #expect(args.prefix(2) == ["--permission-prompt-tool", "stdio"])
        #expect(value(of: "--mcp-config", in: args) == "/private/tmp/nd-1/mcp-config.json")
        #expect(!args.contains("--strict-mcp-config"))
        let allowedTools = try #require(value(of: "--allowedTools", in: args))
        #expect(allowedTools.split(separator: ",").contains("mcp__\(DisplayMCP.serverName)"))
        let permissions = try #require(try settings(in: args)["permissions"] as? [String: [String]])
        #expect(permissions["deny"]?.count == Self.privateFolders.count * 2)
    }

    @Test("read-only + a display path adds ONLY mcp__natter-display to --allowedTools")
    func readOnlyDisplayAllowedToolsIsExactlyTheDisplayServer() throws {
        let args = arguments(.readOnly, displayMCPConfigPath: "/private/tmp/nd-1/mcp-config.json")
        #expect(value(of: "--allowedTools", in: args) == "mcp__\(DisplayMCP.serverName)")
        #expect(!args.contains("--permission-mode"))
    }

    @Test("full-agent + a display path appends mcp__natter-display to the existing tool set, keeping the rm deny")
    func fullAgentDisplayAllowedToolsAppends() throws {
        let args = arguments(.fullAgent, displayMCPConfigPath: "/private/tmp/nd-1/mcp-config.json")
        #expect(value(of: "--allowedTools", in: args) == "Bash,Read,Edit,Write,Glob,Grep,mcp__natter-display")
        #expect(value(of: "--disallowedTools", in: args) == "Bash(rm -rf *)")
    }

    @Test("nil (the default) adds no flag at all — the golden argv is unaffected", arguments: CapabilityLevel.allCases)
    func nilDisplayPathAddsNothing(level: CapabilityLevel) throws {
        // `--settings`'s JSON key order is `JSONSerialization`'s own choice,
        // not this function's (see `sortingSettingsKeys`'s doc comment in
        // `LaunchArgumentsTests`) — elided the same way before comparing.
        #expect(
            try sortingSettingsKeys(arguments(level, displayMCPConfigPath: nil))
                == sortingSettingsKeys(arguments(level)))
        #expect(!arguments(level).contains("--mcp-config"))
    }

    /// The argument list with the `--settings` value re-serialised with sorted
    /// keys and unescaped slashes. Two reasons, neither of them semantic:
    /// `JSONSerialization` promises no key order for a dictionary and the
    /// settings object nests two- and three-key objects, so the raw string
    /// would be flaky; and it escapes `/` as `\/`, which would make the
    /// golden above unreadable. What the CLI receives is the raw string.
    private func sortingSettingsKeys(_ arguments: [String]) throws -> [String] {
        guard let at = arguments.firstIndex(of: "--settings"), at + 1 < arguments.count else {
            return arguments
        }
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(arguments[at + 1].utf8)) as? [String: Any])
        let data = try JSONSerialization.data(
            withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        var normalized = arguments
        normalized[at + 1] = try #require(String(data: data, encoding: .utf8))
        return normalized
    }
}
