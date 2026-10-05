import Foundation

/// A change the agent asked to make to a file, as its tool call described it —
/// what the Changes window renders as a diff (natter#190's display channel,
/// first slice; ADR 0017).
///
/// It is the tool call's own INPUT, not a reading of the file: `oldText` is the
/// text the agent said it would replace, not what the file held. That is on
/// purpose. The tool-use line reaches us before an approval is answered, and
/// possibly before an auto-approved edit has run, so reading the file here would
/// race the edit itself; the input is the one thing that is complete and fixed
/// the moment it arrives.
public struct FileEdit: Codable, Sendable, Equatable, Identifiable {
    /// What produced it. A `write` replaces the whole file, and the agent's input
    /// holds only the new contents, so it renders as all-added lines.
    public enum Kind: String, Codable, Sendable, Equatable, CaseIterable {
        case edit
        case write
    }

    /// One `old → new` replacement. An `Edit` call has one; a `MultiEdit` has
    /// several, applied in order; a `Write` has one whose `oldText` is empty.
    public struct Replacement: Codable, Sendable, Equatable {
        public let oldText: String
        public let newText: String
        /// The tool's `replace_all`: every occurrence, not just the first.
        public let replaceAll: Bool

        public init(oldText: String, newText: String, replaceAll: Bool = false) {
            self.oldText = oldText
            self.newText = newText
            self.replaceAll = replaceAll
        }
    }

    /// The harness's own id for the call (Claude's `tool_use` id). Stable for the
    /// call's life, so a later message can address this edit — the "stable IDs
    /// from the first version" requirement of natter#190.
    public let id: String
    public let toolName: String
    public let kind: Kind
    public let filePath: String
    public let replacements: [Replacement]

    public init(
        id: String, toolName: String, kind: Kind, filePath: String,
        replacements: [Replacement]
    ) {
        self.id = id
        self.toolName = toolName
        self.kind = kind
        self.filePath = filePath
        self.replacements = replacements
    }

    /// The last path component — what a list row names the edit by.
    public var fileName: String { (filePath as NSString).lastPathComponent }
}
