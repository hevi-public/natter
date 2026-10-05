import Foundation
import NatterAgent
import NatterProtocol
import Testing

/// natter#205: the deny list natter's own display reads obey is the one the
/// agent is launched with — the same function, `ReadScope.denyPaths`, not a
/// copy (INV-DISPLAY-read-never-wider-than-agent). For the same private
/// folders and workspace, every path `restrictionArguments` denies is a path
/// `ReadScope.resolve` refuses, and the two lists are equal.
@Suite(.tags(.security))
struct ReadScopeAgreementTests {
    /// The paths `restrictionArguments`' `Read(/…)` deny rules name, in order,
    /// exact and subtree forms folded together.
    private func deniedByLaunchFlags(privateFolders: [String], workspace: String?) throws -> [String] {
        let arguments = ClaudeCLIHarness.restrictionArguments(
            capability: .readOnly, privateFolders: privateFolders, workspaceDirectory: workspace)
        guard let at = arguments.firstIndex(of: "--settings") else { return [] }
        let json = try #require(try JSONSerialization.jsonObject(with: Data(arguments[at + 1].utf8)) as? [String: Any])
        let deny = try #require((json["permissions"] as? [String: [String]])?["deny"])
        var paths: [String] = []
        for rule in deny where !rule.hasSuffix("/**)") {
            paths.append(String(rule.dropFirst("Read(/".count).dropLast()))
        }
        return paths
    }

    @Test("restrictionArguments denies exactly ReadScope.denyPaths, and the read predicate refuses each of them")
    func sameDenyPaths() throws {
        let root = FileManager.default.temporaryDirectory.path + "/natter-agree-" + UUID().uuidString.prefix(8)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let workspace = root + "/ws"
        for file in ["ws/keys/id", "ws/history", "ws/project/src.swift", "ws/keysx/fine"] {
            let path = root + "/" + file
            try FileManager.default.createDirectory(
                atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: URL(fileURLWithPath: path))
        }
        let cases: [(folders: [String], workspace: String?)] = [
            ([workspace + "/keys", workspace + "/history", "~/.ssh", "~/Documents"], workspace),
            // A workspace inside a private folder: that folder is skipped by both.
            ([workspace, workspace + "/keys"], workspace + "/project"),
            ([workspace + "/./keys/", "/nowhere/x/../private"], nil),
        ]
        for (folders, scope) in cases {
            let shared = ReadScope.denyPaths(privateFolders: folders, workspaceDirectory: scope)
            #expect(try deniedByLaunchFlags(privateFolders: folders, workspace: scope) == shared, "\(folders)")
        }

        let folders = [workspace + "/keys", workspace + "/history"]
        let denied = try deniedByLaunchFlags(privateFolders: folders, workspace: workspace)
        #expect(denied.count == 2)
        for path in denied {
            for candidate in [path, path + "/id"] where FileManager.default.fileExists(atPath: candidate) {
                #expect(ReadScope.resolve(candidate, workspaceDirectory: workspace, privateFolders: folders)
                    == .failure(ReadScope.Refused()), "\(candidate) is denied to the agent")
            }
        }
        #expect((try? ReadScope.resolve("keysx/fine", workspaceDirectory: workspace, privateFolders: folders).get()) != nil)
    }
}
