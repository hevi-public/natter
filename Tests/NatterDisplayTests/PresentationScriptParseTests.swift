import Foundation
import NatterProtocol
import Testing
@testable import NatterDisplay

/// `PresentationScript.parse(arguments:)`: the `present` tool's arguments —
/// agent-written JSON — to a script, or the message the agent gets back
/// (natter#204). Every refusal is a sentence the agent can act on.
struct PresentationScriptParseTests {
    private func arguments(_ json: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private func refusal(_ json: String) throws -> String? {
        switch PresentationScript.parse(arguments: try arguments(json)) {
        case .success: return nil
        case .failure(let problem): return problem.message
        }
    }

    @Test("a well-formed call parses: say trimmed, lines parsed, the top-level file kept")
    func wellFormed() throws {
        let parsed = PresentationScript.parse(arguments: try arguments("""
            {"file": "Sources/A.swift", "steps": [
              {"say": "  First the parser.  ", "lines": "12-18"},
              {"say": "Then its caller.", "file": "Sources/B.swift", "lines": "40"},
              {"say": "Done."}
            ]}
            """))
        #expect(parsed == .success(PresentationScript(file: "Sources/A.swift", steps: [
            PresentationStep(say: "First the parser.", lines: LineRange(start: 12, end: 18)),
            PresentationStep(say: "Then its caller.", file: "Sources/B.swift", lines: LineRange(start: 40, end: 40)),
            PresentationStep(say: "Done."),
        ])))
    }

    /// The shape a model produced against the probe's permissive stub schema
    /// on 2026-09-28 (`{"steps": ["draft", "review", "ship"]}`).
    @Test("bare-string steps are refused with a message showing the object form")
    func bareStringsRefused() throws {
        let message = try #require(try refusal(#"{"steps": ["draft", "review", "ship"]}"#))
        #expect(message.contains("step 1 must be an object"))
        #expect(message.contains("not a bare string"))
    }

    @Test("each shape and limit violation is refused with its own message", arguments: [
        (#"{}"#, "present needs `steps`"),
        (#"{"steps": "one"}"#, "present needs `steps`"),
        (#"{"steps": []}"#, "at least one step"),
        (#"{"steps": [1]}"#, "step 1 must be an object with a `say` string"),
        (#"{"steps": [{"lines": "3"}]}"#, "step 1 needs a `say` string"),
        (#"{"steps": [{"say": 7}]}"#, "step 1 needs a `say` string"),
        (#"{"steps": [{"say": "   "}]}"#, "step 1's `say` is empty"),
        (#"{"steps": [{"say": "ok"}, {"say": "x", "lines": "0-4", "file": "a"}]}"#, "step 2's `lines` must be"),
        (#"{"steps": [{"say": "x", "lines": 12, "file": "a"}]}"#, "step 1's `lines` must be"),
        (#"{"steps": [{"say": "x", "lines": "12"}]}"#, "step 1 gives `lines` but no `file`"),
        (#"{"steps": [{"say": "x", "file": 3}]}"#, "step 1's `file` must be a path string"),
        (#"{"steps": [{"say": "x", "file": ""}]}"#, "step 1's `file` must be a non-empty path"),
        (#"{"file": ["a"], "steps": [{"say": "x"}]}"#, "`file` must be a path string"),
    ])
    func refusals(_ sample: (String, String)) throws {
        let message = try #require(try refusal(sample.0))
        #expect(message.contains(sample.1), "got: \(message)")
    }

    @Test("the step and length limits are exactly 8 and 240")
    func limits() throws {
        let eight = (1...8).map { #"{"say": "Step \#($0)."}"# }.joined(separator: ",")
        #expect(try refusal(#"{"steps": [\#(eight)]}"#) == nil)
        let nine = (1...9).map { #"{"say": "Step \#($0)."}"# }.joined(separator: ",")
        #expect(try refusal(#"{"steps": [\#(nine)]}"#)?.contains("at most 8 steps; this call had 9") == true)

        let exactly = String(repeating: "a", count: 240)
        #expect(try refusal(#"{"steps": [{"say": "\#(exactly)"}]}"#) == nil)
        let over = String(repeating: "a", count: 241)
        #expect(try refusal(#"{"steps": [{"say": "\#(over)"}]}"#)?.contains("241 characters; the limit is 240") == true)
    }

    @Test("a script decoded from the socket is held to the same limits")
    func typedValueValidated() {
        #expect(PresentationScript(steps: []).validationError != nil)
        #expect(PresentationScript(steps: [PresentationStep(say: "")]).validationError != nil)
        #expect(PresentationScript(steps: [PresentationStep(say: "x", lines: LineRange(start: 1, end: 2))])
            .validationError != nil)
        #expect(PresentationScript(file: "a", steps: [PresentationStep(say: "x", lines: LineRange(start: 1, end: 2))])
            .validationError == nil)
    }
}
