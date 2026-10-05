import Foundation
import JavaScriptCore
import NatterCanvas
import Testing

/// The diff template's DOM-free half, `templates/diff/diff-model.js`, run in
/// JavaScriptCore (ADR 0019 item 9: template logic that needs no DOM is
/// tested through `JSContext`). natter#214 retired DiffViewKit's SwiftUI
/// `DiffView` and its `DiffRow`, so #204's highlight rules live here now; the
/// cases below are `DiffRowHighlightTests`' and `DiffRowIdentityTests`'
/// (DiffViewKitTests, deleted 2026-10-03), row for row.
struct DiffModel {
    let context: JSContext
    private let model: JSValue

    init() throws {
        let url = DisplayKit.bundled().root.appendingPathComponent("templates/diff/diff-model.js")
        let source = try String(contentsOf: url, encoding: .utf8)
        context = try #require(JSContext())
        context.evaluateScript(source, withSourceURL: url)
        model = try #require(context.objectForKeyedSubscript("natterDiffModel"))
        try #require(model.isObject, "diff-model.js defines natterDiffModel on the global object")
    }

    /// Calls `natterDiffModel[name](...arguments)`; a thrown exception fails
    /// the test.
    func call(_ name: String, _ arguments: Any...) -> JSValue {
        context.exception = nil
        let result = model.invokeMethod(name, withArguments: arguments)
        #expect(context.exception == nil, "\(name) threw \(String(describing: context.exception))")
        return result ?? JSValue(undefinedIn: context)
    }

    /// `rowsFor(file)` for a file made of these hunks.
    func rows(_ hunks: [[String: Any]]) -> JSValue {
        call("rowsFor", ["id": "f", "hunks": hunks])
    }

    func indices(_ value: JSValue) -> [Int] {
        (value.toArray() ?? []).compactMap { ($0 as? NSNumber)?.intValue }
    }

    /// The texts of the rows at `indices`, in order.
    func texts(_ rows: JSValue, _ indices: [Int]) -> [String] {
        let all = rows.toArray() as? [[String: Any]] ?? []
        return indices.map { all[$0]["text"] as? String ?? "<no text>" }
    }
}

/// One hunk, as natter's encoder writes it: `[kind, old, new, text]` rows.
private func hunk(_ title: String?, _ lines: [[Any]]) -> [String: Any] {
    ["title": title.map { $0 as Any } ?? NSNull(), "lines": lines]
}

/// `LineDiff.lines(old: "a\nb\nc\nd", new: "a\nB\nC\nd\ne")`, which
/// `DiffRowHighlightTests` used: " a / -b / -c / +B / +C / d / +e", new
/// numbers 1, –, –, 2, 3, 4, 5.
private var replaced: [[Any]] {
    [
    [" ", 1, 1, "a"], ["-", 2, NSNull(), "b"], ["-", 3, NSNull(), "c"],
    ["+", NSNull(), 2, "B"], ["+", NSNull(), 3, "C"], [" ", 4, 4, "d"], ["+", NSNull(), 5, "e"],
    ]
}

/// #204's rules: which rows a presentation step's new-file range tints, and
/// where the body scrolls (the first of them, in display order).
struct DiffHighlightTests {
    @Test("context and added rows are highlighted by their new-file number")
    func byNewNumber() throws {
        let model = try DiffModel()
        let rows = model.rows([hunk(nil, replaced)])
        #expect(model.texts(rows, model.indices(model.call("highlighted", rows, 4, 5))) == ["d", "e"])
        #expect(model.texts(rows, model.indices(model.call("highlighted", rows, 1, 1))) == ["a"])
    }

    @Test("a replaced block highlights whole: the removals just before the highlighted additions go with them")
    func replacedBlockIsOneChange() throws {
        let model = try DiffModel()
        let rows = model.rows([hunk(nil, replaced)])
        #expect(model.texts(rows, model.indices(model.call("highlighted", rows, 2, 3))) == ["b", "c", "B", "C"])
    }

    @Test("removed rows between two highlighted rows are highlighted")
    func removedBetweenIsHighlighted() throws {
        let model = try DiffModel()
        let rows = model.rows([hunk(nil, replaced)])
        #expect(model.texts(rows, model.indices(model.call("highlighted", rows, 1, 3))) == ["a", "b", "c", "B", "C"])
    }

    @Test("a range outside every changed hunk highlights nothing")
    func outsideHighlightsNothing() throws {
        let model = try DiffModel()
        let rows = model.rows([hunk(nil, replaced)])
        #expect(model.indices(model.call("highlighted", rows, 40, 50)).isEmpty)
    }

    @Test("removed rows at the end of a hunk take no highlight from the next hunk")
    func noHighlightAcrossHunks() throws {
        let model = try DiffModel()
        let rows = model.rows([
            hunk("@@ one", [[" ", 1, 1, "x"], ["-", 2, NSNull(), "gone"]]),
            hunk("@@ two", [["+", NSNull(), 9, "new"]]),
        ])
        #expect(model.texts(rows, model.indices(model.call("highlighted", rows, 9, 9))) == ["new"])
    }

    @Test("the first highlighted row in display order is the one scrolled to, and none when nothing is lit")
    func firstRowIsTheScrollTarget() throws {
        let model = try DiffModel()
        let rows = model.rows([hunk(nil, replaced)])
        let first = model.call("firstHighlighted", rows, 2, 3).toNumber().intValue
        #expect(model.texts(rows, [first]) == ["b"], "the replaced block's first removal, above its additions")
        let added = model.call("firstHighlighted", rows, 5, 9).toNumber().intValue
        #expect(model.texts(rows, [added]) == ["e"])
        #expect(model.call("firstHighlighted", rows, 40, 50).isNull)
    }
}

