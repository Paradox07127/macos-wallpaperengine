import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("GlobalSettings: persisted app preferences") @MainActor
struct GlobalSettingsAppPreferencesTests {
    @Test("Legacy settings without showInDock decode safely")
    func legacySettingsWithoutShowInDockDecodeSafely() throws {
        let legacyJSON = """
        {
          "globalPauseOnBattery": false,
          "preservePlaybackOnLock": false,
          "startOnLogin": false,
          "pauseOnFullScreen": true,
          "recentWPEImports": []
        }
        """
        let data = try #require(legacyJSON.data(using: .utf8))
        let decoded = try JSONDecoder().decode(GlobalSettings.self, from: data)
        #expect(decoded.showInDock == false)
        #expect(decoded.weatherLocation == .default)
        #expect(decoded.globalShortcuts.isEmpty)
    }

    @Test("GlobalSettings defaults to no application performance rules")
    func emptyJSONDecodesToNoApplicationPerformanceRules() throws {
        let decoded = try JSONDecoder().decode(GlobalSettings.self, from: Data("{}".utf8))
        #expect(decoded.applicationPerformanceRules.isEmpty)
    }
}
