import Foundation
import NatterProtocol
import Testing
@testable import NatterApprovals

/// The consumer half of PR 5.2b: what `ApprovalResolved` is handed to.
///
/// `PermissionRuleStore` moved in PR 5.1 with no tests at all, and the one thing
/// about it that is a security property — an `allowAlways` becomes a standing
/// rule keyed on the TOOL NAME ONLY, and survives a relaunch — had never been
/// asserted anywhere. `scripts/verify-permission.sh a` checks it end to end
/// against a real `claude` turn; this checks the file itself, which is what the
/// probe could not tell you had gone wrong.
///
/// Each test gets its own temp file through `PermissionRuleStore(fileURL:)`. The
/// first draft of this suite set `NATTER_PERMISSIONS_FILE` instead, since
/// that is the only path seam the store had; that is why the initialiser
/// parameter now exists. `setenv` in a process whose other tests read the
/// environment is undefined behaviour, not untidiness — it made
/// `NatterSupportTests`' `ProcessEnvironment` rows fail about one run in twenty,
/// found by running the whole suite 60 times. Recorded here because "a test that
/// breaks other tests" is cheap to reintroduce.
struct PermissionRuleStoreTests {
    /// Runs `body` against a store pointed at a fresh temp file. `make` builds
    /// further stores on the same file — each one is "the next launch".
    @MainActor
    private func withTemporaryRulesFile(
        _ body: (_ url: URL, _ make: () -> PermissionRuleStore) throws -> Void
    ) throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("natter-rules-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try body(url, { PermissionRuleStore(fileURL: url) })
    }

    private func ask(tool: String, argument: String) -> PermissionAsk {
        PermissionAsk(
            requestID: UUID().uuidString, toolName: tool, displayName: tool,
            inputSummary: argument, rawArgument: argument
        )
    }

    @MainActor
    @Test("an allowAlways becomes a standing rule that survives a relaunch", .tags(.security))
    func allowAlwaysSurvivesRelaunch() throws {
        try withTemporaryRulesFile { url, make in
            let first = make()
            #expect(first.alwaysAllowed(for: .claudeCLI).isEmpty)
            first.record(ask(tool: "Bash", argument: "git status"), decision: .allowAlways, harness: .claudeCLI)
            #expect(FileManager.default.fileExists(atPath: url.path))

            // A second store is the next launch.
            let second = make()
            #expect(second.alwaysAllowed(for: .claudeCLI) == ["Bash"])
            #expect(second.decisions.map(\.toolName) == ["Bash"])
            #expect(second.decisions.map(\.decision) == [.allowAlways])
        }
    }

    @Test("the rule keys on the tool name only, never on the argument", .tags(.security))
    @MainActor
    func ruleKeysOnToolNameOnly() throws {
        try withTemporaryRulesFile { _, make in
            let store = make()
            store.record(ask(tool: "Bash", argument: "git status"), decision: .allowAlways, harness: .claudeCLI)
            // The argument the agent chose is recorded as history and is NOT part
            // of the key — a rule keyed on anything the agent controls would let
            // it widen its own permissions by choosing a matching argument.
            #expect(store.alwaysAllowed(for: .claudeCLI) == ["Bash"])
            #expect(store.decisions.first?.summary == "git status")
        }
    }

    @MainActor
    @Test("allowOnce and deny are recorded as history but create no rule", .tags(.security))
    func onceAndDenyCreateNoRule() throws {
        try withTemporaryRulesFile { _, make in
            let store = make()
            store.record(ask(tool: "Bash", argument: "ls"), decision: .allowOnce, harness: .claudeCLI)
            store.record(ask(tool: "Write", argument: "/tmp/x"), decision: .deny, harness: .claudeCLI)
            #expect(store.alwaysAllowed(for: .claudeCLI).isEmpty)
            #expect(store.decisions.count == 2)
            // Newest first — the settings list reads top-down.
            #expect(store.decisions.map(\.toolName) == ["Write", "Bash"])
        }
    }

    @MainActor
    @Test("revoke drops the rule and persists the removal")
    func revokePersists() throws {
        try withTemporaryRulesFile { _, make in
            let store = make()
            store.record(ask(tool: "Bash", argument: "ls"), decision: .allowAlways, harness: .claudeCLI)
            store.revoke("Bash", harness: .claudeCLI)
            #expect(store.alwaysAllowed(for: .claudeCLI).isEmpty)
            #expect(make().alwaysAllowed(for: .claudeCLI).isEmpty)
            // Revoking something that was never a rule is a no-op, not a write.
            store.revoke("Nope", harness: .claudeCLI)
            #expect(store.alwaysAllowed(for: .claudeCLI).isEmpty)
        }
    }

