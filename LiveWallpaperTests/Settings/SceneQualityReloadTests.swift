#if !LITE_BUILD
import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Scene quality changes reload only scene wallpapers", .serialized)
struct SceneQualityReloadTests {
    @Test("A video wallpaper keeps its player when scene quality changes")
    func videoWallpaperKeepsItsPlayer() throws {
        SettingsManager.shared.cleanAllSettings(applyLoginSetting: false)
        defer { SettingsManager.shared.cleanAllSettings(applyLoginSetting: false) }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveWallpaper-scene-quality-\(UUID().uuidString).mp4")
        try Data([0x00, 0x01]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let unresolvableBookmark = Data([0x01])

        let screen = Screen(nsScreen: SceneQualityTestNSScreen())
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        defer {
            manager.tearDownForTermination()
            screen.resetRuntimeSession()
            manager.configurationStore.remove(for: screen.id)
        }
        var configuration = ScreenConfiguration(screenID: screen.id, videoBookmarkData: unresolvableBookmark)
        configuration.displayFingerprint = screen.displayFingerprint
        manager.saveConfiguration(configuration)
        let player = WallpaperVideoPlayer(url: url, frame: screen.frame, loadImmediately: false)
        screen.installRuntimeSession(VideoWallpaperSession(player: player))

        manager.reloadSceneWallpapers()

        #expect(screen.videoPlayer === player, "a scene quality change reloaded the video wallpaper")
        #expect(manager.getConfiguration(for: screen) != nil, "a scene quality change re-resolved the video wallpaper's bookmark")
    }
}

private final class SceneQualityTestNSScreen: NSScreen {
    override var frame: NSRect {
        NSRect(x: 0, y: 0, width: 800, height: 600)
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [NSDeviceDescriptionKey("NSScreenNumber"): UInt32(0x4E5E_7C02)]
    }

    override var localizedName: String {
        "Scene Quality Reload Test"
    }
}
#endif