/// The flat row list the body draws. Per-hunk ids once collided and the
/// native list showed only the first hunk, so identity is pinned here.
struct DiffRowsTests {
    @Test("every row of every hunk has its own index, in order, titles first in their hunk")
    func flatRowsInOrder() throws {
        let model = try DiffModel()
        let rows = model.rows([
            hunk("one", [["-", 1, NSNull(), "a"], ["+", NSNull(), 1, "b"]]),
            hunk("two", [["-", 1, NSNull(), "c"], ["+", NSNull(), 1, "d"]]),
        ])
        let all = rows.toArray() as? [[String: Any]] ?? []
        #expect(all.count == 6)                        // 2 titles + 2×(−,+)
        #expect(all.map { $0["kind"] as? String } == ["title", "line", "line", "title", "line", "line"])
        #expect(all.map { $0["text"] as? String } == ["one", "a", "b", "two", "c", "d"])
        #expect(all[0]["first"] as? Bool == true)
        #expect(all[3]["first"] as? Bool == false)
        #expect(all[1]["old"] as? Int == 1 && all[1]["new"] is NSNull)
        #expect(all[2]["sign"] as? String == "+")
    }

    @Test("an empty hunk renders a placeholder row rather than nothing")
    func emptyHunk() throws {
        let model = try DiffModel()
        let all = model.rows([hunk(nil, [])]).toArray() as? [[String: Any]] ?? []
        #expect(all.map { $0["kind"] as? String } == ["empty"])
    }

    @Test("a malformed line is drawn as an empty context row rather than throwing")
    func malformedLine() throws {
        let model = try DiffModel()
        let all = model.rows([hunk(nil, [["?", "x", 2.5, 7]])]).toArray() as? [[String: Any]] ?? []
        #expect(all.count == 1)
        #expect(all[0]["sign"] as? String == " ")
        #expect(all[0]["old"] is NSNull && all[0]["new"] is NSNull)
        #expect(all[0]["text"] as? String == "")
    }
}

/// The rest of the page's arithmetic: what a step says, which file is shown,
/// which rows are drawn, where the body scrolls.
struct DiffNavigationTests {
    @Test("a step's payload is a path and an optional range; a backwards or non-positive range is none")
    func parseStep() throws {
        let model = try DiffModel()
        func parse(_ payload: Any) -> [String: Any] { model.call("parseStep", payload).toDictionary() as? [String: Any] ?? [:] }
        let full = parse(["path": "a.swift", "lines": ["start": 12, "end": 18]])
        #expect(full["path"] as? String == "a.swift")
        #expect(full["lines"] as? [String: Int] == ["start": 12, "end": 18])
        #expect(parse(["path": "a.swift"])["lines"] is NSNull)
        #expect(parse(["path": "a.swift", "lines": ["start": 9, "end": 3]])["lines"] is NSNull)
        #expect(parse(["path": "a.swift", "lines": ["start": 0, "end": 3]])["lines"] is NSNull)
        #expect(parse(["path": 5])["path"] is NSNull)
        #expect(parse(NSNull())["path"] is NSNull)
    }

    @Test("the pinned file is shown while the diff has it, else the first, and none in an empty diff")
    func selectedIndex() throws {
        let model = try DiffModel()
        let files: [[String: Any]] = [["id": "a"], ["id": "b"]]
        #expect(model.call("selectedIndex", files, "b").toInt32() == 1)
        #expect(model.call("selectedIndex", files, "gone").toInt32() == 0)
        #expect(model.call("selectedIndex", files, NSNull()).toInt32() == 0)
        #expect(model.call("selectedIndex", [[String: Any]](), "a").toInt32() == -1)
    }

    @Test("the drawn window follows the scroll position, with overscan, clamped to the rows")
    func visibleWindow() throws {
        let model = try DiffModel()
        func window(_ top: Double, _ height: Double, _ count: Int, _ overscan: Int) -> [String: Int] {
            model.call("visibleWindow", top, height, 18, count, overscan).toDictionary() as? [String: Int] ?? [:]
        }
        #expect(window(0, 180, 1000, 0) == ["first": 0, "last": 10])
        #expect(window(1800, 180, 1000, 0) == ["first": 100, "last": 110])
        #expect(window(1800, 180, 1000, 40) == ["first": 60, "last": 150])
        #expect(window(17_900, 180, 1000, 40) == ["first": 954, "last": 1000])
        #expect(window(0, 0, 0, 40) == ["first": 0, "last": 0])
        #expect(window(-50, 180, 5, 0) == ["first": 0, "last": 5])
    }

    @Test("the body scrolls so the target row sits a quarter of the way down, never above the top")
    func scrollTop() throws {
        let model = try DiffModel()
        #expect(model.call("scrollTopFor", 100, 18, 400).toInt32() == 1700)
        #expect(model.call("scrollTopFor", 2, 18, 400).toInt32() == 0)
    }

    @Test("the body is as wide as its widest row, a tab counting four cells")
    func widestLine() throws {
        let model = try DiffModel()
        let rows = model.rows([hunk("@@ -1 +1 @@", [[" ", 1, 1, "\tab"], ["+", NSNull(), 2, "abcdef"]])])
        #expect(model.call("widestLine", rows).toInt32() == 11)   // the title, 11 characters
        let lines = model.rows([hunk(nil, [[" ", 1, 1, "\t\tab"], ["+", NSNull(), 2, "abcdef"]])])
        #expect(model.call("widestLine", lines).toInt32() == 10)
    }
}
