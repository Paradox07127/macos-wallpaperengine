import Foundation
@testable import LiveWallpaper
@testable import LiveWallpaperCore
import Testing

@Suite("WallpaperPolicyEngine")
struct WallpaperPolicyEngineTests {
    @Test("Global pause on battery pauses video playback")
    func globalPauseOnBatteryDecision() {
        let settings = GlobalSettings(globalPauseOnBattery: true)

        #expect(WallpaperPolicyEngine.shouldPauseForPower(
            globalSettings: settings,
            powerSource: .battery(level: 90)
        ))
    }
}
