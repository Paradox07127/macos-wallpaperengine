import Foundation
import Testing
@testable import LiveWallpaper
@testable import LiveWallpaperCore

@Suite("Application performance rules")
struct ApplicationPerformanceRuleTests {
    @Test("Running rules share one snapshot")
    func runningRulesShareSnapshot() {
        let rules = [
            ApplicationPerformanceRule(bundleID: "com.example.missing", displayName: "Missing", trigger: .running),
            ApplicationPerformanceRule(bundleID: "com.example.background", displayName: "Background", trigger: .running),
        ]
        var snapshots = 0
        let result = ApplicationPerformanceRuleEngine.evaluate(frontmostBundleID: "com.example.front", rules: rules) {
            snapshots += 1
            return ["com.example.background"]
        }
        #expect(result.shouldPause)
        #expect(snapshots == 1)
    }
}
