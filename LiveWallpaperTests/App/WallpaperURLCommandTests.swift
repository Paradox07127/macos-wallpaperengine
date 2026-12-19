import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Wallpaper URL commands parse once at the URL entry")
struct WallpaperURLCommandTests {
    private static func parse(_ string: String) -> WallpaperURLCommand? {
        WallpaperURLCommand(url: URL(string: string)!)
    }

    @Test("Each supported host parses and targets every display", arguments: [
        ("loomscreen://pause", WallpaperURLCommand.Action.pause),
        ("loomscreen://resume", .resume),
        ("loomscreen://next", .next),
        ("loomscreen://set?id=abc-123", .set(id: "abc-123")),
        ("any-scheme://PAUSE", .pause),
    ])
    func supportedHosts(url: String, action: WallpaperURLCommand.Action) {
        #expect(Self.parse(url) == WallpaperURLCommand(action: action, display: nil))
    }

    @Test("set without a non-empty id is rejected")
    func setRequiresID() {
        #expect(Self.parse("loomscreen://set") == nil)
        #expect(Self.parse("loomscreen://set?id=") == nil)
        #expect(Self.parse("loomscreen://set?display=1") == nil)
    }

    @Test("Unknown hosts are rejected")
    func unknownHost() {
        #expect(Self.parse("loomscreen://toggle") == nil)
        #expect(Self.parse("loomscreen:pause") == nil)
    }

    @Test("URLs over 1024 characters are rejected")
    func lengthLimit() {
        let prefix = "loomscreen://set?id="
        let fits = prefix + String(repeating: "a", count: 1024 - prefix.count)
        #expect(Self.parse(fits) == WallpaperURLCommand(action: .set(id: String(fits.dropFirst(prefix.count))), display: nil))
        #expect(Self.parse(fits + "a") == nil)
    }

