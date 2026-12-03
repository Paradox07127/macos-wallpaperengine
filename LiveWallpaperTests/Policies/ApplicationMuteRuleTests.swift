import AppKit
import Foundation
@testable import LiveWallpaper
@testable import LiveWallpaperCore
import Testing

@MainActor
@Suite("Application mute rules")
struct ApplicationMuteRuleTests {
    private static let muteRule = ApplicationPerformanceRule(
        bundleID: "com.example.call", displayName: "Call", trigger: .muteWhileFrontmost
    )

    @Test("A mute rule mutes only while its app is frontmost and never pauses")
    func muteRuleFollowsFrontmost() {
        let matched = ApplicationPerformanceRuleEngine.evaluate(
            frontmostBundleID: "com.example.call", rules: [Self.muteRule], runningBundleIDs: { [] }
        )
        #expect(matched.shouldMuteAudio)
        #expect(!matched.shouldPause)
        let elsewhere = ApplicationPerformanceRuleEngine.evaluate(
            frontmostBundleID: "com.example.other", rules: [Self.muteRule], runningBundleIDs: { [] }
        )
        #expect(!elsewhere.shouldMuteAudio)
    }

    @Test("A matching pause rule wins over a matching mute rule")
    func pauseWinsOverMute() {
        let rules = [
            Self.muteRule,
            ApplicationPerformanceRule(bundleID: "com.example.game", displayName: "Game", trigger: .running),
        ]
        let result = ApplicationPerformanceRuleEngine.evaluate(
            frontmostBundleID: "com.example.call", rules: rules, runningBundleIDs: { ["com.example.game"] }
        )
        #expect(result.shouldPause)
        #expect(!result.shouldMuteAudio)
    }

    @Test("Rule mute silences a video wallpaper and restores the user's audio afterwards", arguments: [false, true])
    func videoMuteRestoresUserAudio(userMuted: Bool) throws {
        let screen = Screen(nsScreen: MuteRuleTestScreen())
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveWallpaper-mute-rule-\(UUID().uuidString).mp4")
        try Data([0x00, 0x01]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        var configuration = ScreenConfiguration(screenID: screen.id, videoBookmarkData: bookmark)
        configuration.displayFingerprint = screen.displayFingerprint
        configuration.muted = userMuted
        configuration.videoVolume = 0.6
        let persistence = MuteRuleConfigurationMemory()
        persistence.values = [configuration]
        let store = WallpaperConfigurationStore(persistence: persistence)
        _ = store.loadAll()
        let player = WallpaperVideoPlayer(url: url, frame: screen.frame, loadImmediately: false)
        screen.installRuntimeSession(VideoWallpaperSession(player: player))
        defer { screen.resetRuntimeSession() }
        let playback = PlaybackCoordinator(
            configurationStore: store, configurationCommands: DisplayConfigurationTestSupport.commands(for: store),
            playableVideoLoader: FakePlayableVideoLoader(),
            applyPolicy: { _ in }, applyVideoEffects: { _, _ in },
            refreshRateLookup: { _ in 60 }, screensProvider: { [screen] },
            markSessionStateChanged: {}, releaseRuntimeSession: { _ in },
            notifyWallpaperSessionChanged: {}, originReconciler: PreservingOriginReconciler()
        )
        playback.syncVideoAudioLeadership()
        #expect(player.isMuted == userMuted)

        playback.setAudioMutedByApplicationRule(true)
        #expect(player.isMuted)
        #expect(player.audioVolume == 0.6)

        playback.setAudioMutedByApplicationRule(false)
        #expect(player.isMuted == userMuted)
        #expect(player.audioVolume == 0.6)
        #expect(store.get(for: screen.id)?.muted == userMuted)
    }

    @Test("Rule mute silences an HTML wallpaper's runtime config without touching the stored one")
    func htmlRuntimeConfigMutedByRule() {
        let screen = Screen(nsScreen: MuteRuleTestScreen())
        let store = WallpaperConfigurationStore(persistence: MuteRuleConfigurationMemory())
        let coordinator = HTMLWallpaperCoordinator(
            configurationStore: store, screensProvider: { [screen] }, saveConfiguration: { store.save($0) },
            restoreWallpaperSession: { _, _, _, beforeCommit in _ = beforeCommit() },
            notifyWallpaperSessionChanged: {}, originReconciler: PreservingOriginReconciler()
        )
        var config = HTMLConfig.default
        config.muteAudio = false
        coordinator.audioMutedByApplicationRule = true
        #expect(coordinator.runtimeConfig(source: .inline("page"), config: config, for: screen).muteAudio)
        coordinator.audioMutedByApplicationRule = false
        #expect(!coordinator.runtimeConfig(source: .inline("page"), config: config, for: screen).muteAudio)
    }
}

@MainActor
private final class MuteRuleConfigurationMemory: ScreenConfigurationPersisting {
    var values: [ScreenConfiguration] = []

    func getConfiguration(for screenID: CGDirectDisplayID) -> ScreenConfiguration? {
        values.first { $0.screenID == screenID }
    }

    func saveConfiguration(_ configuration: ScreenConfiguration) {
        values.removeAll { $0.screenID == configuration.screenID }
        values.append(configuration)
    }

    func cleanSettingsForScreen(_ screenID: CGDirectDisplayID) {
        values.removeAll { $0.screenID == screenID }
    }

    func loadConfigurations() -> [ScreenConfiguration] {
        values
    }

    func replaceAllConfigurations(_ configurations: [ScreenConfiguration]) {
        values = configurations
    }
}

private final class MuteRuleTestScreen: NSScreen {
    override var frame: NSRect {
        NSRect(x: 0, y: 0, width: 800, height: 600)
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [:]
    }

    override var localizedName: String {
        "Mute rule test"
    }
}
