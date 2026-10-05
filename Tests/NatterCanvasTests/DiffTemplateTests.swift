import Foundation
import NatterCanvas
import NatterProtocol
import Testing

/// The `diff` template in a real panel (ADR 0019 item 5, natter#214,
/// 2026-10-03): workspace data renders as inert text, a `present` step
/// highlights the right rows and sets the scroll target, the body is
/// virtualised, and malformed data is reported. Its arithmetic is
/// `DiffModelTests`' business; this is the DOM around it.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct DiffTemplateTests {
    /// natter's encoding: `{"json": "<{files: [...]}>"}`.
    static func data(_ files: [[String: Any]], follow: Bool = false) throws -> JSONValue {
        let encoded = try JSONSerialization.data(withJSONObject: ["files": files, "follow": follow])
        return .object(["json": .string(String(decoding: encoded, as: UTF8.self))])
    }

    static func file(
        _ id: String, status: String = "modified", label: String = "Modified", hunks: [[String: Any]]
    ) -> [String: Any] {
        ["id": id, "name": (id as NSString).lastPathComponent, "subtitle": id,
         "directory": (id as NSString).deletingLastPathComponent, "status": status, "label": label,
         "added": 1, "removed": 1, "hunks": hunks]
    }

    /// `count` context lines numbered from 1, with line `replacedAt`
    /// replaced by two removed and two added rows.
    static func longFile(_ id: String, count: Int, replacedAt: Int) -> [String: Any] {
        var lines: [[Any]] = []
        for number in 1..<replacedAt { lines.append([" ", number, number, "line \(number)"]) }
        lines.append(["-", replacedAt, NSNull(), "old \(replacedAt)"])
        lines.append(["-", replacedAt + 1, NSNull(), "old \(replacedAt + 1)"])
        lines.append(["+", NSNull(), replacedAt, "new \(replacedAt)"])
        lines.append(["+", NSNull(), replacedAt + 1, "new \(replacedAt + 1)"])
        for number in (replacedAt + 2)...count { lines.append([" ", number, number, "line \(number)"]) }
        return file(id, hunks: [["title": "@@ -1,\(count) +1,\(count) @@", "lines": lines]])
    }

    static func fields(_ value: JSONValue) -> [String: JSONValue] {
        if case .object(let fields) = value { return fields }
        return [:]
    }

    /// Every way markup in a path or a line could try to become live markup.
    /// File contents are whatever the agent wrote into the workspace.
    static let script = "<script>window.__natterPwned = 'script'</script>"
    static let image = "<img src=x onerror=\"window.__natterPwned = 'img'\">"

    @Test("markup in a file path, a hunk title or a line renders as visible, inert text and no script runs",
          .tags(.security))
    func markupIsInert() async throws {
        let panel = try await CanvasTest.templatePanel(.diff)
        defer { panel.close() }
        let hostile = Self.script + Self.image
        var entry = Self.file("dir\(Self.image)/\(Self.script).swift", hunks: [
            ["title": "@@ \(hostile) @@", "lines": [
                ["-", 1, NSNull(), Self.script], ["+", NSNull(), 1, Self.image], [" ", 2, 2, hostile],
            ]],
        ])
        entry["name"] = hostile
        entry["label"] = Self.image
        _ = try await panel.render(Self.data([entry, Self.file("plain.swift", hunks: [])]))
        _ = try await panel.step(.object([
            "path": entry["id"].map { .string($0 as? String ?? "") } ?? .null,
            "lines": .object(["start": .number(1), "end": .number(2)]),
        ]))
        _ = try await panel.evaluate("""
            for (const item of document.querySelectorAll('#files .file')) { item.click(); }
            document.querySelector('#files .file').click();
            await new Promise((resolve) => setTimeout(resolve, 200));
            return null;
            """)
        let seen = Self.fields(try await panel.evaluate("""
            const all = Array.from(document.body.querySelectorAll('*'));
            return {
              pwned: typeof window.__natterPwned,
              live: document.body.querySelectorAll('script, img, iframe, object, embed').length,
              handlers: all.filter((el) => Array.from(el.attributes).some((a) => a.name.startsWith('on'))).length,
              list: document.getElementById('files').textContent,
              header: document.getElementById('header').textContent,
              rows: document.getElementById('rows').textContent,
            };
            """))
        #expect(seen["pwned"] == .string("undefined"))
        #expect(seen["live"] == .number(0))
        #expect(seen["handlers"] == .number(0))
        for key in ["list", "header", "rows"] {
            guard case .string(let text)? = seen[key] else { Issue.record("no \(key) text"); continue }
            #expect(text.contains("<script>window.__natterPwned"), "\(key) shows the script tag as text")
            #expect(text.contains("<img src=x onerror="), "\(key) shows the img tag as text")
        }
        #expect(panel.statuses.last == CanvasStatus(kind: .rendered))
    }

    @Test("a step highlights its range's rows, the replaced block whole, and scrolls the first of them a quarter down")
    func stepHighlightsAndScrolls() async throws {
        let panel = try await CanvasTest.templatePanel(.diff)
        defer { panel.close() }
        _ = try await panel.render(Self.data([
            Self.file("other.swift", hunks: []),
            Self.longFile("Sources/long.swift", count: 2000, replacedAt: 1200),
        ]))
        let step = Self.fields(try await panel.step(.object([
            "path": .string("Sources/long.swift"), "lines": .object(["start": .number(1200), "end": .number(1201)]),
        ])))
        // Row 0 is the hunk title, then lines 1…1199 are rows 1…1199, so the
        // first removal is row 1200.
        #expect(step["selected"] == .string("Sources/long.swift"))
        #expect(step["highlighted"] == .number(4))
        #expect(step["scrollRow"] == .number(1200))
        let seen = Self.fields(try await panel.evaluate("""
            const body = document.getElementById('body');
            const lit = Array.from(document.querySelectorAll('#rows .row.lit'));
            return {
              scrollTop: body.scrollTop,
              expected: natterDiffModel.scrollTopFor(1200, 18, body.clientHeight),
              lit: lit.map((row) => row.querySelector('.text').textContent),
              drawn: document.querySelectorAll('#rows .row').length,
              name: document.getElementById('name').textContent,
            };
            """))
        #expect(seen["lit"] == .array(["old 1200", "old 1201", "new 1200", "new 1201"].map(JSONValue.string)))
        #expect(seen["scrollTop"] == seen["expected"])
        if case .number(let top)? = seen["scrollTop"] { #expect(top > 20_000, "scrolled down to row 1200") }
        if case .number(let drawn)? = seen["drawn"] {
            #expect(drawn < 200, "virtualised: \(drawn) of 2001 rows drawn")
        }
        #expect(seen["name"] == .string("long.swift"))
    }

    @Test("a step that arrives before its file is applied when a render brings it")
    func stepBeforeRender() async throws {
        let panel = try await CanvasTest.templatePanel(.diff)
        defer { panel.close() }
        let early = Self.fields(try await panel.step(.object([
            "path": .string("late.swift"), "lines": .object(["start": .number(900), "end": .number(900)]),
        ])))
        #expect(early["scrollRow"] == .null)
        let rendered = Self.fields(try await panel.render(Self.data([
            Self.file("first.swift", hunks: []), Self.longFile("late.swift", count: 1000, replacedAt: 900),
        ])))
        #expect(rendered["selected"] == .string("late.swift"))
        #expect(rendered["scrollRow"] == .number(900))
    }

    @Test("a step naming no file follows the first file, and a range outside every hunk lights nothing")
    func plainSteps() async throws {
        let panel = try await CanvasTest.templatePanel(.diff)
        defer { panel.close() }
        _ = try await panel.render(Self.data([
            Self.longFile("a.swift", count: 50, replacedAt: 10), Self.longFile("b.swift", count: 50, replacedAt: 10),
        ]))
        let outside = Self.fields(try await panel.step(.object([
            "path": .string("b.swift"), "lines": .object(["start": .number(400), "end": .number(410)]),
        ])))
        #expect(outside["selected"] == .string("b.swift"))
        #expect(outside["highlighted"] == .number(0))
        #expect(outside["scrollRow"] == .null)
        let whole = Self.fields(try await panel.step(.object(["path": .null, "lines": .null])))
        #expect(whole["selected"] == .string("a.swift"))
    }

    @Test("data that is not an encoded diff is reported as an error and throws")
    func malformedData() async throws {
        let panel = try await CanvasTest.templatePanel(.diff)
        defer { panel.close() }
        for bad: JSONValue in [.object(["json": .string("not json")]), .object(["files": .array([])]), .string("x")] {
            await #expect(throws: CanvasEvaluationError.self) { try await panel.render(bad) }
        }
        #expect(panel.statuses.contains { $0.kind == .error })
    }
}
