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
}
