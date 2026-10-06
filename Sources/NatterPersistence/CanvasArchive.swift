import Foundation
import NatterProtocol

// natter#233 (2026-10-06, ADR 0019 item 5's amendment of the same date): the
// Display window's archived panels survive a relaunch of the conversation they
// came from. One sidecar file per conversation, not a field of `Conversation`:
// `conversations.json` is rewritten on every debounced transcript delta, and
// folding up to `CanvasArchiveLimits.maxDataBytes` of panel data into it would
// multiply the cost of every streaming reply. The ADR records the choice and
// the alternative.

/// What bounds one conversation's archive, on disk and in memory alike.
public enum CanvasArchiveLimits {
    /// Most archived panels kept for one conversation. Past it the panel
    /// archived LONGEST AGO goes (`CanvasPanels.archive`), not the new one.
    /// 32 is four times the eight live panels: room for a working day's
    /// worth of put-away panels, and a number the Archived list stays
    /// readable at.
    public static let maxPanels = 32
    /// Most bytes of panel data (`JSONValue.encodedByteCount`, summed) kept
    /// for one conversation: `ReplayBuffer.defaultDisplayDataBudget`'s 8 MiB,
    /// the budget the replay ring already holds a session's `show` data to
    /// (ADR 0019 item 8). A single `show` is at most 240 KiB and a `show_file`
    /// at most 2 MiB (`maxDataBytes(for:)`), so the cap bites only on many
    /// large panels.
    public static let maxDataBytes = 8 * 1024 * 1024

    /// The most one panel's data may weigh on disk. NatterCanvas's own limits
    /// (`CanvasTemplateRegistry`), restated because this module may not import
    /// it; `CanvasArchiveLimitsAgreeTests` fails if they drift apart.
    public static func maxDataBytes(for template: CanvasTemplateName) -> Int {
        switch template {
        case .code: return 2 * 1024 * 1024
        case .diff: return 0
        case .markdown, .graph, .chart, .timeline: return DisplayLimits.maxShowDataBytes
        }
    }
}

/// What a conversation reads under, as `ReadScope` takes it: the workspace
/// its engine's agent works in and the folders it may never read. Handed in
/// when a conversation's archive is loaded, so a `show_file` panel kept from
/// before a folder became private is not brought back
/// (INV-DISPLAY-read-never-wider-than-agent).
public struct CanvasArchiveScope: Sendable, Equatable {
    public var workspaceDirectory: String?
    public var privateFolders: [String]
    public var home: String

    public init(
        workspaceDirectory: String?, privateFolders: [String],
        home: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) {
        self.workspaceDirectory = workspaceDirectory
        self.privateFolders = privateFolders
        self.home = home
    }
}

/// One archived panel: everything `unarchive` needs to render it again.
/// Template and data are the same JSON the agent sent (never code, ADR 0019
/// item 3); the title is the agent's plain text.
///
/// `id` and `template` are plain strings, not `PanelID` and
/// `CanvasTemplateName`: a record naming a template this build no longer has
/// must lose that one panel at validation, not fail to decode the whole file.
public struct ArchivedCanvasPanel: Codable, Equatable, Sendable {
    public var id: String
    public var template: String
    public var title: String
    /// When the AGENT last showed the panel (not when it was archived).
    public var shownAt: Date
    public var data: JSONValue
    /// The last `present` step applied to the panel (natter#205), re-applied
    /// after the data renders again.
    public var step: JSONValue?

    public init(
        id: PanelID, template: CanvasTemplateName, title: String, shownAt: Date,
        data: JSONValue, step: JSONValue? = nil
    ) {
        self.id = id.rawValue
        self.template = template.rawValue
        self.title = title
        self.shownAt = shownAt
        self.data = data
        self.step = step
    }

    /// Why this panel may not be kept, or nil when it may. The one rule, used
    /// both before a panel is written and when a file is read back: a file is
    /// input like any other, and a hand-edited or older one must not bring
    /// back what a `show` could not have shown.
    ///
    /// - A panel needs a valid canvas name and one of the templates the agent
    ///   can reach: `diff` is natter's own reading of the workspace's git state
    ///   and is never archived (the agent's panels are never `diff`).
    /// - Its data and step must fit the limits a live panel is held to.
    /// - A `code` panel is natter's own read of a workspace file (`show_file`).
    ///   It is kept only when there is text to show (a refused, binary or
    ///   too-large read is a fixed notice naming a path, which is not worth
    ///   writing), and only while its path is still readable under THIS
    ///   conversation's rules: the file was read under the workspace and
    ///   private folders of the day, and the copy on disk must not outlive
    ///   either becoming something else.
    ///
    /// - Parameter writtenUnder: the workspace the panel was read under, as
    ///   the record names it. For a panel about to be written, the scope's own.
    public func persistenceProblem(scope: CanvasArchiveScope, writtenUnder: String?) -> String? {
        guard PanelID(rawValue: id).isCanvasPanel else { return "not a canvas panel name" }
        guard let template = CanvasTemplateName(rawValue: template), template != .diff else {
            return "template \(self.template) is not one that is kept"
        }
        guard !title.isEmpty, title.count <= DisplayLimits.maxTitleCharacters else { return "bad title" }
        guard let bytes = try? data.encodedByteCount(), bytes <= CanvasArchiveLimits.maxDataBytes(for: template) else {
            return "data over the \(template.rawValue) limit"
        }
        if let step {
            guard let stepBytes = try? step.encodedByteCount(), stepBytes <= DisplayLimits.maxStepFocusBytes else {
                return "step over the limit"
            }
        }
        if template == .code { return codeProblem(scope: scope, writtenUnder: writtenUnder) }
        return nil
    }

