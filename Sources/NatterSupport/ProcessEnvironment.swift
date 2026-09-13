import Foundation

/// The process environment, read in one place so every other module takes
/// values instead of env names. `scripts/check-architecture.py` (rule 6)
/// allows `ProcessInfo.processInfo.environment` only in this file and
/// `TraceConfig.swift`, both here in the Foundation-only leaf.
///
/// Why anything besides `TraceConfig` needs it: a subprocess we spawn
/// inherits our environment, and the PATH it inherits decides which `node`
/// and which `claude` it finds — see the install-shadowing incident recorded
/// in `NatterAgent/ClaudeCLIHarness.swift` (moved there in PR 2.2).
///
/// Every rule about the shape of that environment is a pure function of a
/// dictionary (`prepending(_:toPATHIn:)`, `searchPath(in:)`), with a live-read
/// wrapper beside it — `TraceConfig.fromEnvironment(_:)` / `fromProcessEnvironment()`
/// split the same way and for the same reason. The live read is not a testable
/// input: this process's environment changes under its own tests (PR 5.0
/// measured it, `TraceReplayer` sets `SPEECHCHAT_NO_NARRATOR` once per process),
/// so a test that reads it twice and compares the two reads fails whenever the
/// write lands in between — 1 run in 30, by measurement.
public enum ProcessEnvironment {
    /// This process's environment, as handed to a child process.
    public static var inherited: [String: String] {
        ProcessInfo.processInfo.environment
    }

    /// `environment` with `directory` first on PATH, so a child that shells out
    /// to a sibling tool finds the one next to the executable we chose rather
    /// than whatever PATH happened to resolve first. Pure: the whole rule, with
    /// no read of anything.
    public static func prepending(
        _ directory: String, toPATHIn environment: [String: String]
    ) -> [String: String] {
        var environment = environment
        environment["PATH"] = directory + ":" + (environment["PATH"] ?? "")
        return environment
    }

    /// `inherited`, run through `prepending(_:toPATHIn:)`.
    public static func inherited(prependingToPATH directory: String) -> [String: String] {
        prepending(directory, toPATHIn: inherited)
    }

    /// `environment`'s PATH split into directories in search order; empty when
    /// PATH is unset.
    public static func searchPath(in environment: [String: String]) -> [String] {
        (environment["PATH"] ?? "").split(separator: ":").map(String.init)
    }

    /// The inherited PATH, in search order.
    public static var searchPath: [String] {
        searchPath(in: inherited)
    }

    // MARK: - NatterApprovals seams (PR 5.1)

    /// `SPEECHCHAT_NO_NARRATOR` — switches the on-device paraphraser off so the
    /// deterministic announcement is the only thing speaking. The line every
    /// Mac without Apple Intelligence gets, which is why it has to be
    /// reachable on a Mac that has it (`scripts/verify-narration.sh` runs its
    /// whole template half under this flag).
    ///
    /// Presence, not value: set-to-anything means off, exactly as the read in
    /// `ApprovalNarrator.init` did before the move.
    public static var narratorDisabled: Bool {
        inherited["SPEECHCHAT_NO_NARRATOR"] != nil
    }

    /// `SPEECHCHAT_PERMISSIONS_FILE` — where `PermissionRuleStore` keeps the
    /// always-allow rules, overridable so a probe can exercise the real
    /// persistence path without rewriting the user's own rules
    /// (`scripts/verify-permission.sh a`). nil when unset OR empty: an empty
    /// override is not a path, and treating it as one wrote to "".
    public static var permissionRulesFileOverride: String? {
        guard let value = inherited["SPEECHCHAT_PERMISSIONS_FILE"], !value.isEmpty else {
            return nil
        }
        return value
    }

    // MARK: - NatterClient seam (PR 6.2)

    /// `SPEECHCHAT_THINK_CUE_SCALE` — one factor compressing every thinking-cue
    /// duration so `scripts/verify-thinking.sh` can exercise a 45-second
    /// escalation without waiting 45 seconds (see `VoiceClient.thinkingCueScale`
    /// for why no probe can summon a real unbroken think). Raw, because the
    /// parsing and the "must be > 0" rule belong with the cue timings they scale.
    ///
    /// Moved here from `ChatEngine` in PR 6.2 with the cue schedulers: the read was
    /// the last `ProcessInfo.processInfo.environment` left in `SpeechChatCore`, and
    /// rule 6 of the architecture check allows it only in this leaf.
    public static var thinkingCueScale: String? {
        inherited["SPEECHCHAT_THINK_CUE_SCALE"]
    }
}
