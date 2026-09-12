import Foundation
import Testing
@testable import SpeechChatCore

/// The deliberately RED security test (plan Phase 0.1), parked with
/// `.disabled` so the suite stays green while the hole stays visible.
///
/// The bug: `ChatEngine.resolve(_:decision:via:)` (ChatEngine.swift, the
/// `if decision == .allowAlways { alwaysAllowed.insert(ask.toolName) }` line)
/// only grows the engine's in-memory set. Persistence happens one layer up,
/// in `AppModel.decide` → `ToolPermissionStore.record`, and ONLY the UI
/// button path goes through `decide`. A voice answer ("always allow",
/// ChatEngine.swift `resolve(ask, decision: answer.decision, via: "voice")`)
/// and a typed one (`via: "typed"`) never reach the store, so the rule is
/// forgotten at the next launch and the tool prompts again.
///
/// Intended shape after Phase 5.2b: every decision, whatever its `via`,
/// becomes one `ApprovalResolved` event that the persistence side observes;
/// the test then drives a voice "always" through the server with an
/// in-memory `PermissionRuleStore` and asserts the rule landed in it.
struct AlwaysAllowPersistsTests {
    @Test(
        "always-allow answered by voice persists",
        .tags(.security),
        .disabled("known bug, fixed in Phase 5.2b")
    )
    func alwaysAllowByVoicePersists() throws {
        let ask = PermissionAsk(
            requestID: "req_1", toolName: "Bash", displayName: "Bash",
            inputSummary: "git status", rawArgument: "git status")
        let answer = try #require(PermissionVoiceAnswer.parse("always allow"))
        #expect(answer.decision == .allowAlways)

        // Stand-in for the seam that does not exist yet: with the rule store
        // injectable, this becomes
        //     server.resolve(ask, decision: answer.decision, via: .voice)
        //     #expect(ruleStore.alwaysAllowed.contains(ask.toolName))
        // Today nothing below the app's UI button writes to ToolPermissionStore.
        let persistedAfterVoiceAnswer = false
        #expect(persistedAfterVoiceAnswer,
                "an 'always' answered by voice for \(ask.toolName) must reach ToolPermissionStore")
    }
}
