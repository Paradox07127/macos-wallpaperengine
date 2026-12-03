import AppKit
import Foundation
import LiveWallpaperCore
import Testing
@testable import LiveWallpaper

@Suite("WPE delete tombstone lifecycle", .serialized) @MainActor
struct WPEDeleteTombstoneTests {
    @Test("A passive re-import (apply / auto-scan) leaves the tombstone in place")
    func passiveReimportKeepsTombstone() throws {
        withIsolatedGlobalSettings {
            let manager = SettingsManager.shared
            seedTombstone("999")

            manager.recordWPEImport(makeReaddedEntry("999"))

            let after = manager.loadGlobalSettings()
            #expect(after.deletedWorkshopIDs.contains("999"),
                    "a passive record must NOT resurrect a deleted item on the next library scan")
            #expect(after.recentWPEImports.first?.origin.workshopID == "999")
        }
    }

    @Test("An explicit re-acquire clears the tombstone")
    func deliberateReimportClears() throws {
        withIsolatedGlobalSettings {
            let manager = SettingsManager.shared
            seedTombstone("999")

            manager.recordWPEImport(makeReaddedEntry("999"), clearsDeleteTombstone: true)

            let after = manager.loadGlobalSettings()
            #expect(!after.deletedWorkshopIDs.contains("999"),
                    "an explicit re-acquire must clear the delete tombstone")
            #expect(after.recentWPEImports.first?.origin.workshopID == "999")
        }
    }

    @Test("Deleting a local copy leaves a screen playing the Steam item it was copied from")
    func deletingLocalCopyKeepsScreenPlayingSteamItem() throws {
        let fixture = try LocalCopyFixture()
        defer { fixture.discard() }
        withIsolatedGlobalSettings {
            SettingsManager.shared.recordWPEImport(fixture.steam)
            SettingsManager.shared.recordWPEImport(fixture.local)
            let screen = Screen(nsScreen: TombstoneTestNSScreen())
            let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
                restoreSavedWallpapers: false, startAutomation: false,
                powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
                playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
                featureCatalog: FeatureCatalog(capabilities: .pro), originReconciler: PreservingOriginReconciler()
            ))
            defer {
                manager.tearDownForTermination()
                manager.configurationStore.remove(for: screen.id)
            }
            var configuration = ScreenConfiguration(
                screenID: screen.id, wallpaper: .video(bookmarkData: Data("steam-video".utf8), packageEntryName: nil)
            )
            configuration.displayFingerprint = screen.displayFingerprint
            configuration.wpeOrigin = fixture.steam.origin
            manager.saveConfiguration(configuration)
            let playing = configuration.activeWallpaper

            #expect(manager.removeWPEImport(workshopID: fixture.workshopID, matchingImportedAt: fixture.local.importedAt))
            #expect(manager.getConfiguration(for: screen)?.activeWallpaper == playing)

            // Control: deleting the Steam item clears the screen playing it.
            #expect(manager.removeWPEImport(workshopID: fixture.workshopID, matchingImportedAt: fixture.steam.importedAt))
            #expect(manager.getConfiguration(for: screen)?.activeWallpaper != playing)
        }
    }

    private func makeReaddedEntry(_ workshopID: String) -> WPEHistoryEntry {
        WPEHistoryEntry(
            origin: WPEOrigin(
                workshopID: workshopID,
                title: "Re-added",
                originalType: .video,
                sourceFolderBookmark: Data([0xCC]),
                cacheRelativePath: "wpe-cache/\(workshopID)",
                previewFileName: nil
            ),
            importedAt: Date(timeIntervalSince1970: 1),
            lastUsedAt: nil
        )
    }

    private func seedTombstone(_ workshopID: String) {
        var settings = SettingsManager.shared.loadGlobalSettings()
        settings.deletedWorkshopIDs = [workshopID]
        SettingsManager.shared.saveGlobalSettings(settings)
    }

    private func withIsolatedGlobalSettings(_ body: () throws -> Void) rethrows {
        let defaults = UserDefaults.standard
        let keys = ["screenConfigurations", "globalSettings"]
        let previousValues = keys.reduce(into: [String: Any]()) { result, key in
            result[key] = defaults.object(forKey: key)
        }

        SettingsManager.shared.cleanAllSettings(applyLoginSetting: false)
        defer {
            SettingsManager.shared.cleanAllSettings(applyLoginSetting: false)
            for key in keys {
                if let value = previousValues[key] {
                    defaults.set(value, forKey: key)
                } else {
                    defaults.removeObject(forKey: key)
                }
            }
        }

        try body()
    }
}

/// A Steam item and a local copy of its folder whose manifest still carries the Steam item's id.
@MainActor
private struct LocalCopyFixture {
    let workshopID = "2585024298"
    let root: URL
    let steam: WPEHistoryEntry
    let local: WPEHistoryEntry

    init() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPELocalCopy-\(UUID().uuidString)", isDirectory: true)
        self.root = root
        func entry(inFolder relativePath: String, importedAt: Double) throws -> WPEHistoryEntry {
            let folder = root.appendingPathComponent(relativePath, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return try WPEHistoryEntry(
                origin: WPEOrigin(
                    workshopID: "2585024298", title: "Lunar Tear [4K]", originalType: .video,
                    sourceFolderBookmark: #require(ResourceUtilities.createBookmark(for: folder)),
                    cacheRelativePath: "wpe-cache/2585024298", previewFileName: nil
                ),
                importedAt: Date(timeIntervalSince1970: importedAt)
            )
        }
        steam = try entry(inFolder: "steamapps/workshop/content/431960/\(workshopID)", importedAt: 1)
        local = try entry(inFolder: "Wallpapers/edit", importedAt: 2)
    }

    func discard() {
        try? FileManager.default.removeItem(at: root)
    }
}

private final class TombstoneTestNSScreen: NSScreen {
    override var frame: NSRect {
        NSRect(x: 0, y: 0, width: 800, height: 600)
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [NSDeviceDescriptionKey("NSScreenNumber"): UInt32(0xEDA0_0D17)]
    }

    override var localizedName: String {
        "Delete Tombstone Test"
    }
}
