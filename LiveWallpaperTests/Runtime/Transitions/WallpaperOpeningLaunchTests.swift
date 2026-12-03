import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import Metal
import QuartzCore
import Testing

@MainActor
private final class ManualLaunchClock: WallpaperTransitionClock {
    private var tick: (@MainActor (CFTimeInterval) -> Void)?
    private(set) var isRunning = false

    func start(_ tick: @escaping @MainActor (CFTimeInterval) -> Void) {
        self.tick = tick
        isRunning = true
    }

    func stop() {
        tick = nil
        isRunning = false
    }

    func fire(_ time: CFTimeInterval) {
        tick?(time)
    }
}

@MainActor
private final class LaunchClockFactory {
    private(set) var made: [ManualLaunchClock] = []

    func make() -> any WallpaperTransitionClock {
        let clock = ManualLaunchClock()
        made.append(clock)
        return clock
    }
}

@MainActor
private final class OpeningTestSession: WallpaperRuntimeSession {
    let wallpaperType: WallpaperType = .scene
    let wallpaperWindow: NSWindow?
    let videoPlayer: WallpaperVideoPlayer? = nil
    var summary: WallpaperSessionSummary {
        .notConfigured
    }

    private(set) var cleanupCallCount = 0
    private(set) var holds: [Bool] = []
    var isHeld: Bool {
        holds.last ?? false
    }

    init(window: NSWindow?) {
        wallpaperWindow = window
    }

    func show() {}
    func applyPerformanceProfile(_: WallpaperPerformanceProfile) {}
    func updateFrame(to _: CGRect) {}
    func prepareForDisplay(timeout _: Duration) async -> WallpaperPreparationResult {
        .ready
    }

    func setTransitionHold(_ held: Bool) {
        holds.append(held)
    }

    func cleanup() {
        cleanupCallCount += 1
        wallpaperWindow?.close()
    }
}

private final class OpeningLaunchTestNSScreen: NSScreen {
    var displayID: UInt32 = 1
    override var frame: NSRect {
        NSRect(x: CGFloat(displayID) * 800, y: 0, width: 800, height: 600)
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [NSDeviceDescriptionKey("NSScreenNumber"): displayID]
    }

    override var localizedName: String {
        "Opening Launch Test"
    }
}

@Suite("Wallpaper opening at launch", .serialized)
@MainActor
struct WallpaperOpeningLaunchTests {
    /// Parks itself off every display in the test host.
    private func makeWallpaperWindow() -> VideoWallpaperWindow {
        VideoWallpaperWindow(frame: NSRect(x: 0, y: 0, width: 64, height: 36))
    }

    private func makeScreen(_ clocks: LaunchClockFactory, plan: WallpaperTransitionPlan = .crossfade) throws -> Screen {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        screen.transitionEnvironment = WallpaperTransitionEnvironment(
            reduceMotion: { false }, lowPowerMode: { false }, plan: { _, _ in plan }, makeClock: { _ in clocks.make() }
        )
        return screen
    }

    private func makeScreen(id: UInt32, _ clocks: LaunchClockFactory, plan: WallpaperTransitionPlan = .crossfade) -> Screen {
        let nsScreen = OpeningLaunchTestNSScreen()
        nsScreen.displayID = id
        let screen = Screen(nsScreen: nsScreen)
        screen.transitionEnvironment = WallpaperTransitionEnvironment(
            reduceMotion: { false }, lowPowerMode: { false }, plan: { _, _ in plan }, makeClock: { _ in clocks.make() }
        )
        return screen
    }

    private func commitTask(
        _ candidate: any WallpaperRuntimeSession,
        to screen: Screen,
        replacing expected: (any WallpaperRuntimeSession)? = nil,
        claim: @escaping @MainActor () -> WallpaperOpeningClaim? = { nil }
    ) -> Task<WallpaperPreparationResult, Never> {
        Task { @MainActor in
            await WallpaperSessionTransaction.prepareAndCommit(
                candidate,
                to: screen,
                replacing: expected,
                timeout: .seconds(5),
                isStillCurrent: { true },
                claimOpening: claim
            )
        }
    }

    private func makeVideoPlayer() -> WallpaperVideoPlayer {
        WallpaperVideoPlayer(
            url: URL(fileURLWithPath: "/tmp/opening-launch-\(UUID().uuidString).mov"),
            frame: CGRect(x: 0, y: 0, width: 64, height: 36),
            loadImmediately: false
        )
    }

