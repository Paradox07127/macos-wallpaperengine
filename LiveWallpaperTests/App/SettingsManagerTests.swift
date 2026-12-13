import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("SettingsManager") @MainActor
struct SettingsManagerTests {
    private let trustedHostsKey = "TrustedHTMLHosts.v1"

    @Test("Clean all settings clears trusted hosts")
    func cleanAllSettingsClearsTrust() async throws {
        // Must be a fully isolated manager: running this wipe against `SettingsManager.shared`
        // would delete the user's real defaults keys (engine-assets and aerials bookmarks).
        let scratch = try TestScratch.defaultsSuite("LiveWallpaperTests.cleanAllSettings")
        let defaults = scratch.defaults
        defer { scratch.discard() }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cleanAllSettings-\(UUID().uuidString)", isDirectory: true)

        defaults.set(["trusted.example"], forKey: trustedHostsKey)

        let manager = SettingsManager(
            directory: ConfigurationDirectory(root: root),
            defaults: defaults
        )
        manager.cleanAllSettings(applyLoginSetting: false)

        #expect(defaults.object(forKey: trustedHostsKey) == nil)
        await TestScratch.discard(root, flushing: manager)
    }

    @Test("Clean all settings removes the defaults keys no release reads any more")
    func cleanAllSettingsRemovesRetiredKeys() async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.RetiredKeys")
        defer { scratch.discard() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RetiredKeys-\(UUID())", isDirectory: true)
        let retired = [
            "screenConfigurations", "globalSettings", "WallpaperBookmarks.v1", "ScreenSchemes.v1",
            "Settings.MigrationVersion", "Settings.BlobSchemaVersion", "loomscreen.workshop.doctor.binaryPath",
            "WPELibrary.RootBookmark.v1", "loomscreen.sidebar.displayOrder.v1", "loomscreen.savedLibrary.selectedTab.v1",
            "loomscreen.library.bookmarks.migrated.v1", "loomscreen.wallpapers.parityRenderer.v1",
            "loomscreen.wallpapers.parityRendererMode.v1",
        ]
        for key in retired {
            scratch.defaults.set(Data([1]), forKey: key)
        }
        let manager = SettingsManager(directory: ConfigurationDirectory(root: root), defaults: scratch.defaults)

        manager.cleanAllSettings(applyLoginSetting: false)

        #expect(retired.filter { scratch.defaults.object(forKey: $0) != nil }.isEmpty, "a reset left retired keys behind")
        await TestScratch.discard(root, flushing: manager)
    }

    @Test("An upgrade turns the app-window pause off once and saves it")
    func upgradeTurnsAppWindowPauseOffOnce() async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.AppWindowPauseUpgrade")
        defer { scratch.discard() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AppWindowPauseUpgrade-\(UUID())", isDirectory: true)
        let directory = ConfigurationDirectory(root: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(#"{"pauseOnAppWindow":true}"#.utf8).write(to: directory.url(for: .globalSettings))

        let upgraded = SettingsManager(directory: directory, defaults: scratch.defaults)
        #expect(!upgraded.loadGlobalSettings().pauseOnAppWindow, "an upgrade kept a pause the settings page can no longer turn off")
        await upgraded.waitForPendingWrites()
        let stored = try #require(AtomicFileStore<GlobalSettings>(fileURL: directory.url(for: .globalSettings)).read())
        #expect(!stored.pauseOnAppWindow, "the upgrade did not save the turned-off pause")

        var settings = upgraded.loadGlobalSettings()
        settings.pauseOnAppWindow = true
        upgraded.saveGlobalSettings(settings)
        await upgraded.waitForPendingWrites()
        let relaunched = SettingsManager(directory: directory, defaults: scratch.defaults)
        #expect(relaunched.loadGlobalSettings().pauseOnAppWindow, "a later launch turned the pause off again")
        await TestScratch.discard(root, flushing: upgraded, relaunched)
    }

    @Test("An unreadable settings archive is not migrated or written over")
    func unreadableSettingsAreNotMigrated() async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.AppWindowPauseUnreadable")
        defer { scratch.discard() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AppWindowPauseUnreadable-\(UUID())", isDirectory: true)
        let directory = ConfigurationDirectory(root: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let bytes = Data(#"{"pauseOnAppWindow":tru"#.utf8)
        try bytes.write(to: directory.url(for: .globalSettings))

        let manager = SettingsManager(directory: directory, defaults: scratch.defaults)
        await manager.waitForPendingWrites()

        #expect(try Data(contentsOf: directory.url(for: .globalSettings)) == bytes, "the migration wrote over the unreadable archive")
        #expect(manager.persistenceStatus.phases[.globalSettings] == nil, "the migration tried to save into the unreadable archive")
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
