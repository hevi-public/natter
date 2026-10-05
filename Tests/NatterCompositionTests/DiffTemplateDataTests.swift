import DiffViewKit
import Foundation
import NatterProtocol
import Testing
@testable import NatterApp

/// natter's parsed diffs laid out for the `diff` template (natter#214,
/// 2026-10-03): the file entries, the line arrays, and the rule that a diff
/// over the template's limit leaves out its largest files' lines rather than
/// failing the panel.
struct DiffTemplateDataTests {
    private func decoded(_ value: JSONValue) throws -> [String: Any] {
        guard case .object(let fields) = value, case .string(let json)? = fields["json"] else {
            Issue.record("not {json: string}")
            return [:]
        }
        return try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private func files(_ value: JSONValue) throws -> [[String: Any]] {
        try #require(try decoded(value)["files"] as? [[String: Any]])
    }

    @Test("a workspace file carries its id, names, status, counts and [kind, old, new, text] lines")
    func workspaceFile() throws {
        let diff = UnifiedDiff.parse("""
            diff --git a/Sources/old.swift b/Sources/new.swift
            similarity index 90%
            rename from Sources/old.swift
            rename to Sources/new.swift
            --- a/Sources/old.swift
            +++ b/Sources/new.swift
            @@ -3,2 +3,2 @@ struct A {
             keep
            -gone
            +came
            """)
        let file = try #require(try files(DiffTemplateData.payload(DiffTemplateData.workspace(diff), limit: .max)).first)
        #expect(file["id"] as? String == "Sources/new.swift")
        #expect(file["name"] as? String == "new.swift")
        #expect(file["directory"] as? String == "Sources")
        #expect(file["subtitle"] as? String == "Sources/old.swift → Sources/new.swift")
        #expect(file["status"] as? String == "renamed")
        #expect(file["label"] as? String == "Renamed")
        #expect(file["added"] as? Int == 1 && file["removed"] as? Int == 1)
        let hunk = try #require((file["hunks"] as? [[String: Any]])?.first)
        #expect(hunk["title"] as? String == "@@ -3,2 +3,2 @@ struct A {")
        let lines = try #require(hunk["lines"] as? [[Any]])
        #expect(lines.count == 3)
        #expect(lines[0][0] as? String == " " && lines[0][1] as? Int == 3 && lines[0][2] as? Int == 3)
        #expect(lines[1][0] as? String == "-" && lines[1][1] as? Int == 4 && lines[1][2] is NSNull)
        #expect(lines[2][0] as? String == "+" && lines[2][1] is NSNull && lines[2][2] as? Int == 4)
        #expect(lines[2][3] as? String == "came")
    }

    @Test("every git status maps to a template status the page knows")
    func statuses() {
        let names = [FileDiff.Status.modified, .added, .deleted, .renamed(from: "x"), .untracked, .binary]
            .map(\.templateName)
        #expect(names == ["modified", "added", "deleted", "renamed", "untracked", "binary"])
    }

    @Test("over the limit, the largest files' lines are left out first and the rest stay whole")
    func largestFilesAreOmitted() throws {
        func file(_ path: String, lines: Int) -> FileDiff {
            let text = (1...lines).map { "line \($0)" }.joined(separator: "\n")
            return FileDiff(path: path, status: .untracked, hunks: [
                DiffHunk(id: 0, title: nil, lines: LineDiff.lines(old: "", new: text)),
            ])
        }
        let document = DiffTemplateData.workspace([file("small.txt", lines: 5), file("huge.txt", lines: 4000),
                                                   file("medium.txt", lines: 50)])
        let whole = try DiffTemplateData.payload(document, limit: .max).encodedByteCount()
        let value = try DiffTemplateData.payload(document, limit: whole / 2)
        #expect(try value.encodedByteCount() <= whole / 2)
        let shown = try files(value)
        #expect(shown.map { $0["id"] as? String } == ["small.txt", "huge.txt", "medium.txt"], "the list stays whole")
        #expect(shown.map { $0["omitted"] as? Bool } == [false, true, false])
        #expect((shown[1]["hunks"] as? [Any])?.isEmpty == true)
        #expect((shown[2]["hunks"] as? [Any])?.isEmpty == false)
        #expect(shown[1]["added"] as? Int == 4000, "its counts still say how big it was")
    }

    @Test("a payload already within the limit is left alone")
    func withinLimit() throws {
        let document = DiffTemplateData.workspace(UnifiedDiff.parse("diff --git a/x b/x\n@@ -1 +1 @@\n-a\n+b\n"))
        let shown = try files(DiffTemplateData.payload(document, limit: 1024 * 1024))
        #expect(shown.map { $0["omitted"] as? Bool } == [false])
    }

    @Test("a step payload is the path and the range, nulls where absent")
    func stepPayload() {
        #expect(DiffStep.payload(path: "a.swift", lines: LineRange(start: 3, end: 5)) == .object([
            "path": .string("a.swift"), "lines": .object(["start": .number(3), "end": .number(5)]),
        ]))
        #expect(DiffStep.payload(path: nil, lines: nil) == .object(["path": .null, "lines": .null]))
    }
}
