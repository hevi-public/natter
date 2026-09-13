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
public enum ProcessEnvironment {
    /// This process's environment, as handed to a child process.
    public static var inherited: [String: String] {
        ProcessInfo.processInfo.environment
    }

    /// `inherited` with `directory` first on PATH, so a child that shells out
    /// to a sibling tool finds the one next to the executable we chose rather
    /// than whatever PATH happened to resolve first.
    public static func inherited(prependingToPATH directory: String) -> [String: String] {
        var environment = inherited
        environment["PATH"] = directory + ":" + (environment["PATH"] ?? "")
        return environment
    }

    /// PATH split into directories in search order; empty when PATH is unset.
    public static var searchPath: [String] {
        (inherited["PATH"] ?? "").split(separator: ":").map(String.init)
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
}
