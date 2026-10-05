import Foundation
import NatterProtocol
import Testing
@testable import NatterDisplay

/// natter#205: a `present` step may name a canvas `panel` with a `focus`, the
/// panel template's own step payload. Parsed on the helper side, checked
/// again by the scheduler (`validationError`), and turned into a
/// `DisplayCommand.step` at the step's playback start.
struct PresentationPanelStepTests {
    private func arguments(_ json: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private func refusal(_ json: String) throws -> String? {
        switch PresentationScript.parse(arguments: try arguments(json)) {
        case .success: return nil
        case .failure(let problem): return problem.message
        }
    }

    @Test("a panel step parses with its focus, and its display action is that panel's step")
    func parsesAndDisplays() throws {
        let parsed = try PresentationScript.parse(arguments: arguments("""
            {"file": "a.swift", "steps": [
              {"say": "The function.", "panel": "src", "focus": {"lines": "12-18"}},
              {"say": "The graph.", "panel": "graph"},
              {"say": "The diff.", "lines": "3"}
            ]}
            """)).get()
        let src = PanelID(rawValue: "src")
        #expect(parsed.steps[0] == PresentationStep(say: "The function.", panel: src, focus: .object(["lines": .string("12-18")])))
        #expect(parsed.displayCommand(forStep: 0) == .step(panel: src, focus: .object(["lines": .string("12-18")])))
        #expect(parsed.displayCommand(forStep: 1) == .step(panel: PanelID(rawValue: "graph"), focus: .object([:])),
                "a panel step without a focus sends an empty one")
        #expect(parsed.displayCommand(forStep: 2) == .showDiff(path: "a.swift", lines: LineRange(start: 3, end: 3)),
                "a step without a panel keeps file and lines")
    }

    @Test("a script round-trips through Codable, and a step without panel or focus encodes as before")
    func codable() throws {
        let script = PresentationScript(steps: [
            PresentationStep(say: "a", panel: PanelID(rawValue: "p"), focus: .object(["node": .string("x")])),
            PresentationStep(say: "b", file: "f", lines: LineRange(start: 1, end: 2)),
        ])
        let data = try JSONEncoder().encode(script)
        #expect(try JSONDecoder().decode(PresentationScript.self, from: data) == script)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let plain = String(decoding: try encoder.encode(PresentationStep(say: "x", file: "f")), as: UTF8.self)
        #expect(plain == #"{"file":"f","say":"x"}"#)
        #expect(try JSONDecoder().decode(PresentationStep.self, from: Data(#"{"say":"x"}"#.utf8)) == PresentationStep(say: "x"))
    }

    static var bigFocus: String {
        #"{"steps": [{"say": "x", "panel": "p", "focus": {"k": ""# + String(repeating: "y", count: 4097) + #""}}]}"#
    }

    @Test("a panel or focus that breaks a rule is refused with its own message, before anything reaches the app",
          .tags(.security), arguments: [
        (#"{"steps": [{"say": "x", "panel": "changes"}]}"#, "cannot be \"changes\""),
        (#"{"steps": [{"say": "x", "panel": "../etc"}]}"#, "must be a panel name you got back"),
        (#"{"steps": [{"say": "x", "panel": ""}]}"#, "must be a panel name you got back"),
        (#"{"steps": [{"say": "x", "panel": 4}]}"#, "must be a panel name string"),
        (#"{"steps": [{"say": "x", "panel": "p", "file": "a.swift"}]}"#, "both `panel` and `file`"),
        (#"{"file": "a.swift", "steps": [{"say": "x", "panel": "p", "lines": "3"}]}"#, "both `panel` and `file` or `lines`"),
        (#"{"steps": [{"say": "x", "focus": {"lines": "3"}}]}"#, "gives `focus` but no `panel`"),
        (#"{"steps": [{"say": "x", "panel": "p", "focus": "3-4"}]}"#, "`focus` must be a JSON object"),
        (#"{"steps": [{"say": "x", "panel": "p", "focus": [1]}]}"#, "`focus` must be a JSON object"),
        (bigFocus, "over 4096 bytes"),
    ])
    func refused(_ json: String, _ message: String) throws {
        let refusal = try #require(try refusal(json), "\(json.prefix(80)) should be refused")
        #expect(refusal.contains(message), "\(refusal)")
    }

    @Test("the scheduler holds a script it received to the same panel rules")
    func schedulerRevalidates() {
        let script = PresentationScript(steps: [PresentationStep(say: "x", panel: .changes)])
        #expect(script.validationError?.message.contains("cannot be \"changes\"") == true)
        let tooBig = PresentationScript(steps: [PresentationStep(
            say: "x", panel: PanelID(rawValue: "p"), focus: .object(["k": .string(String(repeating: "y", count: 5000))]))])
        #expect(tooBig.validationError != nil)
    }

    @Test("present's description and schema describe panel steps, and keep the Display window wording")
    func describesPanelSteps() async throws {
        let server = DisplayMCPServer { _ in .error("unused") }
        let line = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
        let response = try #require(try await server.handle(line: line))
        let object = try #require(try JSONSerialization.jsonObject(with: response) as? [String: Any])
        let tools = try #require((object["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let present = try #require(tools.first { $0["name"] as? String == "present" })
        let description = try #require(present["description"] as? String)
        #expect(!description.contains("Changes window"))
        for phrase in ["`panel` you got back from show or show_file", #"{"lines": "12-18"}"#,
                       "names no `file` or `lines`", "no longer open is ignored"] {
            #expect(description.contains(phrase), "description lacks \"\(phrase)\"")
        }
        // natter#215: each d3 template's own `step` payload, so a graph can be narrated.
        let focusShapes = [#"{"node": id}"#, #"{"series": name}"#, #"{"start": t, "end"?: t}"#]
        for shape in focusShapes {
            #expect(description.contains(shape), "description lacks the focus \(shape)")
        }
        let steps = try #require((present["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])
        let item = try #require((steps["steps"] as? [String: Any])?["items"] as? [String: Any])
        let properties = try #require(item["properties"] as? [String: Any])
        #expect((properties["focus"] as? [String: Any])?["type"] as? String == "object")
        let focusDescription = try #require((properties["focus"] as? [String: Any])?["description"] as? String)
        for shape in [#"{"lines": "12-18"}"#] + focusShapes {
            #expect(focusDescription.contains(shape), "the focus property lacks \(shape)")
        }
        #expect((properties["panel"] as? [String: Any])?["pattern"] as? String == "^[A-Za-z0-9_-][A-Za-z0-9_.-]{0,63}$")
    }

    /// The owner's live check of 2026-10-03 (natter#215): a model that read
    /// `present` as lines-only declined to narrate a graph. Every phrase pinned
    /// above sits in a later sentence, so a description that still opened with
    /// "its lines are highlighted" passed all of them.
    @Test("present's description opens by naming panels, not only the workspace diff's lines")
    func descriptionOpensOnPanels() async throws {
        let server = DisplayMCPServer { _ in .error("unused") }
        let line = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
        let response = try #require(try await server.handle(line: line))
        let object = try #require(try JSONSerialization.jsonObject(with: response) as? [String: Any])
        let tools = try #require((object["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let present = try #require(tools.first { $0["name"] as? String == "present" })
        let description = try #require(present["description"] as? String)
        let stop = try #require(description.range(of: ". "), "the description has more than one sentence")
        let opening = String(description[..<stop.lowerBound])
        #expect(opening.contains("or through a panel you showed"))
        #expect(opening.contains("the panel's node, series or range"))
        #expect(opening.contains("highlighted in the Display window"), "natter#214's wording is kept")
        #expect(!opening.contains("its lines are highlighted"), "the lines-only opening is gone")
    }
}
