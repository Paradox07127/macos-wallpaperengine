import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Observation
import os
import SwiftUI
import Testing

@Suite("Protocolized ScreenManager dependencies")
@MainActor
struct ProtocolizedDependenciesTests {
    @Test("Termination is one-way and rejects queued screen rebuilds")
    func terminationRejectsLateScreenRefresh() {
        let displayRegistry = FakeDisplayRegistry()
        let fullScreenDetector = FakeFullScreenDetector()
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            powerMonitor: FakePowerMonitor(),
            fullScreenDetector: fullScreenDetector,
            playableVideoLoader: FakePlayableVideoLoader(),
            displayRegistry: displayRegistry,
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        let readsBeforeTermination = displayRegistry.currentScreensCallCount
        #expect(!manager.effectsCoordinatorWasInitialized)

        manager.tearDownForTermination()
        manager.refreshScreens()
        manager.reconcileMonitorOverlays()
        manager.updateFullScreenFallbackPolling()
        manager.handleGlobalSettingsChanged()
        manager.startWeatherMonitoring()
        manager.tearDownForTermination()

        #expect(manager.isTerminating)
        #expect(displayRegistry.currentScreensCallCount == readsBeforeTermination)
        #expect(manager.screens.allSatisfy { $0.runtimeSession == nil })
        #expect(!OverlayController.shared.hasActiveOverlay)
        #expect(!manager.effectsCoordinatorWasInitialized, "Quit must not instantiate unused weather/effects services")
        #expect(fullScreenDetector.setFallbackPollingEnabledValues.last == false)
        #expect(fullScreenDetector.stopCallCount == 1)
    }

    @Test("Delayed video validation cannot install or persist after lifecycle closes")
    func delayedVideoValidationCannotInstallAfterTermination() async throws {
        guard let screen = Self.makeScreen() else {
            Issue.record("No NSScreen available for delayed video termination test")
            return
        }
        let loader = FakePlayableVideoLoader(suspendsValidation: true)
        let persistence = RecordingConfigurationPersistence()
        let store = WallpaperConfigurationStore(persistence: persistence)
        let lifecycleChecks = LockedCounter()
        let lifecycleActive = OSAllocatedUnfairLock(initialState: true)
        let coordinator = PlaybackCoordinator(
            configurationStore: store,
            configurationCommands: DisplayConfigurationTestSupport.commands(for: store),
            playableVideoLoader: loader,
            applyPolicy: { _ in },
            applyVideoEffects: { _, _ in },
            refreshRateLookup: { _ in 60 },
            screensProvider: { [screen] },
            markSessionStateChanged: {},
            releaseRuntimeSession: { $0.resetRuntimeSession() },
            notifyWallpaperSessionChanged: {},
            originReconciler: PreservingOriginReconciler(),
            isRuntimeInstallationAllowed: {
                lifecycleChecks.increment()
                return lifecycleActive.withLock { $0 }
            }
        )
        defer { _ = coordinator.transition.bumpTransition(for: screen.id) }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("termination-delayed-\(UUID().uuidString).mov")
        coordinator.setVideo(url: url, bookmarkData: Data([0xBE, 0xEF]), for: screen)
        try await Self.waitUntil(timeout: .seconds(2)) {
            await loader.pendingValidationCount == 1
        }

        lifecycleActive.withLock { $0 = false }
        await loader.resumeAllValidations()
        try await Self.waitUntil(timeout: .seconds(2)) {
            lifecycleChecks.value >= 2
        }

        #expect(screen.runtimeSession == nil)
        #expect(persistence.savedConfigurations.isEmpty)
        #expect(store.revision(for: screen.id) == 0)
    }

