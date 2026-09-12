import Foundation
import NatterSupport
import Testing

/// `ProcessEnvironment` is the second (and, by the architecture check, last)
/// reader of the process environment. What needs pinning is the PATH handling
/// a spawned `claude` depends on: the chosen executable's own directory has to
/// come FIRST, because the incident it exists for was a stale install being
/// found before the real one (see `NatterAgent/ClaudeCLIHarness.swift`).
struct ProcessEnvironmentTests {
    @Test("the inherited environment is the process's own")
    func inheritedMatchesProcess() {
        #expect(ProcessEnvironment.inherited["PATH"] != nil)
        #expect(ProcessEnvironment.inherited.count == ProcessInfo.processInfo.environment.count)
    }

    @Test("prepending puts the directory first on PATH and keeps the rest in order")
    func prependKeepsOrder() {
        let original = ProcessEnvironment.inherited["PATH"] ?? ""
        let path = ProcessEnvironment.inherited(prependingToPATH: "/opt/homebrew/bin")["PATH"]
        #expect(path == "/opt/homebrew/bin:" + original)
        #expect(path?.hasPrefix("/opt/homebrew/bin:") == true)
    }

    @Test("prepending changes PATH and nothing else")
    func prependChangesOnlyPath() {
        let before = ProcessEnvironment.inherited
        let after = ProcessEnvironment.inherited(prependingToPATH: "/somewhere")
        #expect(after.count == before.count)
        for (key, value) in after where key != "PATH" {
            #expect(before[key] == value)
        }
    }

    @Test("the search path is PATH split on colons, in order")
    func searchPathSplits() {
        let expected = (ProcessEnvironment.inherited["PATH"] ?? "")
            .split(separator: ":").map(String.init)
        #expect(ProcessEnvironment.searchPath == expected)
    }
}
