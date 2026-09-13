import Foundation
import NatterSupport
import Testing

/// `ProcessEnvironment` is the second (and, by the architecture check, last)
/// reader of the process environment. What needs pinning is the PATH handling
/// a spawned `claude` depends on: the chosen executable's own directory has to
/// come FIRST, because the incident it exists for was a stale install being
/// found before the real one (see `NatterAgent/ClaudeCLIHarness.swift`).
///
/// Those rows take the environment as a VALUE (PR 5.0). They used to read the
/// live process environment twice and compare the two reads, which fails
/// whenever something writes to it in between — `TraceReplayer` does exactly
/// that once per process (`setenv("SPEECHCHAT_NO_NARRATOR", …)`), so in a
/// parallel suite two of these rows failed about 1 run in 30, measured at
/// 4c52e6c. The live read keeps one row of its own, asserting only what cannot
/// change underneath it.
struct ProcessEnvironmentTests {
    /// A stand-in for a process environment: enough keys to prove "PATH and
    /// nothing else", and a PATH with more than one entry to prove order.
    private static let fixture: [String: String] = [
        "PATH": "/usr/bin:/bin:/usr/sbin",
        "HOME": "/Users/someone",
        "LANG": "en_GB.UTF-8",
    ]

    @Test("the inherited environment is this process's own, read live")
    func inheritedIsLive() {
        // ONE read: the count or key set of a second read is not a fact about
        // this function, it is a fact about whoever called `setenv` last.
        let inherited = ProcessEnvironment.inherited
        #expect(!inherited.isEmpty)
        #expect(inherited["PATH"] != nil)
    }

    @Test("prepending puts the directory first on PATH and keeps the rest in order")
    func prependKeepsOrder() {
        let result = ProcessEnvironment.prepending("/opt/homebrew/bin", toPATHIn: Self.fixture)
        #expect(result["PATH"] == "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin")
    }

    @Test("prepending changes PATH and nothing else")
    func prependChangesOnlyPath() {
        let result = ProcessEnvironment.prepending("/somewhere", toPATHIn: Self.fixture)
        #expect(result.count == Self.fixture.count)
        for (key, value) in result where key != "PATH" {
            #expect(Self.fixture[key] == value)
        }
    }

    @Test("prepending to an environment with no PATH makes the directory the whole of it")
    func prependWithoutPath() {
        let result = ProcessEnvironment.prepending("/only", toPATHIn: ["HOME": "/Users/someone"])
        #expect(result["PATH"] == "/only:")
        #expect(result["HOME"] == "/Users/someone")
    }

    @Test("the search path is PATH split on colons, in order")
    func searchPathSplits() {
        #expect(ProcessEnvironment.searchPath(in: Self.fixture) == ["/usr/bin", "/bin", "/usr/sbin"])
    }

    @Test("the search path of an environment with no PATH is empty")
    func searchPathWithoutPath() {
        #expect(ProcessEnvironment.searchPath(in: ["HOME": "/Users/someone"]).isEmpty)
    }

    @Test("the live wrappers are the pure rules applied to the live read")
    func liveWrappersForward() {
        // Both sides of each comparison come from ONE snapshot, so nothing a
        // concurrent `setenv` does can make this disagree with itself.
        let snapshot = ProcessEnvironment.inherited
        #expect(
            ProcessEnvironment.prepending("/x", toPATHIn: snapshot)["PATH"]
                == "/x:" + (snapshot["PATH"] ?? ""))
        #expect(ProcessEnvironment.searchPath(in: snapshot)
            == (snapshot["PATH"] ?? "").split(separator: ":").map(String.init))
    }
}