    @Test("Persisted bookmark resolution failure removes configuration and runtime")
    func persistedBookmarkResolutionFailureCleansConfigurationAndRuntime() throws {
        let screen = try #require(Self.makeScreen())
        let rejectedBookmark = Data([0xBA, 0xD0])
        let configuration = ScreenConfiguration(
            screenID: screen.id,
            videoBookmarkData: rejectedBookmark
        )
        let persistence = RecordingConfigurationPersistence()
        persistence.replaceAllConfigurations([configuration])
        let store = WallpaperConfigurationStore(persistence: persistence)
        _ = store.loadAll()
        let player = WallpaperVideoPlayer(
            url: URL(fileURLWithPath: "/tmp/persisted-bookmark-failure.mov"),
            frame: screen.frame,
            loadImmediately: false
        )
        screen.installRuntimeSession(VideoWallpaperSession(player: player))
        defer { screen.resetRuntimeSession() }

        var releaseCount = 0
        var notificationCount = 0
        let coordinator = PlaybackCoordinator(
            configurationStore: store,
            configurationCommands: DisplayConfigurationTestSupport.commands(for: store),
            playableVideoLoader: FakePlayableVideoLoader(),
            bookmarkResolver: Self.rejectingBookmarkResolver,
            applyPolicy: { _ in },
            applyVideoEffects: { _, _ in },
            refreshRateLookup: { _ in 60 },
            screensProvider: { [screen] },
            markSessionStateChanged: {},
            releaseRuntimeSession: { target in
                releaseCount += 1
                target.resetRuntimeSession()
            },
            notifyWallpaperSessionChanged: { notificationCount += 1 },
            originReconciler: PreservingOriginReconciler()
        )

        coordinator.applyConfiguration(
            configuration,
            to: screen,
            intent: .persistedConfiguration
        )

        #expect(store.get(for: screen.id) == nil)
        #expect(screen.runtimeSession == nil)
        #expect(player.isCleanedUp)
        #expect(releaseCount == 1)
        #expect(notificationCount == 1)
    }

    @Test("Proposal bookmark resolution failure preserves authoritative configuration and runtime")
    func proposalBookmarkResolutionFailurePreservesConfigurationAndRuntime() throws {
        let screen = try #require(Self.makeScreen())
        let authoritativeBookmark = Data([0x01, 0x02])
        let rejectedBookmark = Data([0xBA, 0xD1])
        let authoritative = ScreenConfiguration(
            screenID: screen.id,
            videoBookmarkData: authoritativeBookmark
        )
        let proposal = ScreenConfiguration(
            screenID: screen.id,
            videoBookmarkData: rejectedBookmark
        )
        let persistence = RecordingConfigurationPersistence()
        persistence.replaceAllConfigurations([authoritative])
        let store = WallpaperConfigurationStore(persistence: persistence)
        _ = store.loadAll()
        let player = WallpaperVideoPlayer(
            url: URL(fileURLWithPath: "/tmp/proposal-bookmark-failure.mov"),
            frame: screen.frame,
            loadImmediately: false
        )
        screen.installRuntimeSession(VideoWallpaperSession(player: player))
        defer { screen.resetRuntimeSession() }

        var releaseCount = 0
        var notificationCount = 0
        let coordinator = PlaybackCoordinator(
            configurationStore: store,
            configurationCommands: DisplayConfigurationTestSupport.commands(for: store),
            playableVideoLoader: FakePlayableVideoLoader(),
            bookmarkResolver: Self.rejectingBookmarkResolver,
            applyPolicy: { _ in },
            applyVideoEffects: { _, _ in },
            refreshRateLookup: { _ in 60 },
            screensProvider: { [screen] },
            markSessionStateChanged: {},
            releaseRuntimeSession: { target in
                releaseCount += 1
                target.resetRuntimeSession()
            },
            notifyWallpaperSessionChanged: { notificationCount += 1 },
            originReconciler: PreservingOriginReconciler()
        )

        coordinator.applyConfiguration(
            proposal,
            to: screen,
            intent: .proposal
        )

        #expect(Self.activeVideoBookmark(store.get(for: screen.id)) == authoritativeBookmark)
        #expect(screen.videoPlayer === player)
        #expect(!player.isCleanedUp)
        #expect(releaseCount == 0)
        #expect(notificationCount == 0)
        #expect(persistence.savedConfigurations.isEmpty)
    }

