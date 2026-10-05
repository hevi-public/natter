import Foundation
import NatterCanvas
import NatterClient
import NatterDisplay
import NatterProtocol
import Testing
@testable import NatterApp

/// "A graph narrated through `present`" (natter#215, 2026-10-03): a `present`
/// step that names a canvas panel and a `focus` reaches that panel's template
/// `step` through `AppModel` and `CanvasPanels`, with the focus unchanged and
/// at no other panel. The focus here is written as the model writes it in a
/// `present` call and read by `PresentationScript.parse`, the helper's own
/// parser, so the test starts where the agent's words do.
///
/// Over `StubCanvasHost`s, so no WebContent process starts. The other legs of
/// the chain are tested where they live: `VoiceSessionPresentationPanelTests`
/// has the scheduler fire a panel step at its playback start, and
/// NatterCanvasTests' `GraphTemplateTests.stepHighlightsTheNeighbourhood` (and
/// the chart's and the timeline's equivalents) has the real page light what
/// the same payloads name.
@MainActor
struct AppModelPresentStepTests {
    private func frame(seq: UInt64, request: DisplayRequest?) -> ClientViewState {
        ClientViewState(
            status: .listening, transcript: [], transcriptRevision: 0, structureRevision: 0,
            partialText: "", micOpen: true, bargeIn: .full, claudeSessionID: nil,
            activeModel: nil, pendingApprovals: [], pendingSpeechText: nil,
            displayRequest: request, displayRequestRevision: seq,
            seq: seq, emittedAt: Date())
    }

    private func send(_ model: AppModel, _ request: DisplayRequest, seq: UInt64) async {
        model.viewModel?.apply(frame(seq: seq, request: request), via: .pump)
        await model.canvasPanels.settled()
    }

    private static func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    /// The `present` call's arguments, parsed as the MCP helper parses them.
    private static func script(_ arguments: String) throws -> PresentationScript {
        let object = try #require(try JSONSerialization.jsonObject(with: Data(arguments.utf8)) as? [String: Any])
        return try PresentationScript.parse(arguments: object).get()
    }

    /// What the scheduler sends the app for step `index` at its playback start,
    /// addressed to the panel the step names, as `SessionServer.showDisplay` does.
    private static func request(_ script: PresentationScript, step index: Int) throws -> DisplayRequest {
        let command = try #require(script.displayCommand(forStep: index))
        guard case .step(let panel, _) = command else {
            Issue.record("step \(index) is not a panel step: \(command)")
            return DisplayRequest(panel: .changes, command: command)
        }
        return DisplayRequest(panel: panel, command: command)
    }

