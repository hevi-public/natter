import Foundation
import NatterCanvas
import Testing

/// ADR 0019 item 2(b): the scheme handler serves the kit and natter's own
/// documents and nothing else; (c): every response carries the CSP.
@MainActor
struct KitPathConfinementTests {
    /// A scratch kit: `root/a.js`, `root/sub/b.css`, a file beside the root
    /// (`secret.txt`), and a symlink inside the root that points at it.
    final class ScratchKit {
        let base: URL
        let root: URL

        init() throws {
            base = FileManager.default.temporaryDirectory
                .appendingPathComponent("natter-canvas-kit-\(UUID().uuidString)", isDirectory: true)
            root = base.appendingPathComponent("kit", isDirectory: true)
            let fm = FileManager.default
            try fm.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
            try Data("a".utf8).write(to: root.appendingPathComponent("a.js"))
            try Data("b".utf8).write(to: root.appendingPathComponent("sub/b.css"))
            try Data("secret".utf8).write(to: base.appendingPathComponent("secret.txt"))
            try fm.createSymbolicLink(
                at: root.appendingPathComponent("escape.txt"), withDestinationURL: base.appendingPathComponent("secret.txt"))
            try fm.createSymbolicLink(at: root.appendingPathComponent("up"), withDestinationURL: base)
        }

        deinit { try? FileManager.default.removeItem(at: base) }
    }

    @Test("plain kit paths resolve inside the root")
    func plainPathsResolve() throws {
        let kit = try ScratchKit()
        let resolver = KitPathResolver(root: kit.root)
        #expect(resolver.resolve(encodedPath: "a.js")?.lastPathComponent == "a.js")
        #expect(resolver.resolve(encodedPath: "sub/b.css")?.lastPathComponent == "b.css")
        #expect(resolver.resolve(encodedPath: "s%75b/b.css")?.lastPathComponent == "b.css")
    }

    @Test(
        "traversal, encoded traversal, absolute paths and odd components are refused",
        .tags(.security),
        arguments: [
            "../secret.txt", "sub/../../secret.txt", "%2e%2e/secret.txt", "%2E%2E/secret.txt", ".%2e/secret.txt",
            "sub%2F..%2F..%2Fsecret.txt", "/etc/passwd", "//etc/passwd", "%2Fetc%2Fpasswd", "..%5Csecret.txt",
            "a.js%00.png", "./a.js", "sub//b.css", "", "sub", "missing.js",
        ])
    func traversalIsRefused(path: String) throws {
        let kit = try ScratchKit()
        #expect(KitPathResolver(root: kit.root).resolve(encodedPath: path) == nil)
    }

    @Test("a symlink out of the kit root is refused", .tags(.security), arguments: ["escape.txt", "up/secret.txt"])
    func symlinkEscapeIsRefused(path: String) throws {
        let kit = try ScratchKit()
        #expect(KitPathResolver(root: kit.root).resolve(encodedPath: path) == nil)
    }

    @Test("every response, a 404 included, carries the CSP header exactly", .tags(.security))
    func everyResponseCarriesCSP() throws {
        let kit = try ScratchKit()
        let handler = CanvasSchemeHandler(kit: DisplayKit(root: kit.root))
        try handler.setDocument("<p>doc</p>", named: "doc.html")
        let csp = "default-src 'none'; script-src natter-canvas:; style-src natter-canvas: 'unsafe-inline'; "
            + "img-src natter-canvas: data:; font-src natter-canvas:"
        let cases: [(String, Int)] = [
            ("natter-canvas://app/kit/a.js", 200),
            ("natter-canvas://app/panel/doc.html", 200),
            ("natter-canvas://app/kit/../secret.txt", 404),
            ("natter-canvas://app/kit/%2e%2e/secret.txt", 404),
            ("natter-canvas://app/kit/escape.txt", 404),
            ("natter-canvas://app/panel/missing.html", 404),
            ("natter-canvas://app/secret.txt", 404),
            ("natter-canvas://evil/kit/a.js", 404),
            ("https://app/kit/a.js", 404),
        ]
        for (string, status) in cases {
            let response = handler.response(for: try #require(URL(string: string)))
            #expect(response.statusCode == status, "\(string)")
            #expect(response.headers["Content-Security-Policy"] == csp, "\(string)")
        }
    }

    @Test("a kit file and a panel document come back with their bytes and type")
    func servedBodies() throws {
        let kit = try ScratchKit()
        let handler = CanvasSchemeHandler(kit: DisplayKit(root: kit.root))
        try handler.setDocument("<p>doc</p>", named: "doc.html")
        let script = handler.response(for: try #require(URL(string: "natter-canvas://app/kit/a.js")))
        #expect(script.body == Data("a".utf8))
        #expect(script.headers["Content-Type"] == "text/javascript; charset=utf-8")
        let doc = handler.response(for: try #require(URL(string: "natter-canvas://app/panel/doc.html")))
        #expect(doc.body == Data("<p>doc</p>".utf8))
        #expect(doc.headers["Content-Type"] == "text/html; charset=utf-8")
    }

    @Test("panel document names cannot spell a path", .tags(.security),
          arguments: ["../x.html", "a/b.html", ".hidden", "", "a%2Fb", "x y.html", "é.html"])
    func documentNamesAreConfined(name: String) throws {
        let handler = CanvasSchemeHandler(kit: DisplayKit(root: FileManager.default.temporaryDirectory))
        #expect(throws: CanvasError.invalidDocumentName) { try handler.setDocument("x", named: name) }
        #expect(CanvasPolicy.panelURL(name) == nil)
    }
}
