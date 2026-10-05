import Foundation

/// Where the bundled kit (`DisplayKit/`: templates and vendored libraries)
/// lives on disk. The scheme handler serves files from under `root` and
/// nothing else (ADR 0019 item 2(b)).
public struct DisplayKit: Sendable {
    public let root: URL

    /// A kit at an explicit root: tests use this for a scratch kit.
    public init(root: URL) {
        self.root = root
    }

    /// The kit that ships with this build.
    ///
    /// Inside `Natter.app` that is `Contents/Resources/DisplayKit`, which
    /// `make-app.sh` copies there. Everywhere else (`swift build`, `swift
    /// test`, the `natter` CLI) it is SwiftPM's resource bundle. The app path
    /// is checked first on purpose: SwiftPM's generated `Bundle.module` traps
    /// when its bundle is missing, and inside the .app it is (the bundle
    /// would have to sit at the .app root, which breaks the signature).
    public static func bundled() -> DisplayKit {
        if let resources = Bundle.main.resourceURL {
            let inApp = resources.appendingPathComponent("DisplayKit", isDirectory: true)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: inApp.path, isDirectory: &isDirectory), isDirectory.boolValue {
                return DisplayKit(root: inApp)
            }
        }
        let module = Bundle.module
        let root = module.url(forResource: "DisplayKit", withExtension: nil)
            ?? module.bundleURL.appendingPathComponent("DisplayKit", isDirectory: true)
        return DisplayKit(root: root)
    }
}
