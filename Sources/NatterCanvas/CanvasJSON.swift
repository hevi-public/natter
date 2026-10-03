import Foundation

/// A JSON value: the only thing natter hands a page, and the only thing it
/// reads back (ADR 0019 item 2(h)). Typing the bridge this way means a caller
/// cannot pass anything `callAsyncJavaScript` would have to guess at.
///
/// Numbers are `Double`, as in JavaScript: an integer above 2^53 loses
/// precision on the way through (spike check 4, 2026-09-29), so send one as
/// a string.
public enum CanvasJSON: Sendable, Equatable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([CanvasJSON])
    case object([String: CanvasJSON])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([CanvasJSON].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: CanvasJSON].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    /// The Foundation form `callAsyncJavaScript` takes as an argument.
    var foundationValue: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let value): return NSNumber(value: value)
        case .number(let value): return NSNumber(value: value)
        case .string(let value): return value
        case .array(let value): return value.map(\.foundationValue)
        case .object(let value): return value.mapValues(\.foundationValue)
        }
    }

    /// A value `callAsyncJavaScript` returned, or nil for anything that is
    /// not JSON (a JS `undefined` arrives as nil and becomes `.null`).
    init?(foundation value: Any?) {
        guard let value, !(value is NSNull) else { self = .null; return }
        if let string = value as? String {
            self = .string(string)
        } else if let number = value as? NSNumber {
            let isBool = CFGetTypeID(number) == CFBooleanGetTypeID()
            self = isBool ? .bool(number.boolValue) : .number(number.doubleValue)
        } else if let array = value as? [Any] {
            let items = array.compactMap { CanvasJSON(foundation: $0) }
            guard items.count == array.count else { return nil }
            self = .array(items)
        } else if let object = value as? [String: Any] {
            let pairs = object.compactMapValues { CanvasJSON(foundation: $0) }
            guard pairs.count == object.count else { return nil }
            self = .object(pairs)
        } else {
            return nil
        }
    }

    /// Size of the encoded form, the unit a template's data limit counts in.
    /// Throws for a value JSON cannot hold (a non-finite number).
    public func encodedByteCount() throws -> Int {
        try JSONEncoder().encode(self).count
    }
}
