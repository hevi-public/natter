import Foundation
import NatterSupport
import Testing

/// Where the Display window's archived panels live (natter#233): beside the
/// conversations file, so redirecting that file redirects them too.
struct AppSupportLocatorCanvasArchiveTests {
    private static let base = URL(fileURLWithPath: "/tmp/app-support-locator", isDirectory: true)

    @Test("with no override the archives sit in a display-archive folder inside the Natter directory")
    func defaultLocation() {
        let locator = AppSupportLocator(base: Self.base)
        #expect(locator.canvasArchiveDirectory.path == "/tmp/app-support-locator/Natter/display-archive")
    }

    @Test("a probe that redirects the conversations file takes the archives with it, and the real folder is left alone")
    func followsTheConversationsFile() {
        let locator = AppSupportLocator(
            base: Self.base, overrides: [AppSupportLocator.conversationsFileKey: "/scratch/probe/conv.json"])
        #expect(locator.canvasArchiveDirectory.path == "/scratch/probe/display-archive")
    }

    @Test("redirecting only the preferences file does not move the archives")
    func otherOverridesDoNot() {
        let locator = AppSupportLocator(
            base: Self.base, overrides: [AppSupportLocator.preferencesFileKey: "/scratch/prefs.json"])
        #expect(locator.canvasArchiveDirectory.path == "/tmp/app-support-locator/Natter/display-archive")
    }
}
