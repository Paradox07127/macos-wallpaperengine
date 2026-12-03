import AppKit
import Foundation
import LiveWallpaperCore
import Testing
@testable import LiveWallpaper

@Suite("Onboarding multi-screen primitives")
@MainActor
struct OnboardingMultiScreenTests {
    @Test("Removing a screen's configuration leaves siblings intact")
    func removingOneScreenConfigurationLeavesOthersIntact() {
        let store = WallpaperConfigurationStore()
        let originalSettings = SettingsManager.shared.loadConfigurations()
        defer { SettingsManager.shared.replaceAllConfigurations(originalSettings) }
        SettingsManager.shared.replaceAllConfigurations([])

        let primaryID: CGDirectDisplayID = 7007
        let secondaryID: CGDirectDisplayID = 8008
        store.save(ScreenConfiguration(screenID: primaryID, wallpaper: .html(source: .inline("<p>x</p>"), config: .default)))
        store.save(ScreenConfiguration(screenID: secondaryID, wallpaper: .html(source: .inline("<p>x</p>"), config: .default)))

        store.remove(for: primaryID)

        #expect(store.get(for: primaryID) == nil)
        #expect(store.get(for: secondaryID)?.screenID == secondaryID)
    }
}
