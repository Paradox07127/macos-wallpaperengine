import Foundation
@testable import LiveWallpaper
import Testing

struct StartupCrashGuardTests {
    @Test func fourthLaunchAfterThreeUnstableLaunchesSkipsRestoreAndResetsCount() throws {
        let suiteName = "StartupCrashGuardTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let crashGuard = StartupCrashGuard(defaults: defaults, threshold: 3)

        #expect(crashGuard.beginLaunch() == false)
        #expect(crashGuard.beginLaunch() == false)
        #expect(crashGuard.beginLaunch() == false)
        #expect(crashGuard.beginLaunch() == true)
        #expect(defaults.integer(forKey: StartupCrashGuard.unfinishedLaunchCount) == 0)
    }

    @Test func stableLaunchClearsCountSoThreeMoreUnstableLaunchesAreNeeded() throws {
        let suiteName = "StartupCrashGuardTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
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
