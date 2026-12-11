import AppKit
import Foundation
@testable import LiveWallpaper
@testable import LiveWallpaperCore
import Testing

@Suite("Menu bar playback controls")
@MainActor
struct MenuBarPlaybackControlTests {
    private func makeManager() -> ScreenManager {
        ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            powerMonitor: FakePowerMonitor(),
            fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(),
            displayRegistry: FakeDisplayRegistry(),
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
    }

    private func makeScreen(installing playback: FakePlaybackController) -> Screen? {
        guard let nsScreen = NSScreen.screens.first else { return nil }
        let screen = Screen(nsScreen: nsScreen)
        screen.installRuntimeSession(playback)
        return screen
    }

    @Test("Tapping Pause during a policy suspend clears intent, and playback stays stopped when it lifts")
    func pauseTapDuringPolicySuspendStaysPaused() {
        let playback = FakePlaybackController(isPlaying: true)
        guard let screen = makeScreen(installing: playback) else {
            Issue.record("No NSScreen available for test")
            return
        }

        playback.applyPerformanceProfile(.suspended)
        #expect(!playback.isPlaying, "Policy suspend should stop visible playback")
        #expect(playback.userIntendsToPlay, "Policy suspend must not touch user intent")

        makeManager().togglePlayback(for: screen)
        #expect(!playback.userIntendsToPlay, "A tap on the Pause-labelled button kept the intent to play")
        #expect(playback.pauseCount == 1)

        playback.applyPerformanceProfile(.quality)
        #expect(!playback.isPlaying, "A wallpaper the user paused resumed when the policy suspend lifted")
    }

    /// Not two `Screen`s: `Screen.id` comes from the panel, so two on one `NSScreen`
    /// collide and a second physical display would make this vacuous on CI.
    @Test("Global toggle pauses only what is actually running")
    func globalTogglePreservesIntentOnSuspendedScreens() {
        let playing = FakePlaybackController(isPlaying: true)
        let suspended = FakePlaybackController(isPlaying: false, userIntendsToPlay: true)

        #expect(
            ScreenManager.globalToggleWantsPause([playing, suspended]),
            "One genuinely playing wallpaper makes the tap mean pause"
        )
        #expect(ScreenManager.shouldPauseOnToggle(playing))
        #expect(
            !ScreenManager.shouldPauseOnToggle(suspended),
            "A screen policy already holds down must keep its intent"
        )

        #expect(!ScreenManager.globalToggleWantsPause([suspended]))
    }
}

@MainActor
private final class FakePlaybackController: WallpaperPlaybackControllable {
    var isPlaying: Bool
    private(set) var userIntendsToPlay: Bool
    var playCount = 0
    var pauseCount = 0

    private var policyAllowsPlayback: Bool

    init(isPlaying: Bool, userIntendsToPlay: Bool? = nil, policyAllowsPlayback: Bool? = nil) {
        self.isPlaying = isPlaying
        self.userIntendsToPlay = userIntendsToPlay ?? isPlaying
        // Default: policy is not suppressing — `isPlaying: false` alone means the user
        // paused; only intends-to-play-but-not-playing is a policy suspend.
        self.policyAllowsPlayback = policyAllowsPlayback ?? (isPlaying || !(userIntendsToPlay ?? isPlaying))
    }

    var wallpaperType: WallpaperType { .video }
    /// Mirrors `VideoWallpaperSession`'s own three-way: wanting to play without
    /// playing is policy holding it down, never a user pause. Reporting
    /// `.notConfigured` here made `hasControllableWallpaperSessions` false, so
    /// the global toggle returned before doing anything and any test of it
    /// passed vacuously.
    var summary: WallpaperSessionSummary {
        WallpaperSessionSummary(
            wallpaperType: .video,
            activity: isPlaying ? .active : (userIntendsToPlay ? .policySuspended : .paused),
            supportsPlaybackControl: true,
            subtitle: "Fake"
        )
    }

    var videoPlayer: WallpaperVideoPlayer? { nil }
    var wallpaperWindow: NSWindow? { nil }

    func show() {}
    func applyPerformanceProfile(_ profile: WallpaperPerformanceProfile) {
        policyAllowsPlayback = profile == .quality
        isPlaying = userIntendsToPlay && policyAllowsPlayback
    }

    func updateFrame(to _: CGRect) {}
    func cleanup() {}

    func prepareForDisplay(timeout: Duration) async -> WallpaperPreparationResult {
        await WallpaperPreparationWaiter.wait(timeout: timeout) { nil }
    }

    func play() {
        playCount += 1
        userIntendsToPlay = true
        isPlaying = policyAllowsPlayback
    }

    func pause() {
        pauseCount += 1
        userIntendsToPlay = false
        isPlaying = false
    }
}
