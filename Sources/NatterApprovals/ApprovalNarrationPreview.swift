import Foundation
import NatterProtocol

// Moved from `SpeechChatCore/ApprovalNarrator.swift` in PR 5.1 (plan §3 Phase
// 5) and split in two along the module boundary:
//
//   - `run(ask:)`, below, is the whole of what the preview does — prewarm,
//     race-free single call, both layers reported. It needs nothing but a
//     `PermissionAsk`.
//   - `run(toolName:inputJSON:)`, which turns a `can_use_tool` input object
//     into that ask, stayed an `extension ApprovalNarrationPreview` in the
//     composition layer (`NatterComposition/ApprovalNarrationCLI.swift` since PR
//     8.1, `SpeechChatCore/ApprovalsReexports.swift` before it): it reads Claude's wire
//     format through `NatterAgent.ClaudePermissionRequest`, and NatterApprovals
//     must not import NatterAgent (both are server modules; plan §1.2 allows
//     each only the three shared leaves). `speechtest narrate` calls the same
//     spelling as before and `scripts/verify-narration.sh` sees no change.

/// Debug surface behind `speechtest narrate`: runs one made-up ask through
/// both layers and reports what each produced.
///
/// This repo verifies by script rather than unit test, and the phrasing is the
/// part that needs the most eyeballing — being able to sweep a fixture list
/// without driving a whole voice session is what makes it tunable.
public enum ApprovalNarrationPreview {
    public struct Result: Sendable {
        /// What plays with no model: `PermissionAsk.spokenAnnouncement`.
        public let template: String
        /// What plays with the narrator's phrase, when it had a usable one.
        public let narrated: String
        /// The phrase itself, nil if the narrator declined or was unavailable.
        public let phrase: String?
        public let milliseconds: Int
    }

    /// Runs both layers over one ask. No deadline: the point of the preview is
    /// to see what the narrator actually says and how long it took, which a
    /// 0.8 s cut-off would hide (the engine's own deadline is in
    /// `NarrationRace.phrase`, over `FirstAnswer`).
    public static func run(ask: PermissionAsk) async -> Result {
        let narrator = ApprovalNarrator(log: { fputs("  [\($0)]\n", stderr) })
        await narrator.prewarm()
        let started = Date()
        let phrase = await narrator.phrase(for: ask)
        return Result(
            template: ask.spokenAnnouncement,
            narrated: ask.spokenAnnouncement(object: phrase),
            phrase: phrase,
            milliseconds: Int(Date().timeIntervalSince(started) * 1000)
        )
    }
}
