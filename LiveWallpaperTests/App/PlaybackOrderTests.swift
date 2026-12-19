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

    private func withPlaylist(
        entries: Int, configure: (inout ScreenConfiguration) -> Void = { _ in },
        _ body: (WallpaperControlBridge, Screen, ScreenManager) -> Void
    ) {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for test")
            return
        }
        let screen = Screen(nsScreen: nsScreen)
        let originalConfigurations = SettingsManager.shared.loadConfigurations()
        var config = ScreenConfiguration(screenID: screen.id, wallpaper: .video(bookmarkData: Data([0x01])))
        config.wallpaperMode = .playlist
        config.wallpaperQueue = (0 ..< entries).map { Self.entry(UInt8($0 + 1)) }
        configure(&config)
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
        body(WallpaperControlBridge(manager: manager), screen, manager)
    }

    @Test("Each press moves to the next order and the fourth comes back to in order")
    func cycles() {
        withPlaylist(entries: 2) { bridge, screen, _ in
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
        withPlaylist(entries: 1) { bridge, screen, _ in
            #expect(bridge.controlState(for: screen.id)?.order == nil)
        }
    }

    @Test("The widget names the video on the display, not the one saved before the playlist moved on")
    func namesTheShownVideo() {
        let saved = Data([0x01])
        let shown = Data([0x02])
        withPlaylist(entries: 2, configure: { config in
            config.activeWallpaper = .video(bookmarkData: shown)
            config.playlistCursorIndex = 1
        }, { bridge, screen, manager in
            manager.wallpapersGloballyEnabled = false
            manager.recordBookmarkDisplayName(saved, name: "Saved")
            manager.recordBookmarkDisplayName(shown, name: "Shown")
            #expect(bridge.controlState(for: screen.id)?.wallpaperName == "Shown")
        })
    }

    @Test("A list that does not loop shows no countdown once it reaches its last entry", arguments: [0, 1])
    func noCountdownAtTheEndOfANonLoopingList(cursor: Int) {
        withPlaylist(entries: 2, configure: { config in
            config.playlistLoops = false
            config.playlistCursorIndex = cursor
        }, { bridge, screen, manager in
            manager.automationCoordinator.start(
                screenProvider: { [screen] },
                configurationProvider: { _ in manager.getConfiguration(for: screen) },
                scheduleHandler: { _ in },
                playlistHandler: { _ in },
                runInitialScheduleCheck: false
            )
            defer { manager.automationCoordinator.stop() }
            let state = bridge.controlState(for: screen.id)
            #expect((state?.rotation == nil) == (cursor == 1))
            #expect(state?.hasNext == true, "Next was disabled although pressing it wraps to the first entry")
        })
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
        while coordinator.rotationInterval(for: 61, configuration: shuffling) == nil {
            await Task.yield()
        }
        #expect(coordinator.rotationInterval(for: 62, configuration: manual) == nil)
    }

    private struct TickedRotation {
        let coordinator: WallpaperAutomationCoordinator
        let firstTick: Date
    }

    private func startTicked(
        screenID: UInt32, configuration: @escaping @MainActor () -> ScreenConfiguration
    ) async -> TickedRotation {
        let screen = makeScreen(id: screenID)
        let ticks = AsyncStream<Date>.makeStream()
        let coordinator = WallpaperAutomationCoordinator(tickStreamFactory: { ticks.stream })
        coordinator.start(
            screenProvider: { [screen] },
            configurationProvider: { _ in configuration() },
            scheduleHandler: { _ in },
            playlistHandler: { _ in },
            runInitialScheduleCheck: false
        )
        let firstTick = Date(timeIntervalSince1970: 1000)
        ticks.continuation.yield(firstTick)
        while coordinator.currentTime != firstTick {
            await Task.yield()
        }
        return TickedRotation(coordinator: coordinator, firstTick: firstTick)
    }

    private static func playlist(screenID: UInt32, minutes: Int) -> ScreenConfiguration {
        ScreenConfiguration(
            screenID: screenID, videoBookmarkData: Data([0x01]), playlistBookmarks: [Data([0x02])], playlistRotationMinutes: minutes
        )
    }

    @Test("A manual apply restarts the countdown before the next tick", .timeLimit(.minutes(1)))
    func manualApplyRestartsCountdownAtOnce() async {
        let configuration = Self.playlist(screenID: 63, minutes: 30)
        let started = await startTicked(screenID: 63) { configuration }
        defer { started.coordinator.stop() }
        let applied = started.firstTick.addingTimeInterval(10 * 60)

        started.coordinator.resetRotationClock(for: 63, at: applied)

        #expect(
            started.coordinator.rotationInterval(for: 63, configuration: configuration, at: applied.addingTimeInterval(1))
                == DateInterval(start: applied, duration: 30 * 60)
        )
    }

    @Test("A new interval shows in the countdown before the next tick", .timeLimit(.minutes(1)))
    func newIntervalShowsAtOnce() async {
        var configuration = Self.playlist(screenID: 64, minutes: 30)
        let started = await startTicked(screenID: 64) { configuration }
        defer { started.coordinator.stop() }
        let changed = started.firstTick.addingTimeInterval(5 * 60)

        configuration.playlistRotationMinutes = 10

        #expect(
            started.coordinator.rotationInterval(for: 64, configuration: configuration, at: changed)
                == DateInterval(start: changed, duration: 10 * 60)
        )
    }

    @Test("The countdown shown after a change ends on the tick that switches", .timeLimit(.minutes(1)))
    func countdownEndsOnTheSwitchingTick() async throws {
        var configuration = Self.playlist(screenID: 66, minutes: 30)
        var switches = 0
        let screen = makeScreen(id: 66)
        let ticks = AsyncStream<Date>.makeStream()
        let coordinator = WallpaperAutomationCoordinator(tickStreamFactory: { ticks.stream })
        coordinator.start(
            screenProvider: { [screen] },
            configurationProvider: { _ in configuration },
            scheduleHandler: { _ in },
            playlistHandler: { _ in switches += 1 },
            runInitialScheduleCheck: false
        )
        defer { coordinator.stop() }
        func tick(_ now: Date) async {
            ticks.continuation.yield(now)
            while coordinator.currentTime != now {
                await Task.yield()
            }
        }
        let start = Date(timeIntervalSince1970: 1000)
        await tick(start)
        configuration.playlistRotationMinutes = 10
        let end = try #require(coordinator.rotationInterval(for: 66, configuration: configuration, at: start.addingTimeInterval(20))?.end)

        await tick(start.addingTimeInterval(60))
        await tick(end.addingTimeInterval(-0.5))
        let beforeEnd = switches
        await tick(end)

        #expect(beforeEnd == 0)
        #expect(switches == 1)
    }

    @Test("Switching to manual removes the countdown before the next tick", .timeLimit(.minutes(1)))
    func manualOrderRemovesCountdownAtOnce() async {
        var configuration = Self.playlist(screenID: 65, minutes: 30)
        let started = await startTicked(screenID: 65) { configuration }
        defer { started.coordinator.stop() }

        configuration.playlistAutoAdvance = false

        #expect(started.coordinator.rotationInterval(for: 65, configuration: configuration) == nil)
    }
}
