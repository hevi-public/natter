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
/// measured it, `TraceReplayer` sets `NATTER_NO_NARRATOR` once per process),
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

    // MARK: - The 8.2 rename (NATTER_* with SPEECHCHAT_* honoured one release)

    /// The prefix every environment variable this project owns carries since PR
    /// 8.2, and the one it carried before.
    public static let keyPrefix = "NATTER_"
    public static let legacyKeyPrefix = "SPEECHCHAT_"

    /// `environment[key]`, falling back to the pre-8.2 `SPEECHCHAT_` spelling of
    /// the same key. THE one place the rename's compatibility window lives (ADR
    /// 0004: "`SPEECHCHAT_*` are read alongside `NATTER_*` for one release after
    /// the rename"), so removing the window is deleting one function body rather
    /// than auditing nine call sites.
    ///
    /// Two rules, both deliberate:
    ///
    /// 1. **Presence, not non-emptiness.** A key that EXISTS wins even when its
    ///    value is empty, and the legacy name is consulted only when the new name
    ///    is absent entirely. This function cannot apply an emptiness rule
    ///    because its callers disagree about one: `TraceConfig` and
    ///    `AppSupportLocator` treat an empty value as "no override", while
    ///    `narratorDisabled` treats set-to-anything as "off". Each keeps its own
    ///    rule, applied to whatever this returns. The useful consequence:
    ///    `NATTER_X=` explicitly switches off a stale `SPEECHCHAT_X` still
    ///    exported in some shell profile, instead of being silently overruled
    ///    by it.
    /// 2. **Only `NATTER_`-prefixed keys have a legacy twin.** A key that is not
    ///    one of ours gets a plain lookup, so this is safe to route every read
    ///    through.
    public static func renamed(_ key: String, in environment: [String: String]) -> String? {
        if let value = environment[key] { return value }
        guard key.hasPrefix(keyPrefix) else { return nil }
        return environment[legacyKeyPrefix + key.dropFirst(keyPrefix.count)]
    }

    /// `renamed(_:in:)` against this process's environment.
    public static func renamed(_ key: String) -> String? {
        renamed(key, in: inherited)
    }

    // MARK: - NatterApprovals seams (PR 5.1)

    /// `NATTER_NO_NARRATOR` (`SPEECHCHAT_NO_NARRATOR` one release longer) —
    /// switches the on-device paraphraser off so the
    /// deterministic announcement is the only thing speaking. The line every
    /// Mac without Apple Intelligence gets, which is why it has to be
    /// reachable on a Mac that has it (`scripts/verify-narration.sh` runs its
    /// whole template half under this flag).
    ///
    /// Presence, not value: set-to-anything means off, exactly as the read in
    /// `ApprovalNarrator.init` did before the move.
    public static let narratorDisabledKey = keyPrefix + "NO_NARRATOR"
    public static var narratorDisabled: Bool {
        renamed(narratorDisabledKey) != nil
    }

    // `permissionRulesFileOverride` lived here between PR 5.1 and PR 7.4. It is
    // now one of `AppSupportLocator`'s three file overrides, with the same key
    // and the same "set and non-empty" rule: a store asks the locator where its
    // file is and gets the override folded in, instead of each store combining
    // an override accessor here with a default path of its own. The
    // process-environment read is still this file's — the locator reads
    // `inherited` above.

    // MARK: - NatterClient seam (PR 6.2)

    /// `NATTER_THINK_CUE_SCALE` (`SPEECHCHAT_THINK_CUE_SCALE` one release
    /// longer) — one factor compressing every thinking-cue
    /// duration so `scripts/verify-thinking.sh` can exercise a 45-second
    /// escalation without waiting 45 seconds (see `VoiceClient.thinkingCueScale`
    /// for why no probe can summon a real unbroken think). Raw, because the
    /// parsing and the "must be > 0" rule belong with the cue timings they scale.
    ///
    /// Moved here from `ChatEngine` in PR 6.2 with the cue schedulers: the read was
    /// the last `ProcessInfo.processInfo.environment` left in `SpeechChatCore`, and
    /// rule 6 of the architecture check allows it only in this leaf.
    public static let thinkingCueScaleKey = keyPrefix + "THINK_CUE_SCALE"
    public static var thinkingCueScale: String? {
        renamed(thinkingCueScaleKey)
    }
}