    /// Whether this panel may be written for a conversation under `scope`:
    /// `persistenceProblem` with the scope's own workspace as the one it was
    /// read under, which is what a panel in memory has.
    public func isKept(under scope: CanvasArchiveScope) -> Bool {
        persistenceProblem(scope: scope, writtenUnder: scope.workspaceDirectory) == nil
    }

    private func codeProblem(scope: CanvasArchiveScope, writtenUnder: String?) -> String? {
        guard case .object(let fields) = data, case .string(let path)? = fields["path"],
              case .string? = fields["text"]
        else { return "no file text to keep" }
        // The workspace it was read under must be the one this conversation
        // has now: a relative path means nothing against another folder, and
        // asking the deny list about it there could answer "fine" for a file
        // that was never in this workspace.
        guard let workspace = scope.workspaceDirectory, let writtenUnder,
              Self.sameFolder(workspace, writtenUnder)
        else { return "read under a different workspace" }
        let denied = ReadScope.DenyList(
            workspaceDirectory: scope.workspaceDirectory, privateFolders: scope.privateFolders, home: scope.home)
        return denied.covers(path) ? "under a private folder" : nil
    }

    private static func sameFolder(_ left: String, _ right: String) -> Bool {
        URL(fileURLWithPath: left).standardizedFileURL.path == URL(fileURLWithPath: right).standardizedFileURL.path
    }
}

/// One conversation's archived panels, most recently archived first.
public struct CanvasArchiveRecord: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    /// The workspace the panels' `code` data was read under (a `show_file`
    /// path is relative to it). Written from the scope at save time.
    public var workspaceDirectory: String?
    public var panels: [ArchivedCanvasPanel]

    public init(workspaceDirectory: String?, panels: [ArchivedCanvasPanel]) {
        version = Self.currentVersion
        self.workspaceDirectory = workspaceDirectory
        self.panels = panels
    }

    /// An entry that does not decode is dropped alone, so one bad panel (or
    /// one a later build wrote with a field this one lacks) costs one panel.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        workspaceDirectory = try container.decodeIfPresent(String.self, forKey: .workspaceDirectory)
        panels = try container.decodeIfPresent([Lossy].self, forKey: .panels)?.compactMap(\.panel) ?? []
    }

    private enum Keys: String, CodingKey { case version, workspaceDirectory, panels }

    private struct Lossy: Decodable {
        let panel: ArchivedCanvasPanel?
        init(from decoder: any Decoder) throws {
            panel = try? ArchivedCanvasPanel(from: decoder)
        }
    }

    /// The panels this conversation may have back, and how many were dropped.
    /// Keeps the first of a repeated id, then the newest within
    /// `CanvasArchiveLimits`, skipping (not stopping at) one too large to fit.
    public func sanitized(scope: CanvasArchiveScope) -> (panels: [ArchivedCanvasPanel], dropped: Int) {
        var kept: [ArchivedCanvasPanel] = []
        var seen = Set<String>()
        var bytes = 0
        for panel in panels {
            guard seen.insert(panel.id).inserted,
                  panel.persistenceProblem(scope: scope, writtenUnder: workspaceDirectory) == nil,
                  kept.count < CanvasArchiveLimits.maxPanels,
                  let size = try? panel.data.encodedByteCount(),
                  bytes + size <= CanvasArchiveLimits.maxDataBytes
            else { continue }
            bytes += size
            kept.append(panel)
        }
        return (kept, panels.count - kept.count)
    }
}

/// Loads and saves each conversation's archive under one directory:
/// `<conversation id>.json`, written atomically by `JSONFileStore` (the same
/// temp-file-and-rename every store here uses, so a crash or a quit mid-write
/// never leaves half an archive).
///
/// No debounce: archiving is a deliberate gesture, a write is the whole file
/// once, and a quit must find nothing still pending.
@MainActor
public final class CanvasArchiveStore {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public func file(for conversation: UUID) -> URL {
        directory.appendingPathComponent("\(conversation.uuidString).json")
    }

    /// The panels kept for `conversation` that `scope` still allows, and how
    /// many the file held beyond them. A missing or corrupt file is no panels
    /// (a corrupt one says so on stdout, as `ChatStore` does).
    public func load(
        for conversation: UUID, scope: CanvasArchiveScope
    ) -> (panels: [ArchivedCanvasPanel], dropped: Int) {
        let store = JSONFileStore<CanvasArchiveRecord>(fileURL: file(for: conversation), label: "CanvasArchiveStore")
        guard let record = store.load() else {
            if let diagnostic = store.lastLoadDiagnostic, diagnostic.isFault { print(diagnostic.message) }
            return ([], 0)
        }
        return record.sanitized(scope: scope)
    }

    public func save(_ record: CanvasArchiveRecord, for conversation: UUID) {
        JSONFileStore<CanvasArchiveRecord>(fileURL: file(for: conversation), label: "CanvasArchiveStore")
            .saveNow(record)
    }

    /// Removes `conversation`'s archive: the conversation was deleted, or its
    /// last archived panel was. Nothing there is not an error.
    public func delete(for conversation: UUID) {
        try? FileManager.default.removeItem(at: file(for: conversation))
    }
}
