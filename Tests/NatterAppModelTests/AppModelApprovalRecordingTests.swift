import Foundation
import NatterAgent
import Testing
@testable import NatterAppModel
import NatterApprovals
@testable import NatterComposition
import NatterProtocol

/// PR 7.6: verifies AppModel's half of the 5.2b seam end to end — that
/// `AppModel.approvalRecorder()` (the closure handed to every engine as
/// `onApprovalResolved`) writes every settled ask to the REAL
/// `PermissionRuleStore` it was constructed with, whichever `DecisionSource`
/// answered it, and that `AppModel.decide(_:_:)` itself never touches the
/// store directly (the bug PR 5.2b fixed: only the card's buttons used to
/// reach `permissions.record`, so a spoken or typed "always allow" was
/// forgotten at the next launch).
///
/// The engine-level half of this seam — that `ApprovalQueue.decide` emits
/// `.decided` for every `DecisionSource` and the engine hands it to
/// `onApprovalResolved` — is already covered end to end, over a real (headless)
/// pipeline, by `AlwaysAllowPersistsTests` in this target. This suite is
/// AppModel's own: it drives `AppModel` directly through `@testable import`,
/// with `PermissionRuleStore` pointed at a temp file so it never touches the
/// developer's real Application Support data, and it never starts the engine
/// (constructing one over `PipelineBackends.live` touches no hardware or
/// process until `start()` is called — see `InProcessComposition.make`), so
/// this suite is hermetic and needs no audio.
struct AppModelApprovalRecordingTests {
    /// Each test gets its own temp file and its own `AppModel` built over it —
    /// `PermissionRuleStore(fileURL:)` is the same test-only seam
    /// `PermissionRuleStoreTests` (NatterApprovalsTests) uses.
    @MainActor
    private func withModel(
        _ body: @MainActor (AppModel, PermissionRuleStore) async -> Void
    ) async {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("natter-appmodel-rules-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = PermissionRuleStore(fileURL: url)
        let model = AppModel(permissions: store)
        await body(model, store)
    }

    private func ask(_ requestID: String, tool: String, argument: String = "x") -> PermissionAsk {
        PermissionAsk(
            requestID: requestID, toolName: tool, displayName: tool,
            inputSummary: argument, rawArgument: argument
        )
    }

    /// Recording is dispatched as `Task { @MainActor in ... }` off the
    /// (nonisolated) closure `approvalRecorder()` returns — the same hop the
    /// engine's actor uses in product code — so a caller on the MainActor has
    /// to yield before the write lands.
    @MainActor
    private func settle() async {
        for _ in 0..<10 { await Task.yield() }
    }

    @Test("the recorder writes an always-allow answered by voice")
    func recordsVoiceAlwaysAllow() async {
        await withModel { model, store in
            let recorder = model.approvalRecorder()
            recorder(NatterApprovals.ApprovalResolved(ask: ask("r1", tool: "Bash"), decision: .allowAlways, source: .voice))
            await settle()
            #expect(store.alwaysAllowed == ["Bash"])
            #expect(store.decisions.map(\.toolName) == ["Bash"])
            #expect(store.decisions.map(\.decision) == [.allowAlways])
        }
    }

    @Test("the recorder writes an always-allow answered by typed text")
    func recordsTypedAlwaysAllow() async {
        await withModel { model, store in
            let recorder = model.approvalRecorder()
            recorder(NatterApprovals.ApprovalResolved(ask: ask("r2", tool: "Write"), decision: .allowAlways, source: .typed))
            await settle()
            #expect(store.alwaysAllowed == ["Write"])
        }
    }

    @Test("the recorder writes an always-allow answered through the card/UI, same as before 5.2b")
    func recordsUIAlwaysAllow() async {
        await withModel { model, store in
            let recorder = model.approvalRecorder()
            recorder(NatterApprovals.ApprovalResolved(ask: ask("r3", tool: "Read"), decision: .allowAlways, source: .ui))
            await settle()
            #expect(store.alwaysAllowed == ["Read"])
        }
    }

    @Test("an allowOnce or a deny is recorded as history but creates no standing rule, from any source")
    func onceAndDenyCreateNoRule() async {
        await withModel { model, store in
            let recorder = model.approvalRecorder()
            recorder(NatterApprovals.ApprovalResolved(ask: ask("r4", tool: "Bash"), decision: .allowOnce, source: .voice))
            recorder(NatterApprovals.ApprovalResolved(ask: ask("r5", tool: "Edit"), decision: .deny, source: .ui))
            await settle()
            #expect(store.alwaysAllowed.isEmpty)
            #expect(store.decisions.count == 2)
        }
    }

    @Test("every settled ask is recorded exactly once, never twice")
    func recordsExactlyOnce() async {
        await withModel { model, store in
            let recorder = model.approvalRecorder()
            recorder(NatterApprovals.ApprovalResolved(ask: ask("r6", tool: "Bash"), decision: .allowAlways, source: .voice))
            await settle()
            #expect(store.decisions.count == 1)
        }
    }

    /// The bug PR 5.2b fixed, characterized directly: `decide(_:_:)` only
    /// forwards to the engine (`engine?.decidePermission(requestID:decision:)`,
    /// read in `AppModel.swift`) and never calls `permissions.record` itself.
    /// With no ask by this id actually pending in the (unstarted) engine's
    /// queue, `ApprovalQueue.decide` cannot find it and emits no `.decided`
    /// effect (see `ApprovalQueueTests` for that guard on the engine side) —
    /// so if `decide` wrote to the store on its own, this would be the one
    /// place that caught it.
    @Test("decide() never writes to the permission store directly — only the engine's report does")
    func decideDoesNotRecordDirectly() async {
        await withModel { model, store in
            model.decide(ask("no-such-id", tool: "Bash"), .allowAlways)
            model.decide(ask("no-such-id-2", tool: "Bash"), .allowOnce)
            await settle()
            #expect(store.decisions.isEmpty)
            #expect(store.alwaysAllowed.isEmpty)
        }
    }
}
