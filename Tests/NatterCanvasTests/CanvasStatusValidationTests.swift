import Foundation
import NatterCanvas
import Testing

/// Swift's own validation of what the relay posts (ADR 0019 item 2(h)): the
/// second check, behind the relay's, so a relay bug alone admits nothing.
struct CanvasStatusValidationTests {
    @Test("the three status kinds, with and without a message, are accepted")
    func wellFormedIsAccepted() throws {
        #expect(try CanvasStatusBridge.validate(["type": "ready"]).get() == CanvasStatus(kind: .ready))
        #expect(try CanvasStatusBridge.validate(["type": "rendered"]).get() == CanvasStatus(kind: .rendered))
        #expect(
            try CanvasStatusBridge.validate(["type": "error", "message": "bad data"]).get()
                == CanvasStatus(kind: .error, message: "bad data"))
    }

    @Test("anything else is dropped with a reason", .tags(.security))
    func malformedIsDropped() {
        let cases: [(Any, CanvasStatusDrop)] = [
            ("ready", .notAnObject),
            (["ready"], .notAnObject),
            (["type": "ready", "command": "approve"], .unexpectedKey),
            (["type": 1], .typeNotAString),
            ([String: Any](), .typeNotAString),
            (["type": "approve"], .unknownType),
            (["type": "READY"], .unknownType),
            (["type": "error", "message": 5], .messageNotAString),
            (["type": "error", "message": String(repeating: "x", count: 513)], .messageTooLong),
        ]
        for (body, reason) in cases {
            #expect(throws: reason) { try CanvasStatusBridge.validate(body).get() }
        }
    }

    @Test("a message exactly at the cap is accepted")
    func messageAtCap() throws {
        let message = String(repeating: "x", count: CanvasStatusBridge.maxMessageLength)
        #expect(try CanvasStatusBridge.validate(["type": "error", "message": message]).get().message == message)
    }
}

/// `CanvasJSON`: the only argument type the natter → page bridge takes.
struct CanvasJSONTests {
    @Test("Codable round trip keeps bools, numbers and nesting apart")
    func codableRoundTrip() throws {
        let value = CanvasJSON.object([
            "b": .bool(true), "n": .number(1), "s": .string("1"), "z": .null,
            "a": .array([.bool(false), .number(0), .object([:])]),
        ])
        let decoded = try JSONDecoder().decode(CanvasJSON.self, from: JSONEncoder().encode(value))
        #expect(decoded == value)
    }

    @Test("a non-finite number has no encoded size, so no template accepts it")
    func nonFiniteIsRefused() {
        #expect(throws: (any Error).self) { try CanvasJSON.number(.nan).encodedByteCount() }
        #expect(throws: (any Error).self) { try CanvasJSON.array([.number(.infinity)]).encodedByteCount() }
    }
}

/// The registry is the extension point later template issues add ONE entry to.
struct CanvasTemplateRegistryTests {
    @Test("phase A registers no agent-selectable template, and never the self-test page")
    func builtInIsEmptyAndPrivate() {
        #expect(CanvasTemplateRegistry.builtIn.templates.isEmpty)
        #expect(CanvasTemplateRegistry.builtIn["selftest"] == nil)
    }

    @Test("a registry finds its templates by id")
    func lookup() {
        let markdown = CanvasTemplate(id: "markdown", entryDocument: "templates/markdown/index.html", maxDataBytes: 10)
        let registry = CanvasTemplateRegistry([markdown, .selftest])
        #expect(registry["markdown"] == markdown)
        #expect(registry["diff"] == nil)
        #expect(registry.templates.map(\.id) == ["markdown", "selftest"])
    }

    @Test("every template's entry document exists in the bundled kit")
    @MainActor
    func entryDocumentsExist() {
        let resolver = KitPathResolver(root: DisplayKit.bundled().root)
        for template in CanvasTemplateRegistry.builtIn.templates + [.selftest] {
            #expect(resolver.resolve(encodedPath: template.entryDocument) != nil, "\(template.id)")
        }
    }
}
