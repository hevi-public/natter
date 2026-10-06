import Foundation
import NatterPersistence
import NatterProtocol
import Testing

// natter#233 (ADR 0019 item 5, amended 2026-10-06): the Display window's
// archived panels on disk, one file per conversation.

private func withTemporaryDirectory<T>(_ body: (URL) throws -> T) throws -> T {
    let directory = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("CanvasArchiveTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    return try body(directory)
}

private let scope = CanvasArchiveScope(
    workspaceDirectory: "/tmp/natter-ws", privateFolders: ["/tmp/natter-ws/secrets"], home: "/tmp/natter-home")

private func markdown(_ id: String, _ text: String = "hello", title: String = "Notes") -> ArchivedCanvasPanel {
    ArchivedCanvasPanel(
        id: PanelID(rawValue: id), template: .markdown, title: title,
        shownAt: Date(timeIntervalSince1970: 1_700_000_000),
        data: .object(["markdown": .string(text)]))
}

private func code(_ id: String, path: String, text: String = "let a = 1\n") -> ArchivedCanvasPanel {
    ArchivedCanvasPanel(
        id: PanelID(rawValue: id), template: .code, title: (path as NSString).lastPathComponent,
        shownAt: Date(timeIntervalSince1970: 1_700_000_000),
        data: .object(["path": .string(path), "text": .string(text)]))
}

private func record(_ panels: [ArchivedCanvasPanel], workspace: String? = scope.workspaceDirectory) -> CanvasArchiveRecord {
    CanvasArchiveRecord(workspaceDirectory: workspace, panels: panels)
}

@MainActor
struct CanvasArchiveStoreRoundTripTests {
    @Test("a saved archive loads back with every field and the order it was saved in")
    func roundTrip() throws {
        try withTemporaryDirectory { directory in
            let store = CanvasArchiveStore(directory: directory)
            let conversation = UUID()
            var first = markdown("first", title: "First")
            first.step = .object(["node": .string("a")])
            let saved = record([first, markdown("second", "# two", title: "Second")])

            store.save(saved, for: conversation)
            let loaded = store.load(for: conversation, scope: scope)

            #expect(loaded.panels == saved.panels)
            #expect(loaded.dropped == 0)
        }
    }

    @Test("each conversation has its own file, named by its id, and one never shows another's panels")
    func perConversation() throws {
        try withTemporaryDirectory { directory in
            let store = CanvasArchiveStore(directory: directory)
            let (one, two) = (UUID(), UUID())
            store.save(record([markdown("a")]), for: one)
            store.save(record([markdown("b")]), for: two)

            #expect(store.load(for: one, scope: scope).panels.map(\.id) == ["a"])
            #expect(store.load(for: two, scope: scope).panels.map(\.id) == ["b"])
            #expect(store.load(for: UUID(), scope: scope).panels.isEmpty)
            #expect(store.file(for: one).lastPathComponent == "\(one.uuidString).json")
        }
    }

    @Test("deleting a conversation's archive removes its file and no other, and deleting nothing is fine")
    func deleteRemovesTheFile() throws {
        try withTemporaryDirectory { directory in
            let store = CanvasArchiveStore(directory: directory)
            let (one, two) = (UUID(), UUID())
            store.save(record([markdown("a")]), for: one)
            store.save(record([markdown("b")]), for: two)

            store.delete(for: one)
            store.delete(for: UUID())

            #expect(!FileManager.default.fileExists(atPath: store.file(for: one).path))
            #expect(FileManager.default.fileExists(atPath: store.file(for: two).path))
        }
    }

    @Test("a missing file and a corrupt one both load as no panels")
    func missingAndCorrupt() throws {
        try withTemporaryDirectory { directory in
            let store = CanvasArchiveStore(directory: directory)
            let conversation = UUID()
            #expect(store.load(for: conversation, scope: scope).panels.isEmpty)

            try Data("{ this is not json".utf8).write(to: store.file(for: conversation))
            let loaded = store.load(for: conversation, scope: scope)
            #expect(loaded.panels.isEmpty)
            #expect(loaded.dropped == 0)
        }
    }

    @Test("an entry that does not decode costs that panel alone")
    func oneBadEntry() throws {
        try withTemporaryDirectory { directory in
            let store = CanvasArchiveStore(directory: directory)
            let conversation = UUID()
            let good = markdown("good")
            let encoded = try String(decoding: JSONFileStore<CanvasArchiveRecord>.makeEncoder().encode(good), as: UTF8.self)
            // The second entry has no `data`; the first and third are intact.
            let file = #"{"version":1,"workspaceDirectory":null,"panels":[\#(encoded),{"id":"bad","template":"markdown"},\#(encoded.replacingOccurrences(of: "\"good\"", with: "\"also\""))]}"#
            try Data(file.utf8).write(to: store.file(for: conversation))

            let loaded = store.load(for: conversation, scope: scope)

            #expect(loaded.panels.map(\.id) == ["good", "also"])
        }
    }
}

/// What a file may bring back. A file is input: an older build's, a hand
/// edit, or a leftover must not show what a live `show` could not have.
struct CanvasArchiveKeptPanelsTests {
    private func kept(_ panels: [ArchivedCanvasPanel], workspace: String? = scope.workspaceDirectory) -> [String] {
        record(panels, workspace: workspace).sanitized(scope: scope).panels.map(\.id)
    }

    @Test("a panel on the diff template is never brought back: that template is natter's own reading of git, not the agent's")
    func diffIsNeverKept() {
        var diff = markdown("d")
        diff.template = "diff"
        #expect(kept([diff, markdown("m")]) == ["m"])
    }

    @Test("a template this build does not have, and a panel name that is not a canvas panel's, lose only that panel")
    func unknownTemplateAndBadName() {
        var unknown = markdown("u")
        unknown.template = "hologram"
        var changes = markdown("changes")
        changes.id = "changes"
        var traversal = markdown("t")
        traversal.id = "../etc"
        #expect(kept([unknown, changes, traversal, markdown("ok")]) == ["ok"])
    }

    @Test("a title that is empty or longer than the limit is not kept")
    func titles() {
        let long = String(repeating: "x", count: DisplayLimits.maxTitleCharacters + 1)
        #expect(kept([markdown("a", title: ""), markdown("b", title: long), markdown("c", title: "fine")]) == ["c"])
    }

    @Test("data over a live show's limit, and a step over a present step's limit, are not kept")
    func overTheLimits() {
        let big = String(repeating: "x", count: DisplayLimits.maxShowDataBytes)
        var step = markdown("s")
        step.step = .string(String(repeating: "y", count: DisplayLimits.maxStepFocusBytes + 1))
        #expect(kept([markdown("big", big), step, markdown("ok")]) == ["ok"])
    }

    @Test("a repeated id keeps the first, which is the most recently archived")
    func repeatedId() throws {
        let sanitized = record([markdown("a", "newer"), markdown("a", "older")]).sanitized(scope: scope)
        #expect(sanitized.panels.count == 1)
        #expect(sanitized.panels.first?.data == .object(["markdown": .string("newer")]))
        #expect(sanitized.dropped == 1)
    }

    @Test("past the panel cap the newest are kept, and the count dropped is reported")
    func countCap() {
        let panels = (0..<(CanvasArchiveLimits.maxPanels + 3)).map { markdown("p\($0)") }
        let sanitized = record(panels).sanitized(scope: scope)
        #expect(sanitized.panels.map(\.id) == panels.prefix(CanvasArchiveLimits.maxPanels).map(\.id))
        #expect(sanitized.dropped == 3)
    }

    @Test("past the byte budget the newest are kept, and one that does not fit is skipped rather than ending the list")
    func byteCap() {
        // Just under a code panel's own 2 MiB limit: four fit in 8 MiB, five do not.
        let text = String(repeating: "x", count: 1_900_000)
        let large = (0..<5).map { code("c\($0)", path: "f\($0).swift", text: text) }
        #expect(record(large).sanitized(scope: scope).panels.map(\.id) == ["c0", "c1", "c2", "c3"])

        let sanitized = record(large + [markdown("small")]).sanitized(scope: scope)
        #expect(sanitized.panels.map(\.id) == ["c0", "c1", "c2", "c3", "small"])
        #expect(sanitized.dropped == 1)
    }

    @Test("a limits table restated here agrees on what a markdown panel and a code panel may weigh")
    func limitsTable() {
        #expect(CanvasArchiveLimits.maxDataBytes(for: .markdown) == DisplayLimits.maxShowDataBytes)
        #expect(CanvasArchiveLimits.maxDataBytes(for: .code) == 2 * 1024 * 1024)
    }
}

/// A `show_file` panel holds natter's own read of a workspace file. It comes
/// back only while that file is still readable under the conversation's own
/// rules (INV-DISPLAY-read-never-wider-than-agent).
@Suite(.tags(.security))
struct CanvasArchiveFileReadsTests {
    private func kept(_ panel: ArchivedCanvasPanel, workspace: String? = scope.workspaceDirectory,
                      under: CanvasArchiveScope = scope) -> Bool {
        !record([panel], workspace: workspace).sanitized(scope: under).panels.isEmpty
    }

    @Test("a file read under this workspace, outside every private folder, comes back with its text")
    func plainFileIsKept() {
        #expect(kept(code("a", path: "Sources/a.swift")))
    }

    @Test("a file under a folder that is private now is not brought back, though it was readable when shown")
    func nowPrivateIsDropped() {
        #expect(!kept(code("a", path: "secrets/key.txt")))
        #expect(!kept(code("a", path: "secrets")))
        #expect(kept(code("a", path: "secrets-notes.txt")), "a prefix sibling is not inside the folder")
        let wider = CanvasArchiveScope(
            workspaceDirectory: scope.workspaceDirectory, privateFolders: ["/tmp/natter-ws/Sources"], home: scope.home)
        #expect(!kept(code("a", path: "Sources/a.swift"), under: wider))
    }

    @Test("a file read under another workspace is not brought back, and neither is one when this conversation has none")
    func differentWorkspaceIsDropped() {
        #expect(!kept(code("a", path: "a.swift"), workspace: "/tmp/other-ws"))
        #expect(!kept(code("a", path: "a.swift"), workspace: nil))
        let none = CanvasArchiveScope(workspaceDirectory: nil, privateFolders: [], home: scope.home)
        #expect(!kept(code("a", path: "a.swift"), under: none))
    }

    @Test("a refused, binary or too-large read is a notice naming a path, and is not kept")
    func noticeIsNotKept() {
        var refused = code("a", path: "secrets/key")
        refused.data = .object(["path": .string("secrets/key"), "notice": .string("This file can't be shown here.")])
        #expect(!kept(refused))
        var textless = code("b", path: "ok.swift")
        textless.data = .object(["path": .string("ok.swift")])
        #expect(!kept(textless))
    }

    @Test("an absolute path into a private folder is not brought back either")
    func absolutePathIsChecked() {
        #expect(!kept(code("a", path: "/tmp/natter-ws/secrets/key")))
    }
}
