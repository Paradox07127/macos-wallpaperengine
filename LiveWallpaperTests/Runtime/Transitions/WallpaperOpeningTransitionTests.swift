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

    @Test("A failure reported for an abandoned start does not finish the next one")
    func staleFailureIgnored() throws {
        let renderer = try ScriptedOpeningRenderer()
        renderer.submissions = [true, false]
        let window = makeWallpaperWindow()
        defer { window.close() }
        let clock = ManualOpeningClock()
        var finished = 0
        let opening = try #require(makeOpening(window: window, renderer: renderer, clock: clock) { finished += 1 })
        #expect(!opening.start())
        let stale = renderer.failures
        #expect(opening.start())
        stale.forEach { $0() }
        #expect(!opening.isFinished && finished == 0 && clock.isRunning)
        let current = try #require(renderer.failures.last)
        current()
        #expect(opening.isFinished && finished == 1)
    }

    @Test("Finishing puts back the content layer's own mask, on the layer that was masked")
    func finishRestoresMaskOnMaskedLayer() throws {
        let renderer = try ScriptedOpeningRenderer()
        let window = makeWallpaperWindow()
        defer { window.close() }
        let contentView = try #require(window.contentView)
        contentView.wantsLayer = true
        let host = try #require(contentView.layer)
        let original = CALayer()
        host.mask = original
        let opening = try #require(makeOpening(window: window, renderer: renderer, clock: ManualOpeningClock()))
        #expect(opening.start())
        #expect(host.mask !== original)
        window.contentView = NSView(frame: contentView.frame)
        opening.finish()
        #expect(host.mask === original)
    }

    @Test("Dropping a started opening without finishing stops its clock and removes its mask and light")
    func droppedOpeningCleansUp() throws {
        let renderer = try ScriptedOpeningRenderer()
        let window = makeWallpaperWindow()
        defer { window.close() }
        let clock = ManualOpeningClock()
        var finished = 0
        var opening = makeOpening(window: window, renderer: renderer, clock: clock) { finished += 1 }
        #expect(opening?.start() == true)
        let light = try #require(opening?.lightWindow)
        #expect(light.isVisible)
        opening = nil
        #expect(!clock.isRunning && window.contentView?.layer?.mask == nil && !light.isVisible && finished == 0)
    }

    @Test("Dropping a started reveal without finishing hides the old window and removes its mask and light")
    func droppedRevealCleansUp() throws {
        let renderer = try ScriptedOpeningRenderer()
        let window = makeWallpaperWindow()
        window.alphaValue = 1
        defer { window.close() }
        let clock = ManualOpeningClock()
        var reveal = WallpaperRevealTransition(
            effect: .meteor, oldWindow: window, newWindow: nil, renderer: renderer, makeClock: { _ in clock }, onFinish: {}
        )
        #expect(reveal?.start() == true)
        let light = try #require(reveal?.lightWindow)
        reveal = nil
        #expect(!clock.isRunning && window.contentView?.layer?.mask == nil && !light.isVisible && window.alphaValue == 0)
    }

    @Test("A duration that is not positive is refused so the caller fades instead", arguments: [0.0, -1.0])
    func nonPositiveDurationRefused(duration: TimeInterval) throws {
        let renderer = try ScriptedOpeningRenderer()
        let window = makeWallpaperWindow()
        defer { window.close() }
        let opening = WallpaperOpeningTransition(
            shaders: Opening.loom.shaders, duration: duration, window: window, renderer: renderer,
            makeClock: { _ in ManualOpeningClock() }, onFinish: {}
        )
        #expect(opening == nil)
    }

    @Test("A frame timestamped before the start draws progress 0, not a negative one")
    func earlyTimestampClampsToStart() throws {
        let driver = try makeDriver()
        #expect(driver.advance(to: 10))
        #expect(driver.advance(to: 9))
        #expect(driver.uniforms.progress == 0 && driver.uniforms.time == 0)
    }

    @Test("A second attach is refused and keeps the first mask and light window")
    func secondAttachRefused() throws {
        let driver = try makeDriver()
        let host = CALayer()
        host.bounds = CGRect(x: 0, y: 0, width: 64, height: 36)
        let frame = NSRect(x: 0, y: 0, width: 64, height: 36)
        #expect(driver.attach(to: host, backingScale: 1, lightFrame: frame, lightLevel: .normal))
        let light = try #require(driver.lightWindow)
        let mask = try #require(driver.maskLayer)
        defer { driver.detach() }
        #expect(!driver.attach(to: host, backingScale: 1, lightFrame: frame, lightLevel: .normal))
        #expect(driver.lightWindow === light && driver.maskLayer === mask && host.mask === mask)
    }

    private func makeDriver() throws -> WallpaperMaskProgressDriver {
        try WallpaperMaskProgressDriver(
            shaders: Opening.loom.shaders, duration: Opening.loom.duration, renderer: ScriptedOpeningRenderer(),
            bounds: CGSize(width: 64, height: 36), span: nil, region: nil
        )
    }
}
