import Foundation
import LiveWallpaperCore
import Testing
@testable import LiveWallpaper

@Suite("WallpaperPolicyEngine low power mode")
struct WallpaperPolicyEngineLowPowerTests {
    @Test("Low Power Mode is ignored when the setting is off")
    func lowPowerRespectsOptOut() {
        let settings = GlobalSettings(pauseInLowPowerMode: false)
        let profile = WallpaperPolicyEngine.performanceProfile(
            inputs: .test(isLowPowerMode: true),
            settings: settings
        )
        #expect(profile == .quality)
    }

    @Test("Safety suspends still win over a neverPause app in Low Power Mode")
    func safetyStillWinsInLowPower() {
        let settings = GlobalSettings(pauseInLowPowerMode: true)
        let profile = WallpaperPolicyEngine.performanceProfile(
            inputs: .test(
                thermalState: .critical,
                isLowPowerMode: true,
                isFrontmostExcludedByRule: true
            ),
            settings: settings
        )
        #expect(profile == .suspended)
    }

    @Test("An install predating the key gets the shipping default, and an explicit opt-out survives")
    func decodeDefaults() throws {
        let legacy = try JSONDecoder().decode(GlobalSettings.self, from: Data("{}".utf8))
        #expect(legacy.pauseInLowPowerMode, "installs without the key must keep pausing")

        var optedOut = GlobalSettings()
        optedOut.pauseInLowPowerMode = false
        let round = try JSONDecoder().decode(
            GlobalSettings.self, from: JSONEncoder().encode(optedOut)
        )
        #expect(!round.pauseInLowPowerMode, "an explicit false must survive a round-trip")
    }
}
