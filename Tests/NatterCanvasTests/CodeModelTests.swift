import Foundation
import JavaScriptCore
import NatterCanvas
import Testing

/// The code template's DOM-free half, `templates/code/code-model.js`, run in
/// JavaScriptCore (ADR 0019 item 9), natter#205: how a step's lines parse,
/// which rows they light, where the body scrolls, how highlight.js's tokens
/// split into lines, and which class names survive.
struct CodeModel {
    let context: JSContext
    private let model: JSValue

    init() throws {
        let url = DisplayKit.bundled().root.appendingPathComponent("templates/code/code-model.js")
        let source = try String(contentsOf: url, encoding: .utf8)
        context = try #require(JSContext())
        context.evaluateScript(source, withSourceURL: url)
        model = try #require(context.objectForKeyedSubscript("natterCodeModel"))
        try #require(model.isObject, "code-model.js defines natterCodeModel on the global object")
    }

    func call(_ name: String, _ arguments: Any...) -> JSValue {
        context.exception = nil
        let result = model.invokeMethod(name, withArguments: arguments)
        #expect(context.exception == nil, "\(name) threw \(String(describing: context.exception))")
        return result ?? JSValue(undefinedIn: context)
    }

    /// `parseLines` as `[start, end]`, or nil.
    func lines(_ text: Any) -> [Int]? {
        let value = call("parseLines", text)
        guard value.isObject else { return nil }
        return [value.forProperty("start").toNumber().intValue, value.forProperty("end").toNumber().intValue]
    }
}

struct CodeModelTests {
    @Test("lines parse strictly as \"12\" or \"12-18\", as LineRange does")
    func parseLines() throws {
        let model = try CodeModel()
        #expect(model.lines("12") == [12, 12])
        #expect(model.lines("12-18") == [12, 18])
        for bad: Any in ["", "0", "18-12", "1-", "-3", " 2", "2 ", "1.5", "a", "1-2-3", "+4", 12, NSNull()] {
            #expect(model.lines(bad) == nil, "\(bad) is no range")
        }
    }

    @Test("a step's focus lights its lines, clipped to the file, and an object without lines clears it")
    func stepAndHighlight() throws {
        let model = try CodeModel()
        let step = model.call("parseStep", ["lines": "3-5"])
        let lit = model.call("highlighted", 10, step.forProperty("lines"))
        #expect((lit.toArray() as? [Int]) == [2, 3, 4])
        let clipped = model.call("highlighted", 4, model.call("parseLines", "3-9"))
        #expect((clipped.toArray() as? [Int]) == [2, 3])
        #expect(model.call("parseStep", [String: Any]()).forProperty("lines").isNull)
        #expect(model.call("parseStep", ["lines": 4]).forProperty("lines").isNull)
        #expect((model.call("highlighted", 10, NSNull()).toArray() ?? []).isEmpty)
    }

    @Test("the first lit row is scrolled a quarter of the way down, as in the diff template")
    func scrollPlacement() throws {
        let model = try CodeModel()
        #expect(model.call("scrollTopFor", 100, 18, 400).toNumber().intValue == 100 * 18 - 100)
        #expect(model.call("scrollTopFor", 2, 18, 400).toNumber().intValue == 0)
    }

    @Test("tokens split into lines at newlines, keeping their classes; a final newline adds no empty line")
    func splitLines() throws {
        let model = try CodeModel()
        let tokens: [[String: Any]] = [
            ["text": "let a = ", "classes": []],
            ["text": "\"x\ny\"", "classes": ["hljs-string"]],
            ["text": "\n", "classes": []],
        ]
        let lines = try #require(model.call("splitLines", tokens).toArray() as? [[[String: Any]]])
        #expect(lines.count == 2)
        #expect(lines[0].map { $0["text"] as? String } == ["let a = ", "\"x"])
        #expect(lines[1].map { $0["text"] as? String } == ["y\""])
        #expect(lines[1][0]["classes"] as? [String] == ["hljs-string"])
        let empty = try #require(model.call("splitLines", [["text": "", "classes": []]]).toArray())
        #expect(empty.count == 1, "an empty file is one empty line")
        let blank = try #require(model.call("splitLines", [["text": "a\n\nb", "classes": []]]).toArray())
        #expect(blank.count == 3, "a blank line in the middle stays")
    }

    @Test("only plain-word class names survive")
    func cleanClasses() throws {
        let model = try CodeModel()
        let kept = model.call("cleanClasses", "hljs-title function_ x\" onclick=y <b> a:b")
        #expect((kept.toArray() as? [String]) == ["hljs-title", "function_"])
    }

    @Test("the language comes from the file name, and an unknown one is plain text")
    func languages() throws {
        let model = try CodeModel()
        let expected: [(String, String?)] = [
            ("Sources/App.swift", "swift"), ("a/b/index.TS", "typescript"), ("Makefile", "makefile"),
            ("x.md", "markdown"), ("notes.txt", nil), ("README", nil), (".swift", nil), ("a.toString", nil),
        ]
        for (path, language) in expected {
            let value = model.call("languageFor", path)
            #expect((value.isNull ? nil : value.toString()) == language, "\(path)")
        }
    }
}
