import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore

/// Per-fixture state: no process-global snapshot, reset, or restore.
@MainActor
final class ScreenManagerFixtureState: ScreenConfigurationPersisting, GlobalSettingsPersisting {
    private var configurations: [CGDirectDisplayID: ScreenConfiguration] = [:]
    private var settings = GlobalSettings()
    var globalSettingsFlushSucceeds = true
    private(set) var globalSettingsFlushCount = 0

    func getConfiguration(for screenID: CGDirectDisplayID) -> ScreenConfiguration? {
        configurations[screenID]
    }

    func saveConfiguration(_ configuration: ScreenConfiguration) {
        configurations[configuration.screenID] = configuration
    }

    func cleanSettingsForScreen(_ screenID: CGDirectDisplayID) {
        configurations[screenID] = nil
    }

    func loadConfigurations() -> [ScreenConfiguration] {
        Array(configurations.values)
    }

    func replaceAllConfigurations(_ configurations: [ScreenConfiguration]) {
        self.configurations = Dictionary(uniqueKeysWithValues: configurations.map { ($0.screenID, $0) })
    }

    func loadGlobalSettings() -> GlobalSettings {
        settings
    }

    func saveGlobalSettings(_ settings: GlobalSettings) {
        self.settings = settings
    }

    func removeWPEImport(workshopID: String, matchingImportedAt importedAt: Date, recordingDeleteTombstone _: Bool) -> Bool {
        guard let index = settings.recentWPEImports.firstIndex(where: {
            $0.origin.workshopID == workshopID && $0.importedAt == importedAt
        }) else { return false }
        settings.recentWPEImports.remove(at: index)
        return true
    }

    func flushGlobalSettings() async -> Bool {
        globalSettingsFlushCount += 1
        return globalSettingsFlushSucceeds
    }
}
