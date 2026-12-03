import Foundation
import Testing
@testable import LiveWallpaper
@testable import LiveWallpaperCore

@Suite("Application performance rules")
struct ApplicationPerformanceRuleTests {
    @Test("Running rules share one snapshot and preserve the independent exclusion")
    func runningRulesShareSnapshot() {
        let rules = [
            ApplicationPerformanceRule(bundleID: "com.example.missing", displayName: "Missing", trigger: .running),
            ApplicationPerformanceRule(bundleID: "com.example.background", displayName: "Background", trigger: .running),
            ApplicationPerformanceRule(bundleID: "com.example.front", displayName: "Front", trigger: .neverPause),
        ]
        var snapshots = 0
        let result = ApplicationPerformanceRuleEngine.evaluate(frontmostBundleID: "com.example.front", rules: rules) {
            snapshots += 1
            return ["com.example.background"]
        }
        #expect(result.shouldPause)
        #expect(result.frontmostExcluded)
        #expect(snapshots == 1)
    }

    @Test("A frontmost neverPause exception vetoes discretionary pauses but not safety ones")
    func neverPauseVetoesDiscretionaryOnly() {
        let vetoed = WallpaperPolicyEngine.decision(
            inputs: WallpaperPolicyInputs(
                powerSource: .battery(level: 0.4),
                isHiddenByFullScreen: true,
                isWindowOccluding: false,
                isApplicationRuleActive: true,
                thermalState: .nominal,
                isUserAbsent: false,
                memoryPressureLevel: .normal,
                isLowPowerMode: true,
                isFrontmostExcludedByRule: true
            ),
            settings: GlobalSettings(
                globalPauseOnBattery: true,
                pauseOnFullScreen: true,
                pauseInLowPowerMode: true
            )
        )
        #expect(vetoed.profile == WallpaperPerformanceProfile.quality, "neverPause must veto every discretionary reason at once")
        #expect(vetoed.suspendReasons.isEmpty)

        let safety = WallpaperPolicyEngine.decision(
            inputs: WallpaperPolicyInputs(
                powerSource: .external,
                isHiddenByFullScreen: false,
                isWindowOccluding: false,
                isApplicationRuleActive: true,
                thermalState: .critical,
                isUserAbsent: false,
                memoryPressureLevel: .normal,
                isLowPowerMode: false,
                isFrontmostExcludedByRule: true
            ),
            settings: GlobalSettings()
        )
        #expect(safety.profile == .suspended)
        #expect(safety.suspendReasons == [.thermal])
    }

    @Test("GlobalSettings defaults to no rules and round-trips through Codable")
    func codableDefaultsAndRoundTrip() throws {
        let emptyJSON = Data("{}".utf8)
        let decoded = try JSONDecoder().decode(GlobalSettings.self, from: emptyJSON)
        #expect(decoded.applicationPerformanceRules.isEmpty)

        var settings = GlobalSettings()
        settings.applicationPerformanceRules = [
            ApplicationPerformanceRule(bundleID: "com.example.app", displayName: "Example", trigger: .running)
        ]
        let data = try JSONEncoder().encode(settings)
        let back = try JSONDecoder().decode(GlobalSettings.self, from: data)
        #expect(back.applicationPerformanceRules == settings.applicationPerformanceRules)
    }
}
