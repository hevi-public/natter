import CryptoKit
import Foundation
import NatterCanvas
import Testing

/// ADR 0019 item 4: every vendored file has a pinned SHA-256 that a test
/// verifies. Reads the kit that ships with this build (`DisplayKit.bundled()`),
/// not the source tree, so a stale or altered copy is what fails.
@MainActor
struct VendorChecksumTests {
    static var vendor: URL { DisplayKit.bundled().root.appendingPathComponent("vendor", isDirectory: true) }

    /// Every regular file under `vendor/`, relative to it, except the two
    /// files that describe the others.
    static func vendoredFiles() throws -> [String] {
        let root = vendor.resolvingSymlinksInPath()
        let walker = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
        var paths: [String] = []
        for case let url as URL in walker where try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            let relative = String(url.resolvingSymlinksInPath().path.dropFirst(root.path.count + 1))
            if relative != "VENDOR.md" && relative != "checksums.json" { paths.append(relative) }
        }
        return paths.sorted()
    }

    @Test("every vendored file matches checksums.json, and no file is unlisted", .tags(.security))
    func checksumsMatch() throws {
        let listed = try JSONDecoder().decode(
            [String: String].self, from: Data(contentsOf: Self.vendor.appendingPathComponent("checksums.json")))
        let present = try Self.vendoredFiles()
        #expect(present == listed.keys.sorted(), "files under vendor/ and checksums.json disagree")
        for path in present {
            let data = try Data(contentsOf: Self.vendor.appendingPathComponent(path))
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            #expect(digest == listed[path], "\(path)")
        }
    }

    @Test("each library ships with its licence")
    func licencesPresent() throws {
        let present = Set(try Self.vendoredFiles())
        for library in ["markdown-it", "highlight.js", "d3"] {
            #expect(present.contains("\(library)/LICENSE"), "\(library)")
        }
    }
}
