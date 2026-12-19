import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Screen manager writes through its injected stores", .serialized, .timeLimit(.minutes(1)))
struct ScreenManagerStoreWriteTests {
    private let state = ScreenManagerFixtureState()
    private let screen = Screen(nsScreen: StoreWriteTestScreen(displayID: 0xD5C1_0001))
    private let manager: ScreenManager

    init() {
        manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
            configurationStore: WallpaperConfigurationStore(persistence: state), globalSettings: state,
            featureCatalog: FeatureCatalog(capabilities: .lite), originReconciler: PreservingOriginReconciler()
        ))
    }

    @Test("Deleting a library item removes it from the injected settings store")
    func removeImportUsesInjectedStore() {
        defer { manager.tearDownForTermination() }
        let entry = WPEHistoryEntry(
            origin: WPEOrigin(
                workshopID: "870001", title: "Injected", originalType: .video, sourceFolderBookmark: Data([0xCC]),
                cacheRelativePath: "wpe-cache/870001", previewFileName: nil
            ),
            importedAt: Date(timeIntervalSince1970: 5), lastUsedAt: nil
        )
        var settings = GlobalSettings()
        settings.recentWPEImports = [entry]
        state.saveGlobalSettings(settings)
        let removed = manager.removeWPEImport(workshopID: "870001", matchingImportedAt: entry.importedAt)

        #expect(removed, "the delete looked for the item in a different settings store")
        #expect(state.loadGlobalSettings().recentWPEImports.isEmpty)
    }

    @Test("Clearing a scene keeps the display's configuration when the injected store cannot save its settings")
    func clearWaitsForInjectedStore() async {
        defer { manager.tearDownForTermination() }
        state.globalSettingsFlushSucceeds = false
        saveSceneConfiguration()

        manager.clearWallpaperForScreen(screen)
        while state.globalSettingsFlushCount == 0, manager.getConfiguration(for: screen) != nil {
            await Task.yield()
        }

        #expect(state.globalSettingsFlushCount == 1, "the clear flushed a different settings store")
        #expect(manager.getConfiguration(for: screen) != nil, "the clear went ahead although its scene settings were not saved")
        #expect(state.loadGlobalSettings().clearedSceneCustomizations[screen.displayFingerprint]?.count == 1)
    }

    @Test("Clearing a scene finishes once the injected store saved its settings")
    func clearFinishesAfterInjectedStoreSaves() async {
        defer { manager.tearDownForTermination() }
        saveSceneConfiguration()

        manager.clearWallpaperForScreen(screen)
        while manager.getConfiguration(for: screen) != nil {
            await Task.yield()
        }

        #expect(state.globalSettingsFlushCount == 1)
    }

    @Test("Adding only wallpapers the playlist already has writes no configuration")
    func appendingNothingNewWritesNothing() {
        defer { manager.tearDownForTermination() }
        let existing = WallpaperQueueEntry(title: "One", content: .html(source: .inline("1"), config: .default))
        var configuration = ScreenConfiguration(screenID: screen.id, wallpaper: .html(source: .inline("1"), config: .default))
        configuration.displayFingerprint = screen.displayFingerprint
        configuration.wallpaperQueue = [existing]
        manager.configurationStore.save(configuration)
        let revision = manager.configurationStore.revision(for: screen.id)

        let appended = manager.appendToWallpaperQueue(
            [WallpaperQueueEntry(title: "One again", content: .html(source: .inline("1"), config: .default))], for: screen
        )

        #expect(!appended)
        #expect(manager.configurationStore.revision(for: screen.id) == revision, "an append with nothing new saved the configuration")
    }

    private func saveSceneConfiguration() {
        let scene = SceneDescriptor(workshopID: "870002", cacheRelativePath: "870002", entryFile: "scene.json", capabilityTier: .imageOnly)
        var configuration = ScreenConfiguration(screenID: screen.id, wallpaper: .scene(scene))
        configuration.displayFingerprint = screen.displayFingerprint
        manager.configurationStore.save(configuration)
    }
}

private final class StoreWriteTestScreen: NSScreen {
    let displayID: UInt32

    init(displayID: UInt32) {
        self.displayID = displayID
        super.init()
    }

    required init?(coder _: NSCoder) {
        nil
    }

    override var frame: NSRect {
        NSRect(x: 0, y: 0, width: 800, height: 600)
    }

    override var visibleFrame: NSRect {
        frame
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [NSDeviceDescriptionKey("NSScreenNumber"): displayID]
    }

    override var localizedName: String {
        "Store write test"
    }
}
