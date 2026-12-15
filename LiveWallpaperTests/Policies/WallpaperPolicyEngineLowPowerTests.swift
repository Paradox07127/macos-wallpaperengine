import Foundation
import LiveWallpaperCore
import Testing
@testable import LiveWallpaper

@Suite("WallpaperPolicyEngine low power mode")
struct WallpaperPolicyEngineLowPowerTests {
    @Test("Low Power Mode is ignored when the setting is off")
    func lowPowerRespectsOptOut() {
        let settings = GlobalSettings(pauseInLowPowerMode: false)
        let profile = WallpaperPolicyEngine.decision(
            inputs: .test(isLowPowerMode: true),
            settings: settings
        ).profile
        #expect(profile == .quality)
    }

    @Test("A system request to reduce resource usage pauses under the low-power setting, under its own reason")
    func systemResourceSavingPauses() {
        let decision = WallpaperPolicyEngine.decision(
            inputs: .test(systemPrefersReducedResourceUsage: true),
            settings: GlobalSettings(pauseInLowPowerMode: true)
        )
        #expect(decision.profile == .suspended)
        #expect(decision.suspendReasons == [.systemResourceSaving])
    }

    @Test("A system request to reduce resource usage is ignored when the setting is off")
    func systemResourceSavingRespectsOptOut() {
        let decision = WallpaperPolicyEngine.decision(
            inputs: .test(systemPrefersReducedResourceUsage: true),
            settings: GlobalSettings(pauseInLowPowerMode: false)
        )
        #expect(!decision.suspendReasons.contains(.systemResourceSaving))
        #expect(decision.profile == .quality)
    }

    @Test("No system request to reduce resource usage leaves playback alone")
    func noSystemResourceSavingRequest() {
        let decision = WallpaperPolicyEngine.decision(
            inputs: .test(systemPrefersReducedResourceUsage: false),
            settings: GlobalSettings(pauseInLowPowerMode: true)
        )
        #expect(!decision.suspendReasons.contains(.systemResourceSaving))
        #expect(decision.profile == .quality)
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
