import Foundation
import Testing
@testable import SpeechChatCore

/// Pins `ClaudeStream.restrictionArguments`: the one function that turns a
/// capability level and the private-folder list into claude launch flags.
/// Enforcement lives in Claude Code and the Seatbelt sandbox; this is the
/// contract we hand them.
struct RestrictionArgumentsTests {
    /// Absolute, non-existent paths: no `~` expansion and nothing on disk
    /// to standardise against, so the expectations are exact.
    static let privateFolders = ["/nowhere/private/Documents", "/nowhere/private/.ssh"]

    private func arguments(
        _ capability: CapabilityLevel,
        privateFolders: [String] = privateFolders,
        workspace: String? = nil
    ) -> [String] {
        ClaudeStream.restrictionArguments(
            capability: capability, privateFolders: privateFolders, workspaceDirectory: workspace)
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
}