    #if !LITE_BUILD

    @Test("Failed audio capture stays suppressed across demand churn in the same enabled epoch")
    func audioFailureDoesNotRetryOnDemandChurn() {
        let service = RecordingAudioCaptureService()
        let manager = SystemAudioCaptureManager(makeService: { service })
        defer { manager.shutdown() }
        manager.setEnabled(true)
        manager.retain()
        let failure = manager.state
        #expect(failure == .failed("Synthetic capture failure"))
        manager.retain()
        manager.release()
        manager.release()
        #expect(manager.state == failure)
        manager.retain()
        manager.setEnabled(true)
        #expect(service.startCount == 1)
        #expect(manager.state == failure)
    }

    @Test("Audio opt-in and explicit retry never capture without real demand")
    func audioRequiresRealDemandAndReleasesService() {
        let service = RecordingAudioCaptureService()
        service.fails = false
        let manager = SystemAudioCaptureManager(makeService: { service })
        defer { manager.shutdown() }
        manager.setEnabled(true)
        manager.retryAccessRequest()
        #expect(service.startCount == 0)
        #expect(manager.state == .idle)
        manager.retain()
        #expect(service.startCount == 1)
        #expect(manager.state == .capturing)
        manager.release()
        #expect(service.stopCount == 1)
        #expect(manager.state == .idle)
    }

    @Test("System audio shutdown rejects every restart entry")
    func systemAudioShutdownIsOneWay() {
        let manager = SystemAudioCaptureManager()
        manager.shutdown()
        let stoppedState = manager.state

        manager.setEnabled(true)
        manager.retryAccessRequest()
        manager.retain()
        manager.release()

        #expect(manager.isTerminated)
        #expect(manager.state == stoppedState)
    }
    #endif

    private static func makeScreen() -> Screen? {
        NSScreen.screens.first.map(Screen.init(nsScreen:))
    }

    private static func activeVideoBookmark(_ configuration: ScreenConfiguration?) -> Data? {
        guard case .video(let bookmark, _) = configuration?.activeWallpaper else { return nil }
        return bookmark
    }

    private static var rejectingBookmarkResolver: SecurityScopedBookmarkResolver {
        SecurityScopedBookmarkResolver(
            resolveData: { _ in throw TestBookmarkResolutionError.rejected },
            refreshData: { _ in Data() }
        )
    }

    private static func waitUntil(
        timeout: Duration,
        _ condition: @Sendable () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for async condition")
    }
}

private enum TestBookmarkResolutionError: Error {
    case rejected
}

@MainActor
private final class RecordingConfigurationPersistence: ScreenConfigurationPersisting {
    private var configurations: [CGDirectDisplayID: ScreenConfiguration] = [:]
    private(set) var savedConfigurations: [ScreenConfiguration] = []

    func getConfiguration(for screenID: CGDirectDisplayID) -> ScreenConfiguration? {
        configurations[screenID]
    }

    func saveConfiguration(_ configuration: ScreenConfiguration) {
        configurations[configuration.screenID] = configuration
        savedConfigurations.append(configuration)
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

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func increment() {
        lock.lock()
        storage += 1
        lock.unlock()
    }
}

#if !LITE_BUILD
@MainActor
private final class RecordingAudioCaptureService: SystemAudioCaptureServing {
    private(set) var startCount = 0
    private(set) var stopCount = 0
    var fails = true

    private struct Failure: Error, CustomStringConvertible {
        var description: String {
            "Synthetic capture failure"
        }
    }

    func start() throws {
        startCount += 1
        if fails {
            throw Failure()
        }
    }

    func stop() {
        stopCount += 1
    }

    func setInvalidationHandler(_: @escaping @MainActor @Sendable () -> Void) {}
}
#endif
