import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import Metal
import QuartzCore
import Testing

@MainActor
private final class ManualOpeningClock: WallpaperTransitionClock {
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
private final class ScriptedOpeningRenderer: WallpaperTransitionRendering {
    let device: MTLDevice
    var isPrepared = true
    var submissions: [Bool] = []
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
        failures.append(onFailure)
        return submissions.isEmpty ? true : submissions.removeFirst()
    }
}

@Suite("Wallpaper opening transition", .serialized)
@MainActor
struct WallpaperOpeningTransitionTests {
    enum Opening: String, CaseIterable, Sendable {
        case loom = "Loom"
        case frame = "Frame"
        case dawn = "Dawn"

        var shaders: WallpaperMaskShaders {
            WallpaperMaskShaders(mask: "wallpaperOpening\(rawValue)Mask", light: "wallpaperOpening\(rawValue)Light")
        }

        var duration: TimeInterval {
            switch self {
            case .loom: 2.6
            case .frame: 2.4
            case .dawn: 2.8
            }
        }
    }

    /// Parks itself off every display in the test host; starts hidden like a freshly prepared wallpaper.
    private func makeWallpaperWindow() -> VideoWallpaperWindow {
        let window = VideoWallpaperWindow(frame: NSRect(x: 0, y: 0, width: 64, height: 36))
        window.alphaValue = 0
        return window
    }

    private func makeOpening(
        _ opening: Opening = .loom,
        window: NSWindow,
        renderer: (any WallpaperTransitionRendering)?,
        clock: ManualOpeningClock,
        finishDeadline: Duration? = nil,
        onFinish: @escaping @MainActor () -> Void = {}
    ) -> WallpaperOpeningTransition? {
        WallpaperOpeningTransition(
            shaders: opening.shaders, duration: opening.duration, window: window, renderer: renderer,
            makeClock: { _ in clock }, finishDeadline: finishDeadline, onFinish: onFinish
        )
    }

    @Test("A display that never ticks still finishes at the deadline", .timeLimit(.minutes(1)))
    func deadlineFinishesWithoutTicks() async throws {
        let renderer = try ScriptedOpeningRenderer()
        let window = makeWallpaperWindow()
        defer { window.close() }
        let clock = ManualOpeningClock()
        var finished = 0
        let opening = try #require(makeOpening(
            window: window, renderer: renderer, clock: clock, finishDeadline: .milliseconds(30)
        ) { finished += 1 })
        #expect(opening.start())
        let timeout = ContinuousClock.now.advanced(by: .seconds(1))
        while !opening.isFinished, ContinuousClock.now < timeout {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(opening.isFinished && finished == 1 && !clock.isRunning)
        #expect(window.contentView?.layer?.mask == nil && opening.lightWindow == nil && window.alphaValue == 1)
    }

    @Test("A GPU failure finishes once and shows the wallpaper whole")
    func gpuFailureFinishesOnce() throws {
        let renderer = try ScriptedOpeningRenderer()
        let window = makeWallpaperWindow()
        defer { window.close() }
        let clock = ManualOpeningClock()
        var finished = 0
        let opening = try #require(makeOpening(window: window, renderer: renderer, clock: clock) { finished += 1 })
        #expect(opening.start())
        let failure = try #require(renderer.failures.first)
        failure()
        #expect(opening.isFinished && finished == 1 && !clock.isRunning)
        #expect(window.contentView?.layer?.mask == nil && opening.lightWindow == nil && window.alphaValue == 1)
        renderer.failures.forEach { $0() }
        #expect(finished == 1)
    }
}
