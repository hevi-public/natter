import Foundation
import NatterDisplay
import NatterProtocol
import NatterTestSupport
import NatterTrace
import Testing
@testable import NatterComposition

/// natter#205: a `present` step that names a canvas panel fires that panel's
/// `step(focus)` at the step's own playback start, in order, through the same
/// scheduler and the same `SessionServer.showDisplay` as a diff step. Only
/// the display action differs; the timing is `VoiceSessionPresentationTests`'
/// rig, unchanged.
struct VoiceSessionPresentationPanelTests {
    typealias Rig = VoiceSessionPresentationTests.Rig

    static let src = PanelID(rawValue: "src")
    static let graph = PanelID(rawValue: "graph")

    /// A panel step, a diff step, a step on another panel with the same
    /// focus, and a repeat of that one, which fires nothing again.
    static let script = PresentationScript(file: "Sources/A.swift", steps: [
        PresentationStep(say: "Here is the file.", panel: src, focus: .object(["lines": .string("3-4")])),
        PresentationStep(say: "And the change.", lines: LineRange(start: 12, end: 12)),
        PresentationStep(say: "The graph's node.", panel: graph, focus: .object(["lines": .string("3-4")])),
        PresentationStep(say: "Still that node.", panel: graph, focus: .object(["lines": .string("3-4")])),
    ])

    @Test("each panel step's display fires at its own playback start, in order, addressed to its panel")
    func panelStepsFireAtPlaybackStart() async throws {
        let synthesizer = ScriptedSynthesizer(gated: true)
        let rig = Rig(synthesizer: synthesizer)
        try await rig.startTurn()
        defer { synthesizer.releaseAll() }

        rig.present(Self.script)
        try await rig.waitUntil("step 1 to be queued") { synthesizer.generatedCount == 1 }
        #expect(rig.displayed == nil, "step 1 is queued, not playing: nothing is shown yet")

        synthesizer.release()
        try await rig.waitForPlaying("step 1 to play")
        #expect(rig.displayed == DisplayRequest(
            panel: Self.src, command: .step(panel: Self.src, focus: .object(["lines": .string("3-4")]))))
        try await rig.waitUntil("step 2 to be queued") { synthesizer.generatedCount == 2 }
        synthesizer.release()
        try await Task.sleep(for: .milliseconds(50))
        await rig.engine.drain()
        #expect(rig.displayed?.panel == Self.src, "step 2 is queued behind step 1: still step 1's display")

        await rig.finishPlaying()
        try await rig.waitForPlaying("step 2 to play")
        #expect(rig.displayed == DisplayRequest(
            panel: .changes, command: .showDiff(path: "Sources/A.swift", lines: LineRange(start: 12, end: 12))))

        try await rig.waitUntil("step 3 to be queued") { synthesizer.generatedCount == 3 }
        synthesizer.release()
        await rig.finishPlaying()
        try await rig.waitForPlaying("step 3 to play")
        #expect(rig.displayed == DisplayRequest(
            panel: Self.graph, command: .step(panel: Self.graph, focus: .object(["lines": .string("3-4")]))),
            "the same focus on another panel is a new display")
        let revision = rig.engine.latestSnapshot.get()?.displayRequestRevision

        try await rig.waitUntil("step 4 to be queued") { synthesizer.generatedCount == 4 }
        synthesizer.release()
        await rig.finishPlaying()
        try await rig.waitForPlaying("step 4 to play")
        #expect(rig.engine.latestSnapshot.get()?.displayRequestRevision == revision, "a repeated step fires nothing")

        await rig.finishPlaying()
        #expect(try await rig.answer() == .success("completed: spoke all 4 steps"))
        #expect(rig.steps == [
            .presentStep(step: 1, of: 4, file: nil, lines: nil),
            .presentStep(step: 2, of: 4, file: "Sources/A.swift", lines: "12"),
            .presentStep(step: 3, of: 4, file: nil, lines: nil),
            .presentStep(step: 4, of: 4, file: nil, lines: nil),
        ])
        _ = await rig.engine.stop()
    }

    @Test("a panel step that breaks a rule is refused before anything is spoken", .tags(.security))
    func refusedBeforeSpeaking() async throws {
        let synthesizer = ScriptedSynthesizer()
        let rig = Rig(synthesizer: synthesizer)
        try await rig.startTurn()
        rig.present(PresentationScript(steps: [
            PresentationStep(say: "Look.", file: "a.swift", panel: Self.src),
        ]))
        guard case .failure(.failed(let message)) = try await rig.answer() else {
            Issue.record("expected a refusal")
            return
        }
        #expect(message.contains("both `panel` and `file`"))
        #expect(synthesizer.generated.isEmpty)
        #expect(rig.displayed == nil)
        _ = await rig.engine.stop()
    }
}