    nonisolated static let modules = #"""
        {"nodes":[{"id":"app","group":"exe"},{"id":"protocol","label":"NatterProtocol"},{"id":"display"}],
         "edges":[{"from":"app","to":"protocol"},{"from":"display","to":"protocol"}]}
        """#

    @Test("a present step for a graph panel reaches that panel's step with its focus, and no other panel's")
    func graphFocusReachesTheGraphPanelOnly() async throws {
        let made = StubCanvasHosts()
        try await TempAppSupport().withModel(canvasPanels: StubCanvasHost.store(recording: made)) { model, _ in
            let notes = PanelID(rawValue: "notes")
            let graph = PanelID(rawValue: "graph")
            await send(model, DisplayRequest(panel: notes, command: .show(
                template: .markdown, data: .object(["markdown": .string("# Notes")]))), seq: 1)
            await send(model, DisplayRequest(panel: graph, command: .show(
                template: .graph, data: try Self.json(Self.modules))), seq: 2)

            let script = try Self.script(#"{"steps": [{"say": "The app.", "panel": "graph", "focus": {"node": "app"}}]}"#)
            await send(model, try Self.request(script, step: 0), seq: 3)

            let (notesHost, graphHost) = (made.hosts[0], made.hosts[1])
            #expect(graphHost.loaded == ["graph"])
            #expect(graphHost.rendered == [try Self.json(Self.modules)], "the step renders nothing again")
            #expect(graphHost.steps == [.object(["node": .string("app")])])
            #expect(notesHost.steps.isEmpty, "the markdown panel is not driven by the graph's step")
            #expect(model.canvasSelectionRequest?.panel == graph, "the step selects the graph's tab")
            #expect(model.workspaceDiffSelectionRequest == nil, "the Workspace diff is not touched")
        }
    }

    /// A template, the data it draws and the focus a step gives it, as JSON text.
    struct Narration: Sendable, CustomTestStringConvertible {
        let template: CanvasTemplateName
        let data: String
        let focus: String
        var testDescription: String { "\(template.rawValue) \(focus)" }
    }

    nonisolated static let narrations: [Narration] = [
        Narration(template: .graph, data: modules, focus: #"{"node":"app"}"#),
        Narration(template: .chart, data: """
            {"series":[{"name":"build","points":[[1,2],[2,3]]},{"name":"test","points":[[1,4],[2,5]]}]}
            """, focus: #"{"series":"test"}"#),
        // A zero stays the number 0 on its way (a value that is falsy in JavaScript, and `false` to a careless bridge).
        Narration(template: .timeline, data: """
            {"events":[{"label":"parse","start":0,"end":40},{"label":"layout","start":40,"end":120}],"unit":"ms"}
            """, focus: #"{"start":0,"end":40}"#),
        Narration(template: .timeline, data: """
            {"events":[{"label":"deploy","start":"2026-10-03T09:30:00Z"}]}
            """, focus: #"{"start":"2026-10-03T09:30:00Z"}"#),
    ]

    @Test("a present step's focus, in each d3 template's own shape, reaches that panel's step unchanged",
          arguments: narrations)
    func focusReachesTheTemplatesStep(_ narration: Narration) async throws {
        let made = StubCanvasHosts()
        try await TempAppSupport().withModel(canvasPanels: StubCanvasHost.store(recording: made)) { model, _ in
            let panel = PanelID(rawValue: "trace")
            let data = try Self.json(narration.data)
            await send(model, DisplayRequest(panel: panel, command: .show(template: narration.template, data: data)), seq: 1)

            let script = try Self.script(#"{"steps": [{"say": "Look.", "panel": "trace", "focus": \#(narration.focus)}]}"#)
            await send(model, try Self.request(script, step: 0), seq: 2)

            let host = try #require(made.hosts.first)
            #expect(host.loaded == [narration.template.rawValue])
            #expect(host.rendered == [data])
            #expect(host.steps == [try Self.json(narration.focus)])
        }
    }

    @Test("a narrated graph's steps arrive in order, and a panel step with no focus arrives as an empty one, which clears")
    func narratedGraphArrivesInOrder() async throws {
        let made = StubCanvasHosts()
        try await TempAppSupport().withModel(canvasPanels: StubCanvasHost.store(recording: made)) { model, _ in
            await send(model, DisplayRequest(panel: PanelID(rawValue: "graph"), command: .show(
                template: .graph, data: try Self.json(Self.modules))), seq: 1)

            let script = try Self.script("""
                {"steps": [
                  {"say": "The app depends on the protocol.", "panel": "graph", "focus": {"node": "app"}},
                  {"say": "And so does the display.", "panel": "graph", "focus": {"node": "display"}},
                  {"say": "Now the whole picture.", "panel": "graph"}
                ]}
                """)
            for index in script.steps.indices {
                await send(model, try Self.request(script, step: index), seq: UInt64(2 + index))
            }

            let host = try #require(made.hosts.first)
            #expect(host.steps == [
                .object(["node": .string("app")]), .object(["node": .string("display")]), .object([:]),
            ])
            #expect(host.rendered.count == 1)
        }
    }

    @Test("a focus the template cannot read still reaches the page unchanged: the page clears it, the app does not judge it")
    func unreadableFocusIsThePagesToJudge() async throws {
        let made = StubCanvasHosts()
        try await TempAppSupport().withModel(canvasPanels: StubCanvasHost.store(recording: made)) { model, _ in
            await send(model, DisplayRequest(panel: PanelID(rawValue: "graph"), command: .show(
                template: .graph, data: try Self.json(Self.modules))), seq: 1)

            // The server cannot know which template a panel has, so it checks a focus's size and that it is an object,
            // never its shape (natter#215): a wrong one costs a highlight, never the panel.
            let focus = #"{"node":3,"series":["x"],"extra":null}"#
            let script = try Self.script(#"{"steps": [{"say": "Look.", "panel": "graph", "focus": \#(focus)}]}"#)
            await send(model, try Self.request(script, step: 0), seq: 2)

            let host = try #require(made.hosts.first)
            #expect(host.steps == [try Self.json(focus)])
            #expect(model.canvasPanels.panels.first?.phase == .rendered, "a step never fails a panel")
        }
    }
}
