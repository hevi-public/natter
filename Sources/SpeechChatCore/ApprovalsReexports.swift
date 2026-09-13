import Foundation
import NatterAgent
import NatterApprovals
import NatterProtocol
import NatterSupport

/// `public typealias` re-exports for what PR 5.1 (plan §3 Phase 5) moved into
/// NatterApprovals, so `speechtest`, `SpeechChatApp` and every call site in
/// this module keep compiling against `SpeechChatCore.<Name>` unchanged. The
/// same pattern as ProtocolReexports.swift / AgentReexports.swift; all of it
/// goes when `SpeechChatCore` does (plan §3, 8.1).
///
/// `PermissionAsk`'s phrasing methods need no re-export: they are an
/// `extension PermissionAsk` in NatterApprovals, and a cross-module extension
/// is visible wherever both modules are imported — which this module's files
/// are, through this one.
///
/// Declaration: NatterApprovals/PermissionRuleStore.swift. The old name is
/// already a typealias there; repeated here so `SpeechChatCore.ToolPermissionStore`
/// resolves too (AppModel, SettingsSheet and Chat.swift all spell it).
public typealias ToolPermissionStore = NatterApprovals.PermissionRuleStore
public typealias PermissionRuleStore = NatterApprovals.PermissionRuleStore
public typealias ToolDecisionRecord = NatterApprovals.ToolDecisionRecord
/// Declaration: NatterApprovals/ApprovalVoiceAnswer.swift (renamed from
/// `PermissionVoiceAnswer` in the move).
public typealias ApprovalVoiceAnswer = NatterApprovals.ApprovalVoiceAnswer
public typealias PermissionVoiceAnswer = NatterApprovals.ApprovalVoiceAnswer
/// Declaration: NatterApprovals/ApprovalNarrator.swift; the 0.8 s race is
/// `NarrationRace` in NatterApprovals/FirstAnswer.swift since PR 6.3 (it was
/// `ChatEngine.narrate`).
public typealias ApprovalNarrator = NatterApprovals.ApprovalNarrator
public typealias FirstAnswer = NatterApprovals.FirstAnswer
/// Declaration: NatterApprovals/ApprovalNarrationPreview.swift.
public typealias ApprovalNarrationPreview = NatterApprovals.ApprovalNarrationPreview
/// Declarations: NatterApprovals/ApprovalQueue.swift. Re-exported because the
/// app and the CLI now receive a settled approval from the engine and persist it
/// (PR 5.2b, `ChatEngine.init(onApprovalResolved:)`); `DecisionSource` travels
/// with it so a consumer can tell a spoken answer from a typed one.
public typealias ApprovalResolved = NatterApprovals.ApprovalResolved
public typealias DecisionSource = NatterApprovals.DecisionSource

extension ApprovalNarrationPreview {
    /// The `speechtest narrate <tool> <input-json>` entry point: builds the ask
    /// out of a `can_use_tool` input object, then runs both layers over it.
    ///
    /// Here and not in NatterApprovals because `ClaudePermissionRequest` is
    /// NatterAgent's reading of Claude's control protocol, and plan §1.2 allows
    /// NatterApprovals only the three shared leaves — an approval module that
    /// imported the Claude adapter would be exactly the harness coupling the
    /// module exists to avoid. This file already imports both, so the two
    /// halves meet in the legacy target until `natter narrate` is rebuilt on
    /// `ApprovalRequest` (plan §1.1, the `natter` executable row).
    ///
    /// Signature, output lines and error text are unchanged from the version
    /// that lived in ApprovalNarrator.swift, so `scripts/verify-narration.sh`
    /// reads the same two `sed` captures it always has.
    public static func run(toolName: String, inputJSON: String) async throws -> Result {
        let data = Data(inputJSON.utf8)
        guard let input = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CLIError("input must be a JSON object, e.g. '{\"command\":\"ls\"}'")
        }
        let argument = ClaudePermissionRequest.rawArgument(input: input)
        let ask = PermissionAsk(
            requestID: "preview",
            toolName: toolName,
            displayName: toolName,
            inputSummary: ClaudePermissionRequest.summarize(
                description: input["description"] as? String, input: input
            ),
            rawArgument: argument.text,
            rawArgumentIsStructured: argument.isStructured
        )
        return await run(ask: ask)
    }
}
