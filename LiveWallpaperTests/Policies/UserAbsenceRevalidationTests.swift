import AppKit
import Foundation
import LiveWallpaperCore
import Testing

@testable import LiveWallpaper

private final class FakeUserPresenceProbe: UserPresenceProbing, @unchecked Sendable {
    // Mutated only from the @MainActor test body before each read; no concurrent access.
    var allDisplaysAsleep = false
    var mainDisplayActive = true
    var lockState = ScreenLockState.unlocked

    func areAllDisplaysAsleep() -> Bool { allDisplaysAsleep }
    func isMainDisplayActive() -> Bool { mainDisplayActive }
    func screenLockState() -> ScreenLockState { lockState }
}

@MainActor
@Suite("Stale user absence revalidation")
struct UserAbsenceRevalidationTests {
    private func makeManager(probe: FakeUserPresenceProbe) -> ScreenManager {
        ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            fullScreenDetector: FakeFullScreenDetector(),
            userPresenceProbe: probe,
            seedsUserAbsenceAtLaunch: true,
            absenceRevalidationGrace: .zero,
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
    }

    @Test("An unreadable lock state leaves the absence alone")
    func unknownLockStateIsNotTreatedAsUnlocked() {
        let probe = FakeUserPresenceProbe()
        let manager = makeManager(probe: probe)

        manager.userAbsenceReasons.insert(.screenLocked)
        probe.lockState = .unknown

        manager.revalidateUserAbsence()

        #expect(manager.isUserAbsent, "`unknown` must never be read as `unlocked`")
    }

    @Test("A lock already in place at launch is the starting absence")
    func launchWhileLockedStartsAbsent() {
        let probe = FakeUserPresenceProbe()
        probe.lockState = .locked

        let manager = makeManager(probe: probe)

        #expect(manager.userAbsenceReasons == [.screenLocked], "launching behind the lock screen treated the user as present")
    }

    @Test("An absence whose only policy refresh fell inside the grace window is still cleared")
    func absenceSkippedInsideGraceIsRecheckedWithoutFurtherEvents() async throws {
        let probe = FakeUserPresenceProbe()
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            fullScreenDetector: FakeFullScreenDetector(),
            userPresenceProbe: probe,
            absenceRevalidationGrace: .milliseconds(200),
            absenceRevalidationPollInterval: .milliseconds(50),
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        // The display never actually slept — or its wake notification was lost.
        probe.allDisplaysAsleep = false

        // The only event in this test: one policy refresh, which lands inside the grace
        // window and skips revalidation. Nothing else ever pokes the manager.
        manager.setUserAbsence(.displaySleep, present: true)
        #expect(manager.isUserAbsent, "the grace window has to protect a just-recorded absence")

        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline, manager.isUserAbsent {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(
            !manager.isUserAbsent,
            "an absence skipped inside the grace window was never re-checked, so it pinned every wallpaper suspended"
        )
    }

    @Test("Switching to another user marks the user absent until this session is active again")
    func fastUserSwitchingIsAnAbsence() {
        let probe = FakeUserPresenceProbe()
        let manager = makeManager(probe: probe)
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        defer { workspaceCenter.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: NSWorkspace.shared) }

        workspaceCenter.post(name: NSWorkspace.sessionDidResignActiveNotification, object: NSWorkspace.shared)
        #expect(manager.isUserAbsent, "the switched-away session kept running wallpapers and automation")

        manager.revalidateUserAbsence()
        #expect(manager.isUserAbsent, "revalidation cleared an absence its probes cannot observe")

        workspaceCenter.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: NSWorkspace.shared)
        #expect(!manager.isUserAbsent, "returning to the session left wallpapers suspended")
    }

}
