import Foundation
import NatterPersistence
import Testing

/// A record with one of each thing the three real files carry: a date (so the
/// ISO-8601 strategy shows), an optional that is nil (so the "absent, not null"
/// rule shows), nested values and an out-of-alphabetical-order declaration (so
/// `.sortedKeys` shows).
struct Fixture: Codable, Sendable, Equatable {
    var zebra: String
    var createdAt: Date
    var alpha: Int
    var missing: String?
    var nested: [String: [Int]]
}

private func makeFixture() -> Fixture {
    Fixture(
        zebra: "last alphabetically, first in the declaration",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        alpha: 7,
        missing: nil,
        nested: ["b": [2, 3], "a": [1]])
}

/// A fresh directory per test, removed afterwards. Never `~/Library`: the whole
/// point of `JSONFileStore` taking an explicit `URL` is that no test has to go
/// near the owner's own files, and no test has to `setenv`.
private func withTemporaryDirectory<T>(_ body: (URL) throws -> T) throws -> T {
    let directory = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("JSONFileStoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    return try body(directory)
}

@MainActor
struct JSONFileStoreLoadToleranceTests {
    @Test("a missing file loads as nil, and says so without calling it a fault")
    func missingFile() throws {
        try withTemporaryDirectory { directory in
            let store = JSONFileStore<Fixture>(
                fileURL: directory.appendingPathComponent("nothing-here.json"),
                label: "TestStore")
            #expect(store.load() == nil)
            let diagnostic = try #require(store.lastLoadDiagnostic)
            #expect(diagnostic.isFault == false)
            if case .missing = diagnostic {} else {
                Issue.record("expected .missing, got \(diagnostic)")
            }
        }
    }

    @Test("a corrupt file loads as nil with a fault diagnostic naming the store")
    func corruptFile() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("corrupt.json")
            try Data("{ this is not json".utf8).write(to: url)
            let store = JSONFileStore<Fixture>(fileURL: url, label: "TestStore")
            #expect(store.load() == nil)
            let diagnostic = try #require(store.lastLoadDiagnostic)
            #expect(diagnostic.isFault)
            #expect(diagnostic.message.contains("TestStore"))
            #expect(diagnostic.message.contains("corrupt.json"))
            if case .undecodable = diagnostic {} else {
                Issue.record("expected .undecodable, got \(diagnostic)")
            }
        }
    }

    @Test("valid JSON of the wrong shape is undecodable, not a crash")
    func wrongShape() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("wrong.json")
            try Data(#"{"alpha":"seven"}"#.utf8).write(to: url)
            let store = JSONFileStore<Fixture>(fileURL: url, label: "TestStore")
            #expect(store.load() == nil)
            #expect(store.lastLoadDiagnostic?.isFault == true)
        }
    }

    @Test("a successful load clears the diagnostic a previous failure left")
    func successClearsDiagnostic() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("state.json")
            let store = JSONFileStore<Fixture>(fileURL: url, label: "TestStore")
            #expect(store.load() == nil)
            #expect(store.lastLoadDiagnostic != nil)
            store.saveNow(makeFixture())
            #expect(store.load() == makeFixture())
            #expect(store.lastLoadDiagnostic == nil)
        }
    }
}

@MainActor
struct JSONFileStoreDebounceTests {
    @Test("N scheduled saves inside one window cost ONE write, of the last value")
    func coalesces() async throws {
        try await withTemporaryDirectoryAsync { directory in
            let url = directory.appendingPathComponent("state.json")
            let store = JSONFileStore<Int>(
                fileURL: url, label: "TestStore", debounceNanoseconds: 40_000_000)
            for value in 1...8 { store.scheduleSave(value) }
            // Nothing has touched the disk yet — which is the property the
            // debounce exists for (a streaming reply schedules a save per delta).
            #expect(store.writesPerformed == 0)
            #expect(store.hasPendingSave)
            #expect(FileManager.default.fileExists(atPath: url.path) == false)
            try await Task.sleep(nanoseconds: 300_000_000)
            #expect(store.writesPerformed == 1)
            #expect(store.load() == 8)
        }
    }

