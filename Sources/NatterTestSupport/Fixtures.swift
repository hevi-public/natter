import Foundation

/// Loads files from a test target's `Fixtures/` resource directory.
///
/// Fixtures live with the target that reads them (`Tests/<Target>/Fixtures`,
/// declared with `resources: [.copy("Fixtures")]`), so every call takes the
/// caller's `Bundle.module`: a resource accessor is generated per target and
/// this library has no fixtures of its own. See `Tests/Fixtures/README.md`.
public enum Fixtures {
    public struct Missing: Error, CustomStringConvertible {
        public let name: String
        public let bundle: String
        public var description: String { "fixture \(name) not found in \(bundle)" }
    }

    /// `name` is a path relative to the `Fixtures/` directory, e.g.
    /// `"narration-cases.json"` or `"stream-json/system-init.json"`.
    public static func url(_ name: String, in bundle: Bundle) throws -> URL {
        guard let root = bundle.resourceURL else {
            throw Missing(name: name, bundle: bundle.bundlePath)
        }
        let url = root.appendingPathComponent("Fixtures").appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw Missing(name: name, bundle: bundle.bundlePath)
        }
        return url
    }

    public static func data(_ name: String, in bundle: Bundle) throws -> Data {
        try Data(contentsOf: url(name, in: bundle))
    }

    public static func string(_ name: String, in bundle: Bundle) throws -> String {
        guard let text = String(data: try data(name, in: bundle), encoding: .utf8) else {
            throw Missing(name: name + " (not UTF-8)", bundle: bundle.bundlePath)
        }
        return text
    }

    /// The file parsed with `JSONSerialization`, for fixtures whose shape is
    /// heterogeneous (a tool's raw input object) and not worth a Codable type.
    public static func json(_ name: String, in bundle: Bundle) throws -> Any {
        try JSONSerialization.jsonObject(with: data(name, in: bundle))
    }

    public static func decode<T: Decodable>(_ type: T.Type, from name: String, in bundle: Bundle) throws -> T {
        try JSONDecoder().decode(type, from: data(name, in: bundle))
    }
}