    @discardableResult
    private func commit(
        _ candidate: any WallpaperRuntimeSession,
        to screen: Screen,
        replacing expected: (any WallpaperRuntimeSession)? = nil,
        opening: WallpaperOpeningEffect?,
        prepare: (@MainActor (any WallpaperRuntimeSession, Duration) async -> WallpaperPreparationResult)? = nil,
        beforeCommit: @MainActor () -> Bool = { true },
        afterCommit: @MainActor () -> Void = {}
    ) async -> (result: WallpaperPreparationResult, claims: Int) {
        var claims = 0
        let result = await WallpaperSessionTransaction.prepareAndCommit(
            candidate,
            to: screen,
            replacing: expected,
            timeout: .seconds(5),
            isStillCurrent: { true },
            prepare: prepare,
            claimOpening: {
                claims += 1
                return opening.map { WallpaperOpeningClaim(effect: $0, barrier: WallpaperStartBarrier()) }
            },
            beforeCommit: beforeCommit,
            afterCommit: afterCommit
        )
        return (result, claims)
    }

    @Test("A candidate that loses the install CAS is cleaned up and gets no opening", .timeLimit(.minutes(1)))
    func lostCASLeavesNoOpening() async throws {
        let clocks = LaunchClockFactory()
        let screen = try makeScreen(clocks, plan: .none)
        let live = OpeningTestSession(window: makeWallpaperWindow())
        screen.installRuntimeSession(live)
        defer { screen.resetRuntimeSession() }
        let candidate = OpeningTestSession(window: makeWallpaperWindow())

        let (result, claims) = await commit(candidate, to: screen, replacing: nil, opening: .loom)

        #expect(result == .cancelled && claims == 1)
        #expect(candidate.cleanupCallCount == 1 && candidate.holds.isEmpty)
        #expect(screen.openingTransition == nil && clocks.made.isEmpty)
        #expect((screen.runtimeSession as AnyObject?) === live)
    }

    @Test("A video the user paused is still paused after Loom releases its hold", arguments: [true, false])
    func loomReleaseKeepsUserPause(paused: Bool) throws {
        let clocks = LaunchClockFactory()
        let screen = try makeScreen(clocks)
        let player = makeVideoPlayer()
        let window = makeWallpaperWindow()
        player.installPlaybackWindowForTesting(window)
        let session = VideoWallpaperSession(player: player)
        defer { screen.resetRuntimeSession() }
        session.applyPerformanceProfile(.quality)
        if paused {
            session.pause()
        }
        screen.installRuntimeSession(session)
        window.alphaValue = 0

        screen.startOpening(.loom)

        #expect(screen.openingTransition != nil)
        #expect(!player.shouldAutoplayWhenReady)
        let clock = try #require(clocks.made.last)
        clock.fire(0)
        clock.fire(WallpaperOpeningEffect.loom.duration)
        #expect(screen.openingTransition == nil)
        #expect(player.shouldAutoplayWhenReady == !paused)
        #expect(session.userIntendsToPlay == !paused)
        if paused {
            #expect(session.summary.activity == .paused)
        }
    }

    /// Commits a fresh candidate on every display at once, each claiming from the batch at the same index.
    private func commitOpenings(on screens: [Screen], from batches: [WallpaperOpeningBatch]) async throws
        -> [WallpaperOpeningTransition] {
        var tasks: [Task<WallpaperPreparationResult, Never>] = []
        for (screen, batch) in zip(screens, batches) {
            batch.barrier.expect(screen.id)
            tasks.append(commitTask(OpeningTestSession(window: makeWallpaperWindow()), to: screen) { batch.claim(screen.id) })
        }
        for task in tasks {
            #expect(await task.value == .ready)
        }
        return try screens.map { try #require($0.openingTransition) }
    }

    @Test("Displays opening from one launch batch share the seed, the start time and the canvas",
          .timeLimit(.minutes(1)))
    func batchOpeningsStartTogether() async throws {
        let clocks = [LaunchClockFactory(), LaunchClockFactory()]
        let screens = [makeScreen(id: 81, clocks[0]), makeScreen(id: 82, clocks[1])]
        defer { screens.forEach { $0.resetRuntimeSession() } }
        let batch = WallpaperOpeningBatch(displayIDs: Set(screens.map(\.id)), effect: .loom)

        let openings = try await commitOpenings(on: screens, from: [batch, batch])

        #expect(openings[0].uniforms.seed == openings[1].uniforms.seed)
        let time = CACurrentMediaTime() + 0.2
        for factory in clocks {
            try #require(factory.made.last).fire(time)
        }
        let progress = openings.map(\.uniforms.progress)
        #expect(progress[0] == progress[1] && progress[0] > 0)
        let canvas = screens[0].frame.union(screens[1].frame)
        for (opening, screen) in zip(openings, screens) {
            let region = WallpaperCanvasRegion(frame: screen.frame, canvas: canvas)
            #expect(opening.uniforms.regionOrigin == region.origin && opening.uniforms.regionSize == region.size)
            #expect(opening.uniforms.canvasAspect == region.canvasAspect)
        }
    }
}
