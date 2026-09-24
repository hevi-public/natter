import Foundation

/// The models the app offers, in menu order.
///
/// Tier ALIASES, not pinned ids: `claude --model` documents an alias as "the
/// latest model" for that tier, so this list does not go stale when a new
/// generation ships. (The CLI has no way to enumerate models — no subcommand,
/// nothing in --help, and an invalid --model errors without listing valid
/// ones — so the tiers themselves have to live here.) What an alias resolved
/// to is read back from the session's init event; see `ClientViewState.activeModel`.
public enum ModelCatalog {
    public struct Choice: Identifiable, Hashable, Sendable {
        /// Exactly what is handed to `claude --model`.
        public let id: String
        public let name: String
    }

    public static let all: [Choice] = [
        Choice(id: "fable", name: "Fable"),
        Choice(id: "opus", name: "Opus"),
        Choice(id: "sonnet", name: "Sonnet"),
        Choice(id: "haiku", name: "Haiku"),
    ]

    /// What "Default" maps to until the user chooses otherwise, and the
    /// landing place for a stored value this build cannot make sense of.
    public static let fallbackDefault = "sonnet"

    public static func isKnown(_ id: String) -> Bool {
        all.contains { $0.id == id }
    }

    /// Display name, falling back to the raw value so an unrecognized one
    /// stays legible instead of rendering as nothing.
    public static func name(for id: String) -> String {
        all.first { $0.id == id }?.name ?? id
    }

    /// Folds anything already on disk onto a tier alias. This app pinned exact
    /// ids until 2026-08-28, so conversations (and the saved default) still
    /// carry values like `claude-opus-5`; without this they would match no row
    /// and the picker would show nothing selected. An exact id carries its tier
    /// as the second component, which covers generations that do not exist yet.
    /// nil — including for a value that maps to nothing — means "follow the
    /// default", which is the right landing place for a model we cannot offer.
    public static func normalized(_ id: String?) -> String? {
        guard let id, !id.isEmpty else { return nil }
        if isKnown(id) { return id }
        let parts = id.split(separator: "-")
        if parts.count >= 2, parts[0] == "claude", isKnown(String(parts[1])) {
            return String(parts[1])
        }
        return nil
    }

    /// Menu title for the chat picker. There is no separate "Default" row —
    /// the row that IS the default carries the marker, so the default model
    /// never appears twice.
    public static func menuTitle(for choice: Choice, default defaultModel: String) -> String {
        choice.id == defaultModel ? "\(choice.name) (Default)" : choice.name
    }
}
