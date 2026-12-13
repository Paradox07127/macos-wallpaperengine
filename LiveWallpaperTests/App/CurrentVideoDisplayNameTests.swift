import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Current video display name", .serialized)
@MainActor
struct CurrentVideoDisplayNameTests {
    @Test("A negative playlist cursor from a malformed configuration falls back to the saved video")
    func negativeCursorFallsBack() {
        let nsScreen = CursorTestScreen()
        let screen = Screen(nsScreen: nsScreen)
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .lite), originReconciler: PreservingOriginReconciler()
        ))
        defer {
            manager.tearDownForTermination()
            manager.configurationStore.remove(for: screen.id)
        }
        let saved = Data([0xC1])
        var configuration = ScreenConfiguration(screenID: screen.id, wallpaper: .video(bookmarkData: saved))
        configuration.displayFingerprint = screen.displayFingerprint
        configuration.savedVideoBookmarkData = saved
        configuration.playlistBookmarks = [Data([0xC2])]
        configuration.playlistCursorIndex = -1
        manager.saveConfiguration(configuration)
        manager.recordBookmarkDisplayName(saved, name: "Saved")

        #expect(manager.currentVideoDisplayName(for: screen) == "Saved")
    }
}

private final class CursorTestScreen: NSScreen {
    override var frame: NSRect {
        NSRect(x: 0, y: 0, width: 800, height: 600)
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [NSDeviceDescriptionKey("NSScreenNumber"): UInt32(0xEDFA_00C1)]
    }

    override var localizedName: String {
        "Cursor test"
    }

    override var maximumFramesPerSecond: Int {
        60
    }
}
