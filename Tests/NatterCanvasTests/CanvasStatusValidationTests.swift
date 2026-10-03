import Foundation
import NatterCanvas
import NatterProtocol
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

/// The registry is the extension point later template issues add ONE entry to.
struct CanvasTemplateRegistryTests {
    /// natter#206 phase B: "one enum case + one registry entry", made mechanical.
    @Test("every template name has exactly one entry, and the self-test page is never one")
    func builtInMatchesTheNames() {
        let builtIn = CanvasTemplateRegistry.builtIn
        for name in CanvasTemplateName.allCases {
            #expect(builtIn[name]?.id == name.rawValue, "\(name)")
        }
        #expect(builtIn.templates.map(\.id) == CanvasTemplateName.allCases.map(\.rawValue).sorted())
        #expect(builtIn["selftest"] == nil)
    }

    /// natter#214: only the templates the agent may choose are bound to the
    /// show tool's cap; `diff` is natter's own and has its own.
    @Test("a template the agent may choose accepts exactly what the show tool accepts")
    func limitsAgree() throws {
        for name in CanvasTemplateName.agentSelectable {
            let template = try #require(CanvasTemplateRegistry.builtIn[name])
            #expect(template.maxDataBytes == DisplayLimits.maxShowDataBytes, "\(template.id)")
        }
        #expect(CanvasTemplateRegistry.builtIn[.diff]?.maxDataBytes == CanvasTemplateRegistry.diffMaxDataBytes)
        // natter#205: the code template takes natter's own read of a file, up to 256 KiB.
        #expect(CanvasTemplateRegistry.builtIn[.code]?.maxDataBytes == CanvasTemplateRegistry.codeMaxDataBytes)
        #expect(CanvasTemplateRegistry.codeMaxDataBytes >= 6 * 256 * 1024, "room for 256 KiB escaped as \\u00XX")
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
