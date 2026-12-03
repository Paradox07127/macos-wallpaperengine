import AppKit
import Foundation
import Testing
@testable import LiveWallpaper

@Suite("App appearance preference")
struct AppAppearanceTests {
    @MainActor
    @Test("Applying pins the application appearance, and system clears it")
    func applyingSetsAndClearsTheOverride() {
        let application = NSApplication.shared
        let original = application.appearance
        defer { application.appearance = original }

        AppAppearance.dark.apply(to: application)
        #expect(application.appearance?.name == .darkAqua)

        AppAppearance.light.apply(to: application)
        #expect(application.appearance?.name == .aqua)

        AppAppearance.system.apply(to: application)
        #expect(application.appearance == nil)
    }
}
