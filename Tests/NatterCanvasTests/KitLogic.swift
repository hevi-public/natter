import Foundation
import JavaScriptCore
import NatterCanvas
import NatterProtocol
import Testing

/// The kit's DOM-free template logic (`canvas-logic.js` and each template's
/// `*-logic.js`, natter#215) loaded into a bare JavaScriptCore context: no
/// DOM, no window, no timers, which is exactly what those files promise not
/// to need. It is the same engine WebKit runs, so what passes here runs in
/// the page. Data goes in and out as JSON, never as script assembled from
/// strings.
final class KitLogic {
    struct ScriptError: Error, CustomStringConvertible {
        let description: String
    }

    private let context = JSContext()!
    private var lastException: String?

    /// Loads `files`, paths under the kit root, in order.
    init(_ files: String...) throws {
        context.exceptionHandler = { [unowned self] _, exception in lastException = exception?.toString() }
        let root = DisplayKit.bundled().root
        for file in files {
            let url = root.appendingPathComponent(file)
            context.evaluateScript(try String(contentsOf: url, encoding: .utf8), withSourceURL: url)
            if let message = lastException { throw ScriptError(description: "\(file): \(message)") }
        }
    }

    /// `function(...arguments)` with JSON in and JSON out; `undefined` comes back as null.
    func call(_ function: String, _ arguments: JSONValue...) throws -> JSONValue {
        context.setObject(String(decoding: try JSONEncoder().encode(arguments), as: UTF8.self),
                          forKeyedSubscript: "__arguments" as NSString)
        lastException = nil
        let result = context.evaluateScript("JSON.stringify(\(function)(...JSON.parse(__arguments)))")
        if let message = lastException { throw ScriptError(description: "\(function): \(message)") }
        guard let result, !result.isUndefined, let text = result.toString() else { return .null }
        return try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    /// Evaluates one expression that yields JSON text, for a check the
    /// function-call form does not fit (a global's value, say).
    func evaluate(_ expression: String) throws -> JSONValue {
        lastException = nil
        let result = context.evaluateScript("JSON.stringify(\(expression))")
        if let message = lastException { throw ScriptError(description: "\(expression): \(message)") }
        guard let result, !result.isUndefined, let text = result.toString() else { return .null }
        return try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }
}

/// Literals for test data: `layout["layers"] == 3` reads better than `== .number(3)`.
/// Test-only: NatterProtocol does not declare these.
extension JSONValue: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
}

extension JSONValue: ExpressibleByFloatLiteral {
    public init(floatLiteral value: Double) { self = .number(value) }
}

extension JSONValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
}

extension JSONValue: ExpressibleByBooleanLiteral {
    public init(booleanLiteral value: Bool) { self = .bool(value) }
}

extension JSONValue {
    /// A value from JSON text: test data reads better as JSON than as enum cases.
    static func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let fields) = self { return fields[key] }
        return nil
    }

    subscript(index: Int) -> JSONValue? {
        if case .array(let items) = self, items.indices.contains(index) { return items[index] }
        return nil
    }

    var array: [JSONValue]? {
        if case .array(let items) = self { return items }
        return nil
    }

    var double: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var bool: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }
}

/// A small seeded generator, so a test that builds random data builds the same data every run.
struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
    }

    /// An integer in `0..<bound`.
    mutating func next(below bound: Int) -> Int {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Int(state % UInt64(bound))
    }
}