    @Test("display selects by one-based number or by name")
    func displaySelector() {
        #expect(Self.parse("loomscreen://pause?display=2") == WallpaperURLCommand(action: .pause, display: .number(2)))
        #expect(Self.parse("loomscreen://next?display=Studio%20Display")
            == WallpaperURLCommand(action: .next, display: .name("Studio Display")))
        #expect(Self.parse("loomscreen://set?id=x&display=0") == WallpaperURLCommand(action: .set(id: "x"), display: .name("0")))
    }

    @Test("Unknown parameters are ignored")
    func unknownParameters() {
        #expect(Self.parse("loomscreen://resume?foo=bar&display=1") == WallpaperURLCommand(action: .resume, display: .number(1)))
    }

    @MainActor
    private static func withDisplays(
        _ displays: [(id: CGDirectDisplayID, name: String, x: CGFloat)],
        _ body: (ScreenManager, [Screen]) -> Void
    ) {
        let screens = displays.map { display in
            let nsScreen = URLCommandTestNSScreen()
            nsScreen.displayID = display.id
            nsScreen.name = display.name
            nsScreen.originX = display.x
            return Screen(nsScreen: nsScreen)
        }
        let originalConfigurations = SettingsManager.shared.loadConfigurations()
        let originalSettings = SettingsManager.shared.loadGlobalSettings()
        var cleared = originalSettings
        cleared.pausedDisplayKeys = []
        SettingsManager.shared.saveGlobalSettings(cleared)
        SettingsManager.shared.replaceAllConfigurations(screens.map {
            ScreenConfiguration(screenID: $0.id, wallpaper: .video(bookmarkData: Data([0xC0, 0xDE])))
        })
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            powerMonitor: FakePowerMonitor(),
            fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(),
            displayRegistry: FakeDisplayRegistry(),
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        manager.screens = screens
        for screen in screens {
            screen.installRuntimeSession(URLCommandFakePlayback())
            manager.resetPlaybackStateMachine(for: screen)
        }
        defer {
            manager.tearDownForTermination()
            screens.forEach { $0.resetRuntimeSession() }
            SettingsManager.shared.replaceAllConfigurations(originalConfigurations)
            SettingsManager.shared.saveGlobalSettings(originalSettings)
        }
        body(manager, screens)
    }

    @MainActor
    private static func pausedNames(_ manager: ScreenManager) -> [String] {
        manager.screens.filter { $0.playbackController?.userIntendsToPlay == false }.map(\.name)
    }

    @Test("display=N counts displays from left to right as arranged, not in system order") @MainActor
    func numberCountsFromTheLeft() {
        Self.withDisplays([(9101, "Right", 1600), (9102, "Left", -1600), (9103, "Middle", 0)]) { manager, _ in
            manager.perform(WallpaperURLCommand(action: .pause, display: .number(1)))
            #expect(Self.pausedNames(manager) == ["Left"])
            manager.perform(WallpaperURLCommand(action: .pause, display: .number(2)))
            #expect(Self.pausedNames(manager) == ["Left", "Middle"])
        }
    }

    @Test("display=<name> shared by several displays picks only the leftmost") @MainActor
    func sharedNamePicksTheLeftmost() {
        Self.withDisplays([(9201, "Studio Display", 1600), (9202, "Studio Display", 0)]) { manager, screens in
            manager.perform(WallpaperURLCommand(action: .pause, display: .name("studio display")))
            #expect(screens[1].playbackController?.userIntendsToPlay == false)
            #expect(screens[0].playbackController?.userIntendsToPlay == true)
        }
    }

    @Test("A command reports whether it took effect, so a shortcut can say why it did nothing") @MainActor
    func commandReportsItsOutcome() {
        Self.withDisplays([(9301, "Only", 0)]) { manager, _ in
            #expect(manager.perform(WallpaperURLCommand(action: .pause, display: .number(2))) == .noDisplay)
            #expect(manager.perform(WallpaperURLCommand(action: .next, display: nil)) == .notApplicable)
            #expect(manager.perform(WallpaperURLCommand(action: .previous, display: nil)) == .notApplicable)
            #expect(manager.perform(WallpaperURLCommand(action: .cyclePlaybackOrder, display: nil)) == .notApplicable)
            #expect(manager.perform(WallpaperURLCommand(action: .toggleMouseInteraction, display: nil)) == .notApplicable)
            #expect(manager.perform(WallpaperURLCommand(action: .pause, display: .number(1))) == .applied)
        }
    }

    @Test("A shortcut fails with a readable error when its command did nothing")
    func intentErrorFollowsOutcome() throws {
        #expect(throws: WallpaperCommandIntentError.noDisplay) { try WallpaperCommandIntentError.check(.noDisplay) }
        #expect(throws: WallpaperCommandIntentError.notApplicable) { try WallpaperCommandIntentError.check(.notApplicable) }
        try WallpaperCommandIntentError.check(.applied)
        try WallpaperCommandIntentError.check(nil)
    }
}

private final class URLCommandTestNSScreen: NSScreen {
    var displayID: CGDirectDisplayID = 0
    var name = ""
    var originX: CGFloat = 0

    override var frame: NSRect {
        NSRect(x: originX, y: 0, width: 1600, height: 900)
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [NSDeviceDescriptionKey("NSScreenNumber"): displayID]
    }

    override var localizedName: String {
        name
    }

    override var debugDescription: String {
        name
    }
}

private final class URLCommandFakePlayback: WallpaperPlaybackControllable, WallpaperIntentMachineAdopting {
    var playbackMachine = WallpaperPlaybackStateMachine()
    var userIntendsToPlay: Bool {
        playbackMachine.userIntendsToPlay
    }

    let wallpaperType = WallpaperType.video
    var isPlaying = true
    var videoPlayer: WallpaperVideoPlayer?

    var summary: WallpaperSessionSummary {
        WallpaperSessionSummary(
            wallpaperType: .video, activity: isPlaying ? .active : .paused, supportsPlaybackControl: true, subtitle: "URLCommandFake"
        )
    }

    var wallpaperWindow: NSWindow? {
        nil
    }

    func show() {}
    func applyPerformanceProfile(_: WallpaperPerformanceProfile) {}
    func updateFrame(to _: CGRect) {}
    func cleanup() {}

    func prepareForDisplay(timeout: Duration) async -> WallpaperPreparationResult {
        await WallpaperPreparationWaiter.wait(timeout: timeout) { nil }
    }

    func play() {
        playbackMachine.userPlay()
        isPlaying = true
    }

    func pause() {
        playbackMachine.userPause()
        isPlaying = false
    }
}
