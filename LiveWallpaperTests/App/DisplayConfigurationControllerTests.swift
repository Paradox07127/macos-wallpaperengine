import AppKit
import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Display configuration commands")
@MainActor
struct DisplayConfigurationControllerTests {
    @Test("Intent invalidates before revision and one deferred notification observes the committed value")
    func commitOrderAndOneNotification() async throws {
        let persistence = ConfigurationMemory()
        let store = WallpaperConfigurationStore(persistence: persistence)
        let center = NotificationCenter()
        let events = Events()
        let screenID: CGDirectDisplayID = 201
        persistence.onSave = { _ in events.values.append("persist:\(store.revision(for: screenID))") }
        let controller = DisplayConfigurationController(
            store: store, bookmarkDisplayNameCache: BookmarkDisplayNameCache(),
            releaseRuntimeSession: { _ in }, notifyWallpaperSessionChanged: {},
            advanceSceneMutationIntent: { id in events.values.append("intent:\(store.revision(for: id))") },
            notificationCenter: center
        )
        let token = center.addObserver(forName: .wallpaperConfigurationDidChange, object: nil, queue: nil) { notification in
            guard let id = notification.userInfo?["screenID"] as? CGDirectDisplayID else { return }
            MainActor.assumeIsolated {
                events.values.append("notify:\(store.revision(for: id))")
                events.notifications += 1
                events.notifiedVolumes.append(store.get(for: id)?.videoVolume)
            }
        }
        defer { center.removeObserver(token) }
        var config = ScreenConfiguration(screenID: screenID, wallpaper: .html(source: .inline("a"), config: .default))
        config.videoVolume = 0.37
        makePlayback(store: store, commands: controller).save(config)
        #expect(events.values == ["intent:0", "persist:1"])
        try await settleNotifications(events, expected: 1)
        #expect(events.values == ["intent:0", "persist:1", "notify:1"])
        #expect(events.notifiedVolumes == [0.37])
        #expect(persistence.saves == 1)
    }

    #if !LITE_BUILD

    @Test("Scene span audio and fit edits reach a disconnected member's stored configuration")
    func sceneSpanEditsReachDisconnectedMember() throws {
        let displays = (0 ..< 2).map { index -> Screen in
            let screen = SpanAudioTestScreen()
            screen.index = index
            return Screen(nsScreen: screen)
        }
        let descriptor = SceneDescriptor(workshopID: "span-offline", cacheRelativePath: "wpe-cache/span-offline", entryFile: "scene.json", capabilityTier: .imageOnly)
        let groupID = UUID()
        let persistence = ConfigurationMemory()
        persistence.values = displays.map { screen in
            var configuration = ScreenConfiguration(screenID: screen.id, wallpaper: .scene(descriptor))
            configuration.displayFingerprint = screen.displayFingerprint
            configuration.sceneSpanGroupID = groupID
            configuration.muted = false
            configuration.videoVolume = 0.25
            configuration.fitMode = .aspectFill
            return configuration
        }
        let store = WallpaperConfigurationStore(persistence: persistence)
        _ = store.loadAll()
        let playback = makePlayback(store: store, commands: DisplayConfigurationTestSupport.commands(for: store), screens: [displays[0]])
        playback.updateMuted(true, for: displays[0])
        playback.updateVideoVolume(0.75, for: displays[0])
        playback.updateSceneFitMode(.aspectFit, for: displays[0])
        let offline = try #require(store.get(for: displays[1].id))
        #expect(offline.muted)
        #expect(offline.videoVolume == 0.75)
        #expect(offline.fitMode == .aspectFit)
    }
    #endif

    private func makePlayback(store: WallpaperConfigurationStore, commands: any DisplayConfigurationCommitting, screens: [Screen] = []) -> PlaybackCoordinator {
        PlaybackCoordinator(
            configurationStore: store, configurationCommands: commands,
            playableVideoLoader: FakePlayableVideoLoader(),
            applyPolicy: { _ in }, applyVideoEffects: { _, _ in },
            refreshRateLookup: { _ in 60 }, screensProvider: { screens },
            markSessionStateChanged: {}, releaseRuntimeSession: { _ in },
            notifyWallpaperSessionChanged: {}, originReconciler: PreservingOriginReconciler()
        )
    }

    private func settleNotifications(_ events: Events, expected: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(1)
        while events.notifications < expected, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        try await Task.sleep(for: .milliseconds(10))
        #expect(events.notifications == expected)
    }
}

@MainActor
private final class Events {
    var values: [String] = []
    var notifications = 0
    var notifiedVolumes: [Double?] = []
}

@MainActor
private final class ConfigurationMemory: ScreenConfigurationPersisting {
    var values: [ScreenConfiguration] = []
    var saves = 0
    var removes = 0
    var onSave: ((ScreenConfiguration) -> Void)?
    func getConfiguration(for screenID: CGDirectDisplayID) -> ScreenConfiguration? {
        values.first { $0.screenID == screenID }
    }

    func saveConfiguration(_ configuration: ScreenConfiguration) {
        values.removeAll { $0.screenID == configuration.screenID }
        values.append(configuration)
        saves += 1
        onSave?(configuration)
    }

    func cleanSettingsForScreen(_ screenID: CGDirectDisplayID) {
        values.removeAll { $0.screenID == screenID }
        removes += 1
    }

    func loadConfigurations() -> [ScreenConfiguration] {
        values
    }

    func replaceAllConfigurations(_ configurations: [ScreenConfiguration]) {
        values = configurations
    }
}

private final class SpanAudioTestScreen: NSScreen {
    var index = 0
    override var frame: NSRect {
        NSRect(x: index * 800, y: 0, width: 800, height: 600)
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [:]
    }

    override var localizedName: String {
        "Span audio test \(index)"
    }

    override var debugDescription: String {
        localizedName
    }
}