    @Test("saveNow cancels a pending debounced write rather than writing twice")
    func saveNowSupersedes() async throws {
        try await withTemporaryDirectoryAsync { directory in
            let url = directory.appendingPathComponent("state.json")
            let store = JSONFileStore<Int>(
                fileURL: url, label: "TestStore", debounceNanoseconds: 40_000_000)
            store.scheduleSave(1)
            store.saveNow(2)
            #expect(store.hasPendingSave == false)
            try await Task.sleep(nanoseconds: 300_000_000)
            #expect(store.writesPerformed == 1)
            #expect(store.load() == 2)
        }
    }

    @Test("cancelPendingSave drops the write entirely")
    func cancel() async throws {
        try await withTemporaryDirectoryAsync { directory in
            let url = directory.appendingPathComponent("state.json")
            let store = JSONFileStore<Int>(
                fileURL: url, label: "TestStore", debounceNanoseconds: 40_000_000)
            store.scheduleSave(1)
            store.cancelPendingSave()
            try await Task.sleep(nanoseconds: 300_000_000)
            #expect(store.writesPerformed == 0)
            #expect(FileManager.default.fileExists(atPath: url.path) == false)
        }
    }
}

@MainActor
struct JSONFileStoreAtomicWriteTests {
    @Test("the write creates its directory and leaves exactly one file behind")
    func createsDirectoryAndNoTempFile() throws {
        try withTemporaryDirectory { root in
            // Two levels that do not exist yet: a first launch has neither.
            let url = root
                .appendingPathComponent("SpeechChat", isDirectory: true)
                .appendingPathComponent("state.json")
            let store = JSONFileStore<Fixture>(fileURL: url, label: "TestStore")
            store.saveNow(makeFixture())
            let contents = try FileManager.default.contentsOfDirectory(
                atPath: url.deletingLastPathComponent().path)
            #expect(contents == ["state.json"])
        }
    }

    @Test("overwriting an existing file leaves it wholly decodable, never half-written")
    func overwriteLeavesNoPartialFile() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("state.json")
            let store = JSONFileStore<Fixture>(fileURL: url, label: "TestStore")
            var big = makeFixture()
            big.zebra = String(repeating: "x", count: 200_000)
            store.saveNow(big)
            var bigger = big
            bigger.zebra = String(repeating: "y", count: 400_000)
            store.saveNow(bigger)
            #expect(store.load() == bigger)
            let contents = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(contents == ["state.json"])
        }
    }
}

@MainActor
struct JSONFileStoreEncoderGoldenTests {
    /// The byte-level golden plan §3 7.4 asks for. `conversations.json`,
    /// `preferences.json` and `tool-permissions.json` on the owner's machine are
    /// already in exactly this shape — two-space pretty printing, keys sorted,
    /// dates as ISO-8601 strings with a `Z`, nil optionals ABSENT rather than
    /// null, forward slashes escaped — and a change to `makeEncoder()` rewrites
    /// all three on the next save. So the settings are pinned as bytes, not as a
    /// list of flags: a flag list re-states the code, while bytes state the
    /// consequence.
    @Test("the pinned encoder settings produce exactly these bytes")
    func encoderGolden() throws {
        let data = try JSONFileStore<Fixture>.makeEncoder().encode(makeFixture())
        let expected = """
            {
              "alpha" : 7,
              "createdAt" : "2023-11-14T22:13:20Z",
              "nested" : {
                "a" : [
                  1
                ],
                "b" : [
                  2,
                  3
                ]
              },
              "zebra" : "last alphabetically, first in the declaration"
            }
            """
        #expect(String(decoding: data, as: UTF8.self) == expected)
    }

    @Test("the decoder reads back what the encoder wrote, dates included")
    func codecRoundTrips() throws {
        let data = try JSONFileStore<Fixture>.makeEncoder().encode(makeFixture())
        let back = try JSONFileStore<Fixture>.makeDecoder().decode(Fixture.self, from: data)
        #expect(back == makeFixture())
        #expect(back.createdAt == Date(timeIntervalSince1970: 1_700_000_000))
    }
}

/// The async twin of `withTemporaryDirectory`, for the debounce tests (which
/// have to outlive a `Task.sleep`). `@MainActor` because the store it builds is,
/// and because an unisolated async closure would have to be `Sendable` — which a
/// closure capturing a `@MainActor` store cannot be.
@MainActor
private func withTemporaryDirectoryAsync<T>(
    _ body: (URL) async throws -> T
) async throws -> T {
    let directory = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("JSONFileStoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    return try await body(directory)
}
