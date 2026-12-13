#if DEBUG
import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("QA control plane screen identity", .serialized)
@MainActor
struct QAControlPlaneScreenIdentityTests {
    @Test("Explicit playback repeats preserve intent instead of toggling")
    func explicitPlaybackIsIdempotent() async throws {
        let fixture = Fixture()
        defer { fixture.manager.tearDownForTermination() }
        let arguments = #"{"screenID":\#(fixture.screen.id),"playing":false}"#
        for _ in 0 ..< 2 {
            #expect(try await fixture.call("playback.set", arguments: arguments)["ok"] as? Bool == true)
        }
        #expect(!fixture.session.userIntendsToPlay)
        #expect(fixture.session.toggleCount == 1)
        let play = #"{"screenID":\#(fixture.screen.id),"playing":true}"#
        for _ in 0 ..< 2 {
            _ = try await fixture.call("playback.set", arguments: play)
        }
        #expect(fixture.session.userIntendsToPlay)
        #expect(fixture.session.toggleCount == 2)
        #expect(try await fixture.call("playback.set", arguments: #"{"screenID":\#(fixture.screen.id),"playing":1}"#)["ok"] as? Bool == false)
        #expect(fixture.session.toggleCount == 2)
    }

    @MainActor
    private struct Fixture {
        let screen = Screen(nsScreen: QATestScreen())
        let session = QAPlaybackSession()
        let manager: ScreenManager
        let control: QAControlPlane

        init() {
            manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
                restoreSavedWallpapers: false, startAutomation: false,
                powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
                playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
                featureCatalog: FeatureCatalog(capabilities: .lite), originReconciler: PreservingOriginReconciler()
            ))
            screen.installRuntimeSession(session)
            control = QAControlPlane(screenManager: manager)
        }

        func call(_ tool: String, arguments: String) async throws -> [String: Any] {
            let response = await control.respond(to: #"{"tool":"\#(tool)","arguments":\#(arguments)}"#)
            return try #require(JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])
        }
    }
}

@Suite("QA control plane active wallpaper window", .serialized)
@MainActor
struct QAControlPlaneWindowObservationTests {
    @Test("A video candidate is not observed until committed, for file and package sources",
          arguments: [false, true])
    func videoWindowRequiresCommittedSession(packaged: Bool) async throws {
        let fixture = Fixture()
        defer { fixture.manager.tearDownForTermination() }
        let player = fixture.makePlayer(packaged: packaged)
        let session = VideoWallpaperSession(player: player)
        defer { session.cleanup() }
        let window = VideoWallpaperWindow(frame: fixture.screen.frame)
        player.installPlaybackWindowForTesting(window)

        try await fixture.expectWindow(nil)
        fixture.screen.installRuntimeSession(session)
        try await fixture.expectWindow(window)
        #expect(session.wallpaperWindow == nil)
        #expect(fixture.screen.activeWallpaperWindow == nil, "QA must not change the non-video UI contract")

        session.setTransitionHold(true)
        try await fixture.expectWindow(window)
        session.setTransitionHold(false)
        try await fixture.expectWindow(window)
    }

    @MainActor
    private struct Fixture {
        let screen: Screen
        let manager: ScreenManager
        let control: QAControlPlane

        init() {
            let nsScreen = QATestScreen()
            nsScreen.displayID = 0xEDFA_009B
            screen = Screen(nsScreen: nsScreen)
            manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
                restoreSavedWallpapers: false, startAutomation: false,
                powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
                playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
                featureCatalog: FeatureCatalog(capabilities: .lite), originReconciler: PreservingOriginReconciler()
            ))
            control = QAControlPlane(screenManager: manager)
        }

        func makePlayer(packaged: Bool = false) -> WallpaperVideoPlayer {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("qa-window-\(UUID().uuidString).\(packaged ? "pkg" : "mp4")")
            return WallpaperVideoPlayer(
                url: url, frame: screen.frame,
                packageEntryName: packaged ? "videos/background.mp4" : nil,
                startsHidden: true, loadImmediately: false
            )
        }

        func expectWindow(_ window: NSWindow?) async throws {
            let response = await control.respond(to: #"{"tool":"state.dump","arguments":{}}"#)
            let envelope = try #require(JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])
            #expect(envelope["ok"] as? Bool == true)
            let result = try #require(envelope["result"] as? [String: Any])
            let screens = try #require(result["screens"] as? [[String: Any]])
            let entry = try #require(screens.first(where: { ($0["screenID"] as? NSNumber)?.uint32Value == screen.id }))
            #expect(entry["hasActiveWindow"] as? Bool == (window != nil))
            if let window {
                #expect(entry["wallpaperWindowNumber"] as? Int == window.windowNumber)
            } else {
                #expect(entry["wallpaperWindowNumber"] is NSNull)
            }
        }
    }
}

