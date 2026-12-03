import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import Metal
import QuartzCore
import Testing

@MainActor
private final class ManualDistortionClock: WallpaperTransitionClock {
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

/// The window `makeClock` was handed.
@MainActor
private final class ClockWindowRecorder {
    var window: NSWindow?
}

/// Prepares through the real renderer (`Prepared` cannot be built outside it) and scripts each draw's result.
@MainActor
private final class ScriptedDistortionRenderer: WallpaperDistortionRendering {
    let real: WallpaperDistortionRenderer
    var draws: [Bool] = []
    private(set) var failures: [@MainActor @Sendable () -> Void] = []

    var device: MTLDevice {
        real.device
    }

    init() throws {
        real = try #require(WallpaperDistortionRenderer.shared)
    }

    func prepare(
        _ effect: WallpaperDistortionEffect,
        from: MTLTexture,
        to: MTLTexture,
        seed: Float,
        origin: SIMD2<Float>,
        pixelFormat: MTLPixelFormat
    ) -> WallpaperDistortionRenderer.Prepared? {
        real.prepare(effect, from: from, to: to, seed: seed, origin: origin, pixelFormat: pixelFormat)
    }

    func draw(_: WallpaperDistortionRenderer.Prepared, progress _: Float, time _: Float, in _: CAMetalLayer,
              onFailure: @escaping @MainActor @Sendable () -> Void) -> Bool {
        failures.append(onFailure)
        return draws.isEmpty ? true : draws.removeFirst()
    }
}

@Suite("Wallpaper distortion transition", .serialized)
@MainActor
struct WallpaperDistortionTransitionTests {
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    private func makeCapture(
        width: Int = 96,
        height: Int = 54,
        pixelFormat: MTLPixelFormat = .bgra8Unorm,
        color: MTLClearColor = MTLClearColor(red: 0.8, green: 0.4, blue: 0.2, alpha: 1),
        colorSpace: CGColorSpace? = WallpaperDistortionTransitionTests.sRGB,
        isEDR: Bool = false
    ) throws -> WallpaperFrameCapture {
        let device = try #require(WallpaperDistortionRenderer.shared?.device)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat, width: width, height: height, mipmapped: false
        )
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .renderTarget]
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = color
        pass.colorAttachments[0].storeAction = .store
        let queue = try #require(device.makeCommandQueue())
        let commandBuffer = try #require(queue.makeCommandBuffer())
        let encoder = try #require(commandBuffer.makeRenderCommandEncoder(descriptor: pass))
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        return WallpaperFrameCapture(texture: texture, colorSpace: colorSpace, isEDR: isEDR)
    }

    /// Parks itself off every display in the test host.
    private func makeWallpaperWindow() -> VideoWallpaperWindow {
        VideoWallpaperWindow(frame: NSRect(x: 0, y: 0, width: 64, height: 36))
    }

    private func makeTransition(
        _ effect: WallpaperDistortionEffect = .ripple,
        pace: WallpaperTransitionPace = .manual,
        from: WallpaperFrameCapture? = nil,
        to: WallpaperFrameCapture? = nil,
        oldWindow: NSWindow,
        newWindow: NSWindow? = nil,
        renderer: (any WallpaperDistortionRendering)? = WallpaperDistortionRenderer.shared,
        clock: ManualDistortionClock = ManualDistortionClock(),
        clockWindow: ClockWindowRecorder? = nil,
        finishDeadline: Duration? = nil,
        onFinish: @escaping @MainActor () -> Void = {}
    ) throws -> WallpaperDistortionTransition? {
        let from = try from ?? makeCapture()
        let to = try to ?? makeCapture(color: MTLClearColor(red: 0.1, green: 0.3, blue: 0.9, alpha: 1))
        return WallpaperDistortionTransition(
            effect: effect, pace: pace, from: from, to: to, oldWindow: oldWindow, newWindow: newWindow,
            renderer: renderer,
            makeClock: { window in
                clockWindow?.window = window
                return clock
            },
            finishDeadline: finishDeadline, onFinish: onFinish
        )
    }

    @Test("A display that never ticks still finishes at the deadline", .timeLimit(.minutes(1)))
    func deadlineFinishesWithoutTicks() async throws {
        let old = makeWallpaperWindow()
        defer { old.close() }
        let clock = ManualDistortionClock()
        var finished = 0
        let transition = try #require(try makeTransition(
            oldWindow: old, clock: clock, finishDeadline: .milliseconds(30)
        ) { finished += 1 })
        #expect(transition.start())
        let timeout = ContinuousClock.now.advanced(by: .seconds(1))
        while !transition.isFinished, ContinuousClock.now < timeout {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(transition.isFinished && finished == 1 && !clock.isRunning)
        #expect(transition.compositeWindow == nil && old.alphaValue == 0)
    }

    @Test("A GPU failure reported after submission finishes once")
    func gpuFailureFinishesOnce() throws {
        let renderer = try ScriptedDistortionRenderer()
        let old = makeWallpaperWindow()
        defer { old.close() }
        let clock = ManualDistortionClock()
        var finished = 0
        let transition = try #require(try makeTransition(oldWindow: old, renderer: renderer, clock: clock) {
            finished += 1
        })
        #expect(transition.start())
        let failure = try #require(renderer.failures.first)
        failure()
        #expect(finished == 1 && transition.isFinished && !clock.isRunning && transition.compositeWindow == nil)
        renderer.failures.forEach { $0() }
        #expect(finished == 1)
    }
}
