import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Rebuilding pages of an origin while a video pick validates", .serialized)
struct OriginReloadVideoPickTests {
    @Test("A video pick still validating is left to finish when the stored page's origin is rebuilt", .timeLimit(.minutes(1)))
    func validatingVideoPickSurvivesOriginReload() async throws {
        let display = try #require(NSScreen.screens.first)
        let screen = Screen(nsScreen: display)
        let pageURL = try #require(URL(string: "https://origin-reload-video-pick-\(UUID().uuidString).example.com/"))
        let origin = try #require(TrustedHTMLOrigin(url: pageURL))
        let state = ScreenManagerFixtureState()
        state.replaceAllConfigurations([
            ScreenConfiguration(screenID: screen.id, wallpaper: .html(source: .url(pageURL), config: .default)),
        ])
        let loader = FakePlayableVideoLoader(suspendsValidation: true)
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: loader,
            displayRegistry: FakeDisplayRegistry(screens: [screen], nsScreensByID: [screen.id: display]),
            configurationStore: WallpaperConfigurationStore(persistence: state), globalSettings: state,
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        defer {
            manager.tearDownForTermination()
            screen.resetRuntimeSession()
            Task { await loader.resumeAllValidations() }
        }
        manager.wallpapersGloballyEnabled = true
        let video = FileManager.default.temporaryDirectory.appendingPathComponent("origin-reload-pick-\(UUID().uuidString).mp4")

        manager.setVideo(url: video, bookmarkData: Data([0x61]), for: screen)
        while await loader.pendingValidationCount == 0 {
            await Task.yield()
        }
        manager.reloadHTMLWallpapers(servedFrom: origin)
        await loader.resumeAllValidations()
        let deadline = ContinuousClock.now + .seconds(5)
        while await loader.completedValidationCount == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(await loader.completedValidationCount == 1, "rebuilding the stored page cancelled a video pick that was still validating")
    }
}