    // ADR 0023 decision 8 (2026-12-02): rules are kept per agent.

    @MainActor
    @Test("a rule granted to one agent does not let another through, and survives a relaunch as that agent's", .tags(.security))
    func rulesArePerAgent() throws {
        try withTemporaryRulesFile { _, make in
            let store = make()
            store.record(ask(tool: "Bash", argument: "ls"), decision: .allowAlways, harness: .claudeCLI)
            #expect(store.alwaysAllowed(for: .copilotCLI).isEmpty)
            store.record(ask(tool: "Edit", argument: "a.txt"), decision: .allowAlways, harness: .copilotCLI)
            #expect(store.alwaysAllowed(for: .claudeCLI) == ["Bash"])
            #expect(store.alwaysAllowed(for: .copilotCLI) == ["Edit"])
            let next = make()
            #expect(next.alwaysAllowed(for: .claudeCLI) == ["Bash"])
            #expect(next.alwaysAllowed(for: .copilotCLI) == ["Edit"])
        }
    }

    @MainActor
    @Test("revoking one agent's rule leaves the other agent's rule of the same name", .tags(.security))
    func revokeIsPerAgent() throws {
        try withTemporaryRulesFile { _, make in
            let store = make()
            store.record(ask(tool: "Bash", argument: "ls"), decision: .allowAlways, harness: .claudeCLI)
            store.record(ask(tool: "Bash", argument: "ls"), decision: .allowAlways, harness: .copilotCLI)
            store.revoke("Bash", harness: .copilotCLI)
            #expect(store.alwaysAllowed(for: .copilotCLI).isEmpty)
            #expect(make().alwaysAllowed(for: .claudeCLI) == ["Bash"])
            #expect(make().alwaysAllowed(for: .copilotCLI).isEmpty)
        }
    }

    @MainActor
    @Test("a file from before rules were per agent is Claude's rules, and stays in that shape while only Claude has any", .tags(.security))
    func oldFileIsClaudes() throws {
        try withTemporaryRulesFile { url, make in
            try Data(#"{"alwaysAllowed":["Bash","Read"],"decisions":[]}"#.utf8).write(to: url)
            let store = make()
            #expect(store.alwaysAllowed(for: .claudeCLI) == ["Bash", "Read"])
            #expect(store.alwaysAllowed(for: .copilotCLI).isEmpty)
            store.record(ask(tool: "Write", argument: "x"), decision: .allowAlways, harness: .claudeCLI)
            let written = try String(contentsOf: url, encoding: .utf8)
            #expect(!written.contains("alwaysAllowedByAgent"))
            store.record(ask(tool: "Edit", argument: "x"), decision: .allowAlways, harness: .copilotCLI)
            let after = try String(contentsOf: url, encoding: .utf8)
            #expect(after.contains(#""copilotCLI""#))
        }
    }

    @MainActor
    @Test("the per-agent key cannot add to Claude's rules, and an agent this build does not know is dropped", .tags(.security))
    func perAgentKeyIsNotASecondDoorForClaude() throws {
        try withTemporaryRulesFile { url, make in
            try Data(#"""
                {"alwaysAllowed":["Read"],
                 "alwaysAllowedByAgent":{"claudeCLI":["Bash"],"someFutureCLI":["Bash"],"copilotCLI":["Edit"]},
                 "decisions":[]}
                """#.utf8).write(to: url)
            let store = make()
            #expect(store.alwaysAllowed(for: .claudeCLI) == ["Read"])
            #expect(store.alwaysAllowed(for: .copilotCLI) == ["Edit"])
            #expect(store.alwaysAllowedByAgent.count == 2)
        }
    }

    @MainActor
    @Test("a missing or corrupt file means no rules, never a crash")
    func corruptFileIsTolerated() throws {
        try withTemporaryRulesFile { url, make in
            #expect(make().alwaysAllowed(for: .claudeCLI).isEmpty)   // missing
            try Data("{ not json at all".utf8).write(to: url)
            let store = make()
            #expect(store.alwaysAllowed(for: .claudeCLI).isEmpty)
            #expect(store.decisions.isEmpty)
            // And it recovers: the next record rewrites the file cleanly.
            store.record(ask(tool: "Read", argument: "x"), decision: .allowAlways, harness: .claudeCLI)
            #expect(make().alwaysAllowed(for: .claudeCLI) == ["Read"])
        }
    }
}
