import Foundation
@testable import LiveWallpaper
import Testing

struct StartupCrashGuardTests {
    @Test func fourthLaunchAfterThreeUnstableLaunchesSkipsRestoreAndResetsCount() throws {
        let suite = try TestScratch.defaultsSuite(prefix: "StartupCrashGuardTests")
        defer { suite.discard() }
        let defaults = suite.defaults
        let crashGuard = StartupCrashGuard(defaults: defaults, threshold: 3)

        #expect(crashGuard.beginLaunch() == false)
        #expect(crashGuard.beginLaunch() == false)
        #expect(crashGuard.beginLaunch() == false)
        #expect(crashGuard.beginLaunch() == true)
        #expect(defaults.integer(forKey: StartupCrashGuard.unfinishedLaunchCount) == 0)
    }

    @Test func stableLaunchClearsCountSoThreeMoreUnstableLaunchesAreNeeded() throws {
        let suite = try TestScratch.defaultsSuite(prefix: "StartupCrashGuardTests")
        defer { suite.discard() }
        let defaults = suite.defaults
        let crashGuard = StartupCrashGuard(defaults: defaults, threshold: 3)

        #expect(crashGuard.beginLaunch() == false)
        #expect(crashGuard.beginLaunch() == false)
        crashGuard.markStable()
        #expect(defaults.integer(forKey: StartupCrashGuard.unfinishedLaunchCount) == 0)

        #expect(crashGuard.beginLaunch() == false)
        #expect(crashGuard.beginLaunch() == false)
        #expect(crashGuard.beginLaunch() == false)
        #expect(crashGuard.beginLaunch() == true)
    }
}
