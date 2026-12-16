import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Playlist playback order reads and cycles the two stored flags")
struct PlaybackOrderTests {
    private static func config(shuffle: Bool, autoAdvance: Bool) -> ScreenConfiguration {
        var config = ScreenConfiguration(screenID: 1, wallpaper: .video(bookmarkData: Data([0x01])))
        config.shufflePlaylist = shuffle
        config.playlistAutoAdvance = autoAdvance
        return config
    }

    @Test("Auto advance off reads as manual whatever the shuffle flag", arguments: [
        (false, true, PlaybackOrder.sequential),
        (true, true, .shuffled),
        (false, false, .manual),
        (true, false, .manual),
    ])
    func reads(shuffle: Bool, autoAdvance: Bool, expected: PlaybackOrder) {
        #expect(PlaybackOrder(Self.config(shuffle: shuffle, autoAdvance: autoAdvance)) == expected)
    }

    @Test("Cycling visits sequential, shuffled, manual and comes back")
    func cycles() {
        #expect(PlaybackOrder.sequential.next == .shuffled)
        #expect(PlaybackOrder.shuffled.next == .manual)
        #expect(PlaybackOrder.manual.next == .sequential)
    }
}

@MainActor
@Suite("Wallpaper controls cycle a display's playlist order", .serialized)
struct WallpaperControlOrderTests {
    private static func entry(_ byte: UInt8) -> WallpaperQueueEntry {
        WallpaperQueueEntry(title: "Entry \(byte)", content: .video(bookmarkData: Data([byte])))
    }

    private func withPlaylist(entries: Int, _ body: (WallpaperControlBridge, Screen) -> Void) {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for test")
            return
        }
        let screen = Screen(nsScreen: nsScreen)
        let originalConfigurations = SettingsManager.shared.loadConfigurations()
        var config = ScreenConfiguration(screenID: screen.id, wallpaper: .video(bookmarkData: Data([0x01])))
        config.wallpaperMode = .playlist
        config.wallpaperQueue = (0 ..< entries).map { Self.entry(UInt8($0 + 1)) }
        SettingsManager.shared.replaceAllConfigurations([config])
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(),
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        manager.screens = [screen]
        defer {
            manager.tearDownForTermination()
            SettingsManager.shared.replaceAllConfigurations(originalConfigurations)
        }
        body(WallpaperControlBridge(manager: manager), screen)
    }

    @Test("Each press moves to the next order and the fourth comes back to in order")
    func cycles() {
        withPlaylist(entries: 2) { bridge, screen in
            var seen = [bridge.controlState(for: screen.id)?.order]
            for _ in 0 ..< 3 {
                bridge.perform(.cyclePlaybackOrder, on: screen.id)
                seen.append(bridge.controlState(for: screen.id)?.order)
            }
            #expect(seen == [.sequential, .shuffled, .manual, .sequential])
        }
    }

    @Test("A one-entry playlist has no order to show or change")
    func singleEntryHasNoOrder() {
        withPlaylist(entries: 1) { bridge, screen in
            #expect(bridge.controlState(for: screen.id)?.order == nil)
        }
    }
}

private final class RotationTestNSScreen: NSScreen {
    var displayID: UInt32 = 1
    override var frame: NSRect {
        NSRect(x: CGFloat(displayID) * 800, y: 0, width: 800, height: 600)
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [NSDeviceDescriptionKey("NSScreenNumber"): displayID]
    }

    override var localizedName: String {
        "Rotation Test"
    }
}

@MainActor
@Suite("Rotation countdown")
struct WallpaperRotationIntervalTests {
    private func makeScreen(id: UInt32) -> Screen {
        let nsScreen = RotationTestNSScreen()
        nsScreen.displayID = id
        return Screen(nsScreen: nsScreen)
    }

    @Test("A display that never switches on its own has no countdown while another display keeps automation running",
          .timeLimit(.minutes(1)), arguments: [false, true])
    func noCountdownWithoutRotation(alignsToClock: Bool) async {
        let screens = [makeScreen(id: 61), makeScreen(id: 62)]
        var shuffling = ScreenConfiguration(screenID: 61, wallpaper: .video(bookmarkData: Data([0x01])))
        shuffling.wallpaperMode = .libraryShuffle
        shuffling.libraryShuffleRotationMinutes = 30
        var manual = ScreenConfiguration(screenID: 62, wallpaper: .video(bookmarkData: Data([0x02])))
        manual.wallpaperMode = .playlist
        manual.playlistAutoAdvance = false
        manual.playlistAlignsToClock = alignsToClock
        let configurations = [CGDirectDisplayID(61): shuffling, 62: manual]
        let coordinator = WallpaperAutomationCoordinator()
        coordinator.start(
            screenProvider: { screens },
            configurationProvider: { configurations[$0] },
            scheduleHandler: { _ in },
            playlistHandler: { _ in },
            runInitialScheduleCheck: false
        )
        defer { coordinator.stop() }
        while coordinator.rotationInterval(for: 61) == nil {
            await Task.yield()
        }
        #expect(coordinator.rotationInterval(for: 62) == nil)
    }
}
