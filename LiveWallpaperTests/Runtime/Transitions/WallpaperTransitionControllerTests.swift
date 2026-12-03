import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import Metal
import QuartzCore
import Testing

@MainActor
private final class ManualTransitionClock: WallpaperTransitionClock {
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
private final class TransitionTestSession: WallpaperRuntimeSession {
    let wallpaperType: WallpaperType = .scene
    let wallpaperWindow: NSWindow?
    let videoPlayer: WallpaperVideoPlayer? = nil
    var summary: WallpaperSessionSummary {
        .notConfigured
    }

    private(set) var cleanupCallCount = 0

    init(window: NSWindow?) {
        wallpaperWindow = window
    }

    func show() {}
    func applyPerformanceProfile(_: WallpaperPerformanceProfile) {}
    func updateFrame(to _: CGRect) {}
    func prepareForDisplay(timeout _: Duration) async -> WallpaperPreparationResult {
        .ready
    }

    func cleanup() {
        cleanupCallCount += 1
        wallpaperWindow?.close()
    }
}

@MainActor
private final class FailingTransitionRenderer: WallpaperTransitionRendering {
    let device: MTLDevice
    var isPrepared = true
    var submissions: [Bool] = []
    private(set) var drawCount = 0
    private(set) var failures: [@MainActor @Sendable () -> Void] = []

    init() throws {
        device = try #require(MTLCreateSystemDefaultDevice())
    }

    func prepare(_: WallpaperMaskShaders) -> Bool {
        isPrepared
    }

    func draw(_: WallpaperTransitionRenderer.Pass, shaders _: WallpaperMaskShaders,
              uniforms _: WallpaperTransitionUniforms, in _: CAMetalLayer,
              onFailure: @escaping @MainActor @Sendable () -> Void) -> Bool {
        drawCount += 1
        failures.append(onFailure)
        return submissions.isEmpty ? true : submissions.removeFirst()
    }
}

@Suite("Wallpaper reveal transition controller", .serialized)
@MainActor
struct WallpaperTransitionControllerTests {
    @Test("Later mask or light submission failure retires resources and session once", arguments: [false, true])
    func laterSubmissionFailureRetiresOnce(lightFails: Bool) throws {
        let renderer = try FailingTransitionRenderer()
        renderer.submissions = lightFails ? [true, true, true, false] : [true, true, false]
        let clock = ManualTransitionClock()
        let screen = try makeScreen(plan: .reveal(.meteor), clock: clock)
        screen.transitionEnvironment.renderer = { renderer }
        let old = TransitionTestSession(window: makeWallpaperWindow())
        let new = TransitionTestSession(window: makeWallpaperWindow())
        defer { screen.resetRuntimeSession() }
        screen.installRuntimeSession(old)
        screen.installRuntimeSession(new)
        let transition = try #require(screen.revealTransitions.values.first)
        let light = try #require(transition.lightWindow)
        #expect(clock.isRunning && old.cleanupCallCount == 0)

        clock.fire(100)

        #expect(renderer.drawCount == (lightFails ? 4 : 3))
        #expect(transition.isFinished && !clock.isRunning)
        #expect(transition.maskLayer == nil && transition.lightWindow == nil)
        #expect(old.wallpaperWindow?.contentView?.layer?.mask == nil && !light.isVisible)
        #expect(screen.revealTransitions.isEmpty)
        #expect(old.cleanupCallCount == 1 && new.cleanupCallCount == 0)
        renderer.failures.forEach { $0() }
        clock.fire(101)
        transition.finish()
        #expect(old.cleanupCallCount == 1 && new.cleanupCallCount == 0)
    }

    @Test("Screen sends a rejected first draw to its existing crossfade cleanup")
    func screenRejectedStartUsesCrossfade() async throws {
        let renderer = try FailingTransitionRenderer()
        renderer.submissions = [false]
        let clock = ManualTransitionClock()
        let screen = try makeScreen(plan: .reveal(.meteor), clock: clock)
        screen.transitionEnvironment.renderer = { renderer }
        let old = TransitionTestSession(window: makeWallpaperWindow())
        let new = TransitionTestSession(window: makeWallpaperWindow())
        defer { screen.resetRuntimeSession() }
        screen.installRuntimeSession(old)
        screen.installRuntimeSession(new)
        #expect(screen.revealTransitions.isEmpty && !clock.isRunning)
        #expect(old.wallpaperWindow?.contentView?.layer?.mask == nil)
        try await Task.sleep(for: .seconds(DesignTokens.Motion.wallpaperCrossfadeDuration + 0.15))
        #expect(old.cleanupCallCount == 1 && new.cleanupCallCount == 0)
    }

