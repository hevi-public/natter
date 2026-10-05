import Foundation
import NatterProtocol
import NatterSupport
import Testing
@testable import NatterDisplay

/// natter#214 (2026-10-03): the `diff` template renders natter's own reading
/// of the workspace, fed by reference from natter's git read (ADR 0019 item
/// 8). The agent may not draw into it: if it could, its own data would pass
/// for what git says changed. `diff` is a `CanvasTemplateName`, so it decodes
/// on the socket; the refusal is `ShowCall.validate`, which the helper and
/// the socket both run.
struct DisplayShowReservedTemplateTests {
    static let diffData = JSONValue.object(["json": .string(#"{"files":[]}"#)])

    @Test("show refuses the diff template in the helper and in the rules the socket runs, and never offers it",
          .tags(.security))
    func diffTemplateIsRefused() async throws {
        // The rules, as the socket server applies them to a decoded command.
        for panel in [nil, PanelID(rawValue: "notes")] {
            #expect(ShowCall.validate(.show(template: .diff, data: Self.diffData), panel: panel)
                == .reservedTemplate(.diff))
        }
        // The helper's parse of the raw tool arguments.
        let parsed = ShowCall.parse(arguments: ["template": "diff", "data": ["json": #"{"files":[]}"#]])
        #expect(parsed == .failure(.reservedTemplate(.diff)))

        // The whole tool call: an isError naming the alternative, and nothing reaches the socket.
        let reached = LockedBox(false)
        let server = DisplayMCPServer(sender: { _ in .error("unused") }, shower: { _, _ in
            reached.set(true)
            return .ok(PanelID(rawValue: "should-not-happen"))
        })
        let call = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": ["name": "show", "arguments": ["template": "diff", "data": ["json": "{}"]]],
        ] as [String: Any])
        let response = try #require(try await server.handle(line: call))
        let object = try #require(try JSONSerialization.jsonObject(with: response) as? [String: Any])
        let result = try #require(object["result"] as? [String: Any])
        #expect(result["isError"] as? Bool == true)
        let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String
        #expect(text?.contains("use show_diff or present") == true, "\(text ?? "nil")")
        #expect(!reached.get())

        // tools/list: the schema's enum and the description list only what the agent may choose.
        let list = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
        let listLine = try #require(try await server.handle(line: list))
        let listed = try #require(try JSONSerialization.jsonObject(with: listLine) as? [String: Any])
        let tools = try #require((listed["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let show = try #require(tools.first { $0["name"] as? String == "show" })
        let properties = try #require((show["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])
        let offered = try #require((properties["template"] as? [String: Any])?["enum"] as? [String])
        #expect(!offered.contains("diff"))
        #expect(!(show["description"] as? String ?? "").contains("diff:"))
        #expect(!ShowCall.Problem.unknownTemplate("x").message.contains("diff"))
    }
}
