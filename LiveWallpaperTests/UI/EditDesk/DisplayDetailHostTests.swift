import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Display detail host", .serialized)
struct DisplayDetailHostTests {
    @Test("A scene's fill mode is persisted by the scene writer too")
    func sceneFitModeIsPersisted() {
        let harness = Harness()
        defer { harness.close() }
        DisplayDetailHost.writeFitMode(
            .center, type: .scene, screen: harness.screen, screenManager: harness.manager
        )
        #expect(harness.manager.getConfiguration(for: harness.screen)?.fitMode == .center)
    }

    @Test("Reset Display Settings keeps a Workshop web page's origin, so it stays network-isolated")
    func resetKeepsWorkshopWebOrigin() {
        let harness = Harness()
        defer { harness.close() }
        var workshop = HTMLConfig.default
        workshop.originKind = .workshopImport
        workshop.customCSS = "body { color: red }"
        var configuration = ScreenConfiguration(
            screenID: harness.screen.id, wallpaper: .html(source: .inline("Test"), config: workshop)
        )
        configuration.displayFingerprint = harness.screen.displayFingerprint
        harness.manager.configurationStore.save(configuration)
        // With the master gate off the reset commits synchronously and builds no web view.
        harness.manager.wallpapersGloballyEnabled = false

        harness.manager.resetDisplaySettings(for: harness.screen)

        let reset = harness.manager.getConfiguration(for: harness.screen)
        guard case let .html(_, active)? = reset?.activeWallpaper else {
            Issue.record("The reset dropped the web wallpaper")
            return
        }
        #expect(active.originKind == .workshopImport)
        #expect(active.requiresNetworkIsolation)
        #expect(reset?.savedHTMLConfig?.originKind == .workshopImport)
        // Control: the page's own settings are still reset.
        #expect(active.customCSS == nil)
    }

    @Test("Reset Display Settings is one undo step, and undoing it puts back the whole configuration it replaced", .timeLimit(.minutes(1)))
    func resetDisplaySettingsUndoes() async throws {
        let harness = Harness()
        defer { harness.close() }
        // With the master gate off every commit lands synchronously and builds no web view.
        harness.manager.wallpapersGloballyEnabled = false
        var configuration = try #require(harness.manager.getConfiguration(for: harness.screen))
        configuration.shufflePlaylist = true
        configuration.playbackSpeed = 1.5
        harness.manager.configurationStore.save(configuration)
        let before = try #require(harness.manager.getConfiguration(for: harness.screen))
        let bookmarks = BookmarkStore(persistence: DeferredBookmarkPersistence())
        let undo = EditDeskUndoStack(
            manager: harness.manager,
            router: ApplyRouter(manager: harness.manager, bookmarks: bookmarks, sceneCapable: false),
            bookmarks: bookmarks
        )
        let toasts = EditDeskToastCenter()

        DisplayDetailHost.resetDisplaySettings(for: harness.screen, manager: harness.manager, undo: undo, toasts: toasts)
        #expect(harness.manager.getConfiguration(for: harness.screen)?.shufflePlaylist == false)
        let deadline = ContinuousClock.now + .seconds(2)
        while undo.undoSteps.isEmpty, ContinuousClock.now < deadline {
            await Task.yield()
        }
        #expect(undo.undoSteps.map(\.action) == [.resetDisplaySettings])
        #expect(toasts.toasts.last?.undoStepID == undo.undoSteps.last?.id)

        let outcome = try #require(await undo.undo())
        #expect(outcome.restored == [harness.screen.name])
        #expect(harness.manager.getConfiguration(for: harness.screen) == before)
    }

    @Test("The overlay editor reads the applied wallpaper while another candidate is being inspected")
    func overlayUsesAppliedConfiguration() throws {
        let harness = Harness()
        defer { harness.close() }
        let manager = harness.manager
        let screen = harness.screen
        let applied = try #require(manager.getConfiguration(for: screen))
        var candidate = applied
        candidate.muted.toggle()
        let attempt = manager.wallpaperLoads.begin(for: screen, title: "Candidate")
        manager.wallpaperLoads.update(attempt, for: screen) { $0.configuration = candidate }
        try #require(manager.inspectedWallpaperAttempt(for: screen)?.configuration == candidate)

        let store = OverlayEditorScreenStore(manager: manager)
        let identity = try #require(store.displays.first)
        #expect(store.read(identity)?.configuration == applied)
    }

    @MainActor
    private final class Harness {
        let screen = Screen(nsScreen: DetailHostTestScreen())
        let manager: ScreenManager

        init() {
            let state = ScreenManagerFixtureState()
            manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
                restoreSavedWallpapers: false, startAutomation: false,
                powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
                playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
                configurationStore: WallpaperConfigurationStore(persistence: state), userPauseState: state,
                featureCatalog: FeatureCatalog(capabilities: .lite), originReconciler: PreservingOriginReconciler()
            ))
            var configuration = ScreenConfiguration(
                screenID: screen.id, wallpaper: .html(source: .inline("Test"), config: .default)
            )
            configuration.displayFingerprint = screen.displayFingerprint
            configuration.muted = true
            manager.configurationStore.save(configuration)
        }

        func close() {
            manager.tearDownForTermination()
        }
    }
}

private final class DetailHostTestScreen: NSScreen {
    override var frame: NSRect {
        NSRect(x: 0, y: 0, width: 800, height: 600)
    }

    override var visibleFrame: NSRect {
        frame
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [NSDeviceDescriptionKey("NSScreenNumber"): UInt32(0xED3B_0001)]
    }

    override var localizedName: String {
        "Detail host test"
    }

    /// `getScreenRefreshRate` falls back to this; AppKit traps when a `init()`-built screen is asked.
    override var maximumFramesPerSecond: Int {
        60
    }
}
