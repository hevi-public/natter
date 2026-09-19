import Foundation
import NatterAgent
import NatterApprovals
import NatterProtocol
import NatterSupport

// What is left of the legacy target's ApprovalsReexports.swift after PR 8.1: the
// eight `public typealias`es are gone (every call site names NatterApprovals now),
// and the one thing that was never a re-export stayed.

extension ApprovalNarrationPreview {
    /// The `natter narrate <tool> <input-json>` entry point: builds the ask
    /// out of a `can_use_tool` input object, then runs both layers over it.
    ///
    /// Here and not in NatterApprovals because `ClaudePermissionRequest` is
    /// NatterAgent's reading of Claude's control protocol, and plan §1.2 allows
    /// NatterApprovals only the three shared leaves — an approval module that
    /// imported the Claude adapter would be exactly the harness coupling the
    /// module exists to avoid. This target is where both halves may be imported, so
    /// the two meet here until `natter narrate` is rebuilt on `ApprovalRequest`
    /// (plan §1.1, the `natter` executable row).
    ///
    /// Signature, output lines and error text are unchanged from the version
    /// that lived in ApprovalNarrator.swift, so `scripts/verify-narration.sh`
    /// reads the same two `sed` captures it always has.
    public static func run(toolName: String, inputJSON: String) async throws -> Result {
        let data = Data(inputJSON.utf8)
        guard let input = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CLIError("input must be a JSON object, e.g. '{\"command\":\"ls\"}'")
        }
        let argument = ClaudePermissionRequest.rawArgument(input: input, toolName: toolName)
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
