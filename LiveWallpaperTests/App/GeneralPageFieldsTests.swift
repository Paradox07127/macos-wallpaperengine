import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("General page settings fields")
@MainActor
struct GeneralPageFieldsTests {
    @Test("The writable key set names exactly the General page's persisted settings")
    func settingsKeysMatchPersistedSettings() throws {
        let keys = GlobalSettingsCommit.GeneralPageFields.settingsKeys
        #expect(keys == [
            "globalPauseOnBattery", "preservePlaybackOnLock", "startOnLogin", "pauseOnFullScreen",
            "pauseOnWindowOcclusion", "windowOcclusionPauseFraction", "pauseOnAppWindow", "pauseInLowPowerMode", "applicationPerformanceRules",
            "showInDock", "wallpaperVisibleInScreenCapture", "videoCacheMaxBytesPerScreen",
            "audioResponseEnabled", "adaptiveFrameRateEnabled", "weatherLocation",
        ])
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(GlobalSettings()))
        let persisted = try #require(encoded as? [String: Any])
        #expect(keys.subtracting(persisted.keys).isEmpty)
    }
}
