import Foundation
@testable import LiveWallpaperCore
import Testing

@Suite("ApplicationPerformanceRule mute trigger")
struct ApplicationPerformanceRuleMuteTriggerTests {
    @Test("A saved rule with the retired neverPause trigger is dropped and the rest are kept")
    func retiredNeverPauseRuleIsDropped() throws {
        let json = """
        {"applicationPerformanceRules": [
            {"bundleID": "com.apple.Safari", "displayName": "Safari", "trigger": "frontmost"},
            {"bundleID": "com.valvesoftware.steam", "displayName": "Steam", "trigger": "running"},
            {"bundleID": "com.apple.dt.Xcode", "displayName": "Xcode", "trigger": "neverPause"}
        ]}
        """
        let settings = try JSONDecoder().decode(GlobalSettings.self, from: Data(json.utf8))
        #expect(settings.applicationPerformanceRules.map(\.bundleID) == ["com.apple.Safari", "com.valvesoftware.steam"])
    }

    @Test("A mute rule round-trips through GlobalSettings")
    func muteRuleRoundTrips() throws {
        var settings = GlobalSettings()
        settings.applicationPerformanceRules = [
            ApplicationPerformanceRule(bundleID: "us.zoom.xos", displayName: "zoom.us", trigger: .muteWhileFrontmost),
        ]
        let decoded = try JSONDecoder().decode(GlobalSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.applicationPerformanceRules == settings.applicationPerformanceRules)
    }
}
