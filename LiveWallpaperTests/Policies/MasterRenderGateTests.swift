import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import os
import Testing

@Suite("Master render gate")
@MainActor
struct MasterRenderGateTests {
    private static let gateDefaultsKey = "loomscreen.wallpapers.globallyEnabled.v1"

    private static func withGate(_ enabled: Bool, _ body: () throws -> Void) rethrows {
        let defaults = UserDefaults.appScoped()
        let original = defaults.object(forKey: gateDefaultsKey)
        defaults.set(enabled, forKey: gateDefaultsKey)
        defer {
            if let original {
                defaults.set(original, forKey: gateDefaultsKey)
            } else {
                defaults.removeObject(forKey: gateDefaultsKey)
            }
        }
        try body()
    }

    private static func makeManager(screen: Screen) -> ScreenManager {
        ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: true,
            startAutomation: false,
            powerMonitor: FakePowerMonitor(),
            fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(),
            displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
    }

    @Test("Disabling the gate releases the live session; re-enabling shows it instead of rebuilding")
    func gateReleasesAndReusesLiveSession() {
        guard let screen = NSScreen.screens.first.map(Screen.init(nsScreen:)) else {
            Issue.record("No NSScreen available")
            return
        }
        let originalConfigurations = SettingsManager.shared.loadConfigurations()
        defer { SettingsManager.shared.replaceAllConfigurations(originalConfigurations) }

        SettingsManager.shared.replaceAllConfigurations([
            ScreenConfiguration(screenID: screen.id, wallpaper: .html(source: .inline("<p>gate</p>"), config: .default))
        ])

        Self.withGate(true) {
            let manager = Self.makeManager(screen: screen)
            defer { screen.resetRuntimeSession() }
            guard let liveScreen = manager.screens.first(where: { $0.id == screen.id }) else {
                Issue.record("Injected display registry did not produce a screen")
                return
            }

            let session = GateTestRuntimeSession()
            liveScreen.installRuntimeSession(session)

            manager.applyGlobalRenderGate()
            #expect(liveScreen.runtimeSession === session)
            #expect(session.cleanupCallCount == 0)
            #expect(session.showCallCount >= 1)
            #expect(manager.wallpaperOverviewStatus != .off)

            manager.setWallpapersEnabled(false)
            #expect(liveScreen.runtimeSession == nil, "Disabling must release the live session")
            #expect(session.cleanupCallCount == 1)
            #expect(manager.wallpaperOverviewStatus == .off)
        }
    }


    @Test("The master switch stops the Monitor and Now Playing overlays too")
    func gateOffStopsMonitorOverlays() throws {
        guard let screen = NSScreen.screens.first.map(Screen.init(nsScreen:)) else {
            Issue.record("No NSScreen available")
            return
        }
        let originalConfigurations = SettingsManager.shared.loadConfigurations()
        let originalOverlays = SettingsManager.shared.loadMonitorOverlays()
        defer {
            SettingsManager.shared.replaceAllConfigurations(originalConfigurations)
            SettingsManager.shared.saveMonitorOverlays(originalOverlays)
            OverlayController.shared.teardownAll()
        }

        SettingsManager.shared.replaceAllConfigurations([
            ScreenConfiguration(screenID: screen.id, wallpaper: .html(source: .inline("<p>gate</p>"), config: .default))
        ])
        var overlay = MonitorOverlayConfiguration.default
        overlay.enabled = true
        SettingsManager.shared.saveMonitorOverlays([screen.displayFingerprint: overlay])

        Self.withGate(true) {
            let manager = Self.makeManager(screen: screen)
            defer { screen.resetRuntimeSession() }
            guard manager.screens.contains(where: { $0.id == screen.id }) else {
                Issue.record("Injected display registry did not produce a screen")
                return
            }

            manager.reconcileMonitorOverlays()
            #expect(
                OverlayController.shared.hasActiveOverlay,
                "the overlay never came up, so switching it off proves nothing"
            )

            manager.setWallpapersEnabled(false)
            #expect(
                !OverlayController.shared.hasActiveOverlay,
                "overlays are still rendering with every wallpaper stopped"
            )

            manager.setWallpapersEnabled(true)
            #expect(
                OverlayController.shared.hasActiveOverlay,
                "overlays did not come back when wallpapers were re-enabled"
            )
        }
    }

}

/// No shipping wallpaper type builds headlessly, so this stands in.
@MainActor
private final class GateTestRuntimeSession: WallpaperRuntimeSession {
    let wallpaperType: WallpaperType = .html
    let summary = WallpaperSessionSummary(
        wallpaperType: .html,
        activity: .active,
        supportsPlaybackControl: false,
        subtitle: "Inline web content"
    )
    let videoPlayer: WallpaperVideoPlayer? = nil
    let wallpaperWindow: NSWindow? = nil
    private(set) var cleanupCallCount = 0
    private(set) var showCallCount = 0

    func show() { showCallCount += 1 }
    func applyPerformanceProfile(_ profile: WallpaperPerformanceProfile) {}
    func updateFrame(to frame: CGRect) {}
    func cleanup() { cleanupCallCount += 1 }
    func prepareForDisplay(timeout: Duration) async -> WallpaperPreparationResult { .ready }
}