#if !LITE_BUILD
@Suite("QA control plane scene property patch", .serialized)
@MainActor
struct QAControlPlaneScenePatchTests {
    /// A snapshot left on a descriptor with no preset is not a layer the renderer reads, so it must not absorb the edit.
    @Test("A patch that rebuilds the scene reports accepted, not applied", .timeLimit(.minutes(1)), arguments: [
        [:], ["gain": WallpaperEngineProjectPropertyValue.number(0.5)],
    ])
    func rebuildIsAccepted(orphanSnapshot: [String: WallpaperEngineProjectPropertyValue]) async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("qa-scene-patch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let project = #"{"general":{"properties":{"gain":{"type":"slider","text":"Gain","value":0,"min":0,"max":1,"order":0}}}}"#
        try Data(project.utf8).write(to: folder.appendingPathComponent("project.json"))

        let nsScreen = QATestScreen()
        nsScreen.displayID = 0xEDFA_009A
        let screen = Screen(nsScreen: nsScreen)
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .pro), originReconciler: PreservingOriginReconciler()
        ))
        defer {
            manager.tearDownForTermination()
            manager.configurationStore.remove(for: screen.id)
        }
        manager.wallpapersGloballyEnabled = true
        let descriptor = SceneDescriptor(
            workshopID: "qa-scene-patch", cacheRelativePath: "wpe-cache/qa-scene-patch-\(UUID().uuidString)",
            entryFile: "scene.json", capabilityTier: .imageOnly, presetSnapshot: orphanSnapshot
        )
        var configuration = ScreenConfiguration(screenID: screen.id, wallpaper: .scene(descriptor))
        configuration.displayFingerprint = screen.displayFingerprint
        configuration.wpeOrigin = try WPEOrigin(
            workshopID: "qa-scene-patch", title: "QA patch", originalType: .scene,
            sourceFolderBookmark: #require(ResourceUtilities.createBookmark(for: folder)),
            cacheRelativePath: nil, previewFileName: nil
        )
        manager.saveConfiguration(configuration)

        let control = QAControlPlane(screenManager: manager)
        let response = await control.respond(
            to: #"{"tool":"scene.properties.patch","arguments":{"screenID":\#(screen.id),"values":{"gain":0.5}}}"#
        )
        let envelope = try #require(JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])
        #expect(envelope["ok"] as? Bool == true, "\(response)")
        let result = try #require(envelope["result"] as? [String: Any])
        #expect(result["status"] as? String == "accepted")
    }
}
#endif

@MainActor
private final class QAPlaybackSession: WallpaperPlaybackControllable {
    let wallpaperType = WallpaperType.video
    let summary = WallpaperSessionSummary.notConfigured
    let videoPlayer: WallpaperVideoPlayer? = nil
    let wallpaperWindow: NSWindow? = nil
    var userIntendsToPlay = true
    var isPlaying: Bool {
        userIntendsToPlay
    }

    private(set) var toggleCount = 0

    func play() {
        userIntendsToPlay = true; toggleCount += 1
    }

    func pause() {
        userIntendsToPlay = false; toggleCount += 1
    }

    func show() {}
    func applyPerformanceProfile(_: WallpaperPerformanceProfile) {}
    func updateFrame(to _: CGRect) {}
    func cleanup() {}
    func prepareForDisplay(timeout _: Duration) async -> WallpaperPreparationResult {
        .ready
    }
}

private final class QATestScreen: NSScreen {
    var displayID: UInt32 = 0xEDFA_0099

    override var frame: NSRect {
        NSRect(x: 0, y: 0, width: 800, height: 600)
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [NSDeviceDescriptionKey("NSScreenNumber"): displayID]
    }

    override var localizedName: String {
        "QA identity test"
    }

    override var maximumFramesPerSecond: Int {
        60
    }
}
#endif
