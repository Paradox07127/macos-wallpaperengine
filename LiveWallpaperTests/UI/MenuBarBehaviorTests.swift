import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("MenuBar shortcut + recents behavior", .serialized)
@MainActor
struct MenuBarBehaviorTests {
    @Test("Mixed playback and a failure on another display remain visible in the menu bar")
    func mixedPlaybackAndFailureAreVisible() {
        #expect(MenuBarWallpaperStatus.resolve(summaries: [Self.summary(.active), Self.summary(.paused)], globallyEnabled: true) == .mixed)
        #expect(MenuBarWallpaperStatus.resolve(summaries: [Self.summary(.active), Self.summary(.error)], globallyEnabled: true) == .error)
        #expect(MenuBarWallpaperStatus.resolve(summaries: [Self.summary(.active)], globallyEnabled: true, hasFailedLoad: true) == .error)
        #expect(MenuBarWallpaperStatus.resolve(summaries: [], globallyEnabled: true, hasFailedLoad: true) == .error)
        #expect(MenuBarWallpaperStatus.resolve(summaries: [], globallyEnabled: true, hasPendingLoad: true) == .loading)
        #expect(MenuBarWallpaperStatus.resolve(summaries: [Self.summary(.active)], globallyEnabled: false) == .off)
        #expect(MenuBarWallpaperStatus.resolve(summaries: [], globallyEnabled: true) == .notConfigured)
        let web = WallpaperSessionSummary(wallpaperType: .html, activity: .active, supportsPlaybackControl: false, subtitle: nil)
        #expect(MenuBarWallpaperStatus.resolve(summaries: [web], globallyEnabled: true) == .visible)
    }

    private static func summary(_ activity: WallpaperSessionActivity) -> WallpaperSessionSummary {
        WallpaperSessionSummary(wallpaperType: .video, activity: activity, supportsPlaybackControl: true, subtitle: nil)
    }

    @Test("An untrusted remote page runs muted whatever its config asks for")
    func untrustedRemotePageRunsMuted() throws {
        let url = try #require(URL(string: "https://shadertoy.com/view/abc"))
        let origin = try #require(TrustedHTMLOrigin(url: url))

        let untrusted = HTMLEffectivePolicy(config: .default, source: .url(url), trustedOrigins: [])
        #expect(untrusted.muted)
        #expect(untrusted.limitedBy == origin)

        let trusted = HTMLEffectivePolicy(config: .default, source: .url(url), trustedOrigins: [origin])
        #expect(trusted.muted == HTMLConfig.default.muteAudio)
        #expect(trusted.limitedBy == nil)
    }

    @Test("The menu-bar volume row reads what an untrusted page actually plays at")
    func menuBarVolumeReadsEffectiveWebAudio() throws {
        let url = try #require(URL(string: "https://shadertoy.com/view/abc"))
        let origin = try #require(TrustedHTMLOrigin(url: url))
        let config = ScreenConfiguration(screenID: 1, wallpaper: .html(source: .url(url), config: .default))

        let untrusted = try #require(MenuBarContent.audioReadout(for: config, trustedOrigins: []))
        #expect(untrusted.level == 0, "the row shows the config's volume while the origin keeps the page muted")
        #expect(untrusted.isLimited)

        let trusted = try #require(MenuBarContent.audioReadout(for: config, trustedOrigins: [origin]))
        #expect(trusted.level == PlaybackControls.audioSliderValue(volume: HTMLConfig.default.audioVolume, muted: false))
        #expect(!trusted.isLimited)
    }

    @Test("The overlays item hides all of one display's overlays and brings each back as it was, keeping its widgets")
    func overlaysItemTogglesThatDisplaysOverlays() throws {
        let screen = try #require(NSScreen.screens.first.map(Screen.init(nsScreen:)))
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            powerMonitor: FakePowerMonitor(),
            fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(),
            displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        defer { manager.tearDownForTermination() }
        let board = MonitorBoardConfiguration(widgets: [MonitorWidgetPlacement(kind: .cpu, size: .small)])
        manager.setMonitorOverlayBoard(board, for: screen)
        manager.setMonitorOverlayEnabled(true, for: screen)
        var clock = manager.monitorOverlay(for: screen).clock
        clock.enabled = true
        manager.setClockOverlay(clock, for: screen)
        var music = manager.monitorOverlay(for: screen).music
        music.enabled = false
        manager.setMusicOverlay(music, for: screen)

        MenuBarContent.toggleOverlays(on: screen, in: manager)
        let hidden = manager.monitorOverlay(for: screen)
        #expect(!hidden.enabled && !hidden.clock.enabled && !hidden.music.enabled)
        #expect(hidden.board == board)

        MenuBarContent.toggleOverlays(on: screen, in: manager)
        let shown = manager.monitorOverlay(for: screen)
        #expect(shown.enabled)
        #expect(shown.clock.enabled, "the clock was on before hiding")
        #expect(!shown.music.enabled, "music was off before hiding and came back on")
    }

    @Test("A clock on a switched-off board counts as showing: the overlays item hides it and leaves the board off")
    func overlaysItemHidesAClockAlone() throws {
        let screen = try #require(NSScreen.screens.first.map(Screen.init(nsScreen:)))
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            powerMonitor: FakePowerMonitor(),
            fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(),
            displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        defer { manager.tearDownForTermination() }
        manager.setMonitorOverlayEnabled(false, for: screen)
        var clock = manager.monitorOverlay(for: screen).clock
        clock.enabled = true
        manager.setClockOverlay(clock, for: screen)
        var music = manager.monitorOverlay(for: screen).music
        music.enabled = false
        manager.setMusicOverlay(music, for: screen)

        MenuBarContent.toggleOverlays(on: screen, in: manager)
        let hidden = manager.monitorOverlay(for: screen)
        #expect(!hidden.clock.enabled, "the item showed overlays while a clock was on screen")
        #expect(!hidden.enabled)

        MenuBarContent.toggleOverlays(on: screen, in: manager)
        let shown = manager.monitorOverlay(for: screen)
        #expect(shown.clock.enabled)
        #expect(!shown.enabled, "the board was off before hiding and came back on")
    }

    @Test("Library shuffle shows the step buttons, with Previous disabled until there is history to rewind")
    func libraryShuffleShowsStepButtons() throws {
        let screen = try #require(NSScreen.screens.first.map(Screen.init(nsScreen:)))
        let originalConfigurations = SettingsManager.shared.loadConfigurations()
        defer { SettingsManager.shared.replaceAllConfigurations(originalConfigurations) }
        var config = ScreenConfiguration(
            screenID: screen.id, wallpaper: .html(source: .inline("<html></html>"), config: .default), savedVideoBookmarkData: nil
        )
        config.wallpaperMode = .libraryShuffle
        SettingsManager.shared.replaceAllConfigurations([config])
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            powerMonitor: FakePowerMonitor(),
            fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(),
            displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        defer { manager.tearDownForTermination() }

        let actions = try #require(MenuBarContent.stepActions(for: screen, in: manager, playlistsEnabled: true))
        #expect(actions.previous == nil, "Previous stays enabled with no shuffle history, unlike the in-app rewind")
    }
}