/// Independent configuration/gate dependencies: these async tests never change
/// the singleton master switch or the other MasterRenderGateTests' settings.
@Suite("Video selection while globally disabled")
@MainActor
struct VideoSelectionGateTests {
    @Test("Rejected or stale disabled selections keep the latest configuration", arguments: [
        "media-validation", "saved-validation", "revision", "termination",
    ], [false, true])
    func rejectedDisabledSelectionDoesNotCommit(kind: String, hasPrevious: Bool) async throws {
        let screen = try #require(NSScreen.screens.first.map(Screen.init(nsScreen:)))
        let persistence = GateSelectionPersistence()
        let store = WallpaperConfigurationStore(persistence: persistence)
        var expected: ScreenConfiguration?
        if hasPrevious {
            var previous = ScreenConfiguration(screenID: screen.id, videoBookmarkData: Data([0x11]))
            previous.displayFingerprint = screen.displayFingerprint
            store.save(previous)
            expected = previous
        }
        let loader = FakePlayableVideoLoader(
            validationError: kind == "media-validation" ? .validationFailed : nil,
            suspendsValidation: true
        )
        let active = OSAllocatedUnfairLock(initialState: true)
        var lifecycleChecks = 0
        var savedValidationChecks = 0
        var notifications = 0
        var errors = 0
        var builtPlayers: [WallpaperVideoPlayer] = []
        let coordinator = PlaybackCoordinator(
            configurationStore: store,
            configurationCommands: DisplayConfigurationTestSupport.commands(for: store), playableVideoLoader: loader,
            bookmarkResolver: SecurityScopedBookmarkResolver(
                resolveData: { _ in throw CocoaError(.fileNoSuchFile) }, refreshData: { _ in Data() }
            ),
            makeVideoPlayer: { url, frame, fitMode, entryName in
                let player = WallpaperVideoPlayer(
                    url: url, frame: frame, fitMode: fitMode,
                    packageEntryName: entryName, startsHidden: true, loadImmediately: false
                )
                builtPlayers.append(player)
                return player
            },
            validateSavedVideoConfiguration: { _ in
                savedValidationChecks += 1
                return kind != "saved-validation"
            },
            applyPolicy: { _ in }, applyVideoEffects: { _, _ in },
            refreshRateLookup: { _ in 60 }, screensProvider: { [screen] },
            markSessionStateChanged: {}, releaseRuntimeSession: { $0.resetRuntimeSession() },
            notifyWallpaperSessionChanged: { notifications += 1 },
            reportRuntimeError: { _, error in
                if error != nil {
                    errors += 1
                }
            },
            reportPreparationFailure: { _, _, _ in errors += 1 },
            originReconciler: PreservingOriginReconciler(), isGloballyEnabled: { false },
            isRuntimeInstallationAllowed: {
                lifecycleChecks += 1
                return active.withLock { $0 }
            }
        )
        defer {
            coordinator.transition.bumpTransition(for: screen.id)
            screen.resetRuntimeSession()
            builtPlayers.forEach { $0.cleanup() }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rejected-selection-\(UUID().uuidString).mov")
        coordinator.setVideo(url: url, bookmarkData: Data([0x22]), for: screen)
        let pendingDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await loader.pendingValidationCount == 0, ContinuousClock.now < pendingDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await loader.pendingValidationCount == 1)
        if kind == "revision" {
            var newer = ScreenConfiguration(screenID: screen.id, videoBookmarkData: Data([0x33]))
            newer.displayFingerprint = screen.displayFingerprint
            store.save(newer)
            expected = newer
        } else if kind == "termination" {
            active.withLock { $0 = false }
        }
        await loader.resumeAllValidations()
        let completionDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while lifecycleChecks < 2, ContinuousClock.now < completionDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(lifecycleChecks >= 2)
        #expect(builtPlayers.isEmpty)
        #expect(notifications == 0)
        #expect(screen.runtimeSession == nil)
        #expect(store.get(for: screen.id) == expected)
        #expect(savedValidationChecks == (kind == "saved-validation" ? 1 : 0))
        #expect(errors == (kind == "media-validation" ? 1 : 0))
    }
}

@MainActor
private final class GateSelectionPersistence: ScreenConfigurationPersisting {
    private var configurations: [CGDirectDisplayID: ScreenConfiguration] = [:]

    func getConfiguration(for screenID: CGDirectDisplayID) -> ScreenConfiguration? {
        configurations[screenID]
    }

    func saveConfiguration(_ configuration: ScreenConfiguration) {
        configurations[configuration.screenID] = configuration
    }

    func cleanSettingsForScreen(_ screenID: CGDirectDisplayID) {
        configurations[screenID] = nil
    }

    func loadConfigurations() -> [ScreenConfiguration] {
        Array(configurations.values)
    }

    func replaceAllConfigurations(_ configurations: [ScreenConfiguration]) {
        self.configurations = Dictionary(uniqueKeysWithValues: configurations.map { ($0.screenID, $0) })
    }
}
