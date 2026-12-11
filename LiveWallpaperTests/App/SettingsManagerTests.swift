import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("SettingsManager") @MainActor
struct SettingsManagerTests {
    private let bookmarksKey = "WallpaperBookmarks.v1"
    private let trustedHostsKey = "TrustedHTMLHosts.v1"

    @Test("Clean all settings clears trusted hosts and saved bookmarks")
    func cleanAllSettingsClearsTrustAndBookmarks() async throws {
        // Must be a fully isolated manager: running this wipe against `SettingsManager.shared`
        // would delete the user's real defaults keys (engine-assets and aerials bookmarks).
        let scratch = try TestScratch.defaultsSuite("LiveWallpaperTests.cleanAllSettings")
        let defaults = scratch.defaults
        defer { scratch.discard() }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cleanAllSettings-\(UUID().uuidString)", isDirectory: true)

        defaults.set(["trusted.example"], forKey: trustedHostsKey)
        defaults.set(Data([0x01, 0x02]), forKey: bookmarksKey)

        let manager = SettingsManager(
            directory: ConfigurationDirectory(root: root),
            defaults: defaults
        )
        manager.cleanAllSettings(applyLoginSetting: false)

        #expect(defaults.object(forKey: trustedHostsKey) == nil)
        #expect(defaults.object(forKey: bookmarksKey) == nil)
        await TestScratch.discard(root, flushing: manager)
    }

    @Test("Invalid local HTML bookmark fails configuration validation")
    func invalidLocalHTMLBookmarkFailsValidation() {
        let manager = SettingsManager.shared
        let previousConfigurations = manager.loadConfigurations()
        defer { manager.replaceAllConfigurations(previousConfigurations) }

        let screenID: CGDirectDisplayID = 909_001
        let config = ScreenConfiguration(
            screenID: screenID,
            wallpaper: .html(source: .file(bookmarkData: Data([0x01, 0x02])), config: .default)
        )
        manager.replaceAllConfigurations([config])

        #expect(!manager.validateConfiguration(for: screenID))
    }
}