    /// Parks itself off every display in the test host.
    private func makeWallpaperWindow() -> VideoWallpaperWindow {
        VideoWallpaperWindow(frame: NSRect(x: 0, y: 0, width: 64, height: 36))
    }

    private func makeScreen(plan: WallpaperTransitionPlan, clock: ManualTransitionClock) throws -> Screen {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        screen.transitionEnvironment = WallpaperTransitionEnvironment(
            lowPowerMode: { false }, plan: { _, _ in plan }, makeClock: { _ in clock }
        )
        return screen
    }

    @Test("Screen: a second swap mid-reveal ends the first reveal before starting the next")
    func screenSecondSwapInterruptsReveal() throws {
        let clock = ManualTransitionClock()
        let screen = try makeScreen(plan: .reveal(.meteor), clock: clock)
        let first = TransitionTestSession(window: makeWallpaperWindow())
        let second = TransitionTestSession(window: makeWallpaperWindow())
        let third = TransitionTestSession(window: makeWallpaperWindow())
        defer { screen.resetRuntimeSession() }
        screen.installRuntimeSession(first)
        screen.installRuntimeSession(second)
        clock.fire(0)
        clock.fire(0.2)

        screen.installRuntimeSession(third)

        #expect(first.cleanupCallCount == 1)
        #expect(first.wallpaperWindow?.contentView?.layer?.mask == nil)
        #expect(second.cleanupCallCount == 0)
        #expect(screen.revealTransitions.count == 1)
        #expect(second.wallpaperWindow?.contentView?.layer?.mask != nil)
    }

    @Test("Reduce Motion turns every animated choice into the crossfade and leaves None alone")
    func reduceMotionFallsBackToCrossfade() {
        var generator = SystemRandomNumberGenerator()
        for choice in WallpaperTransitionChoice.allCases {
            let plan = WallpaperTransitionPlan.resolve(
                choice, reduceMotion: true, lowPower: false, avoiding: nil, using: &generator
            )
            #expect(plan == (choice == .none ? .none : .crossfade), "\(choice.rawValue) → \(plan)")
        }
        #expect(WallpaperTransitionPlan.resolve(
            .meteor, reduceMotion: false, lowPower: false, avoiding: nil, using: &generator
        ) == .reveal(.meteor))
        #expect(WallpaperTransitionPlan.resolve(
            .crossfade, reduceMotion: false, lowPower: false, avoiding: nil, using: &generator
        ) == .crossfade)
    }

    @Test("Screens switched by one group resolve the plan once and run the same transition")
    func groupResolvesThePlanOnce() throws {
        let nsScreen = try #require(NSScreen.screens.first)
        var planCalls = 0
        let screens = [Screen(nsScreen: nsScreen), Screen(nsScreen: nsScreen)]
        for screen in screens {
            let clock = ManualTransitionClock()
            screen.transitionEnvironment = WallpaperTransitionEnvironment(
                lowPowerMode: { false },
                plan: { _, _ in
                    planCalls += 1
                    return planCalls == 1 ? .reveal(.ink) : .none
                },
                makeClock: { _ in clock }
            )
        }
        defer { screens.forEach { $0.resetRuntimeSession() } }
        let olds = screens.map { _ in TransitionTestSession(window: makeWallpaperWindow()) }
        for (screen, old) in zip(screens, olds) {
            screen.installRuntimeSession(old)
        }
        let group = WallpaperSwitchGroup(pace: .manual)
        for screen in screens {
            screen.installRuntimeSession(TransitionTestSession(window: makeWallpaperWindow()), group: group)
        }

        #expect(planCalls == 1)
        #expect(screens.map { $0.revealTransitions.values.first?.effect } == [.ink, .ink])
        #expect(olds.allSatisfy { $0.cleanupCallCount == 0 })
    }
}
