import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import Metal
import QuartzCore
import Testing

@MainActor
private final class DistortionScreenClock: WallpaperTransitionClock {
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

/// Every clock a screen asked for, oldest first.
@MainActor
private final class DistortionClockFactory {
    private(set) var clocks: [DistortionScreenClock] = []

    func make() -> DistortionScreenClock {
        let clock = DistortionScreenClock()
        clocks.append(clock)
        return clock
    }
}

/// Calls from all sessions of one test, in order.
@MainActor
private final class DistortionEventLog {
    var entries: [String] = []
}

@MainActor
private final class DistortionTestSession: WallpaperRuntimeSession {
    struct CaptureRequest: Equatable {
        let pixelFormat: MTLPixelFormat
        let colorSpace: String?
    }

    let name: String
    let wallpaperType: WallpaperType
    let wallpaperWindow: NSWindow?
    let videoPlayer: WallpaperVideoPlayer? = nil
    var summary: WallpaperSessionSummary {
        .notConfigured
    }

    /// nil = the session has no frame to give.
    var capture: WallpaperFrameCapture?
    /// Capture waits until `releaseCapture()`; a release that comes first lets every later capture through.
    var holdsCapture = false
    var onProfile: ((WallpaperPerformanceProfile) -> Void)?
    private let log: DistortionEventLog
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private(set) var holds: [Bool] = []
    private(set) var profiles: [WallpaperPerformanceProfile] = []
    private(set) var captureRequests: [CaptureRequest] = []
    private(set) var cleanupCallCount = 0
    private(set) var alphaAtCleanup: CGFloat?

    init(_ name: String, type: WallpaperType = .scene, capture: WallpaperFrameCapture?, log: DistortionEventLog) {
        self.name = name
        wallpaperType = type
        self.capture = capture
        self.log = log
        wallpaperWindow = VideoWallpaperWindow(frame: NSRect(x: 0, y: 0, width: 64, height: 36))
    }

    func show() {}
    func updateFrame(to _: CGRect) {}
    func prepareForDisplay(timeout _: Duration) async -> WallpaperPreparationResult {
        .ready
    }

    func applyPerformanceProfile(_ profile: WallpaperPerformanceProfile) {
        profiles.append(profile)
        log.entries.append("\(name).profile(\(profile))")
        onProfile?(profile)
    }

    func setTransitionHold(_ held: Bool) {
        holds.append(held)
        log.entries.append("\(name).hold(\(held))")
    }

    func captureDisplayedFrame(device _: any MTLDevice, pixelFormat: MTLPixelFormat, colorSpace: CGColorSpace) async -> WallpaperFrameCapture? {
        captureRequests.append(CaptureRequest(pixelFormat: pixelFormat, colorSpace: colorSpace.name as String?))
        log.entries.append("\(name).capture")
        if holdsCapture {
            await withCheckedContinuation { waiting.append($0) }
        }
        return capture
    }

    func releaseCapture() {
        holdsCapture = false
        let waiting = waiting
        self.waiting.removeAll()
        waiting.forEach { $0.resume() }
    }

    func cleanup() {
        cleanupCallCount += 1
        alphaAtCleanup = wallpaperWindow?.alphaValue
        log.entries.append("\(name).cleanup")
        wallpaperWindow?.close()
    }
}

@Suite("Wallpaper distortion on Screen", .serialized)
@MainActor
struct WallpaperDistortionScreenTests {
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    private func makeCapture(
        pixelFormat: MTLPixelFormat = .bgra8Unorm,
        color: MTLClearColor = MTLClearColor(red: 0.8, green: 0.4, blue: 0.2, alpha: 1),
        colorSpace: CGColorSpace? = WallpaperDistortionScreenTests.sRGB
    ) throws -> WallpaperFrameCapture {
        let device = try #require(WallpaperDistortionRenderer.shared?.device)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat, width: 96, height: 54, mipmapped: false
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
        return WallpaperFrameCapture(texture: texture, colorSpace: colorSpace, isEDR: false)
    }

    private func makeScreen(
        plan: WallpaperTransitionPlan = .distortion(.ripple),
        clocks: DistortionClockFactory,
        lowPower: Bool = false
    ) throws -> Screen {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        screen.transitionEnvironment = WallpaperTransitionEnvironment(
            lowPowerMode: { lowPower }, plan: { _, _ in plan }, makeClock: { _ in clocks.make() }
        )
        return screen
    }

    /// Polls; `Issue.record`s and returns false after `timeout`.
    @discardableResult
    private func waitUntil(
        _ what: String,
        timeout: Duration = .seconds(5),
        _ condition: () -> Bool
    ) async throws -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("Timed out waiting for \(what)")
                return false
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    /// Lets every task queued on the main actor run a few turns.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(100))
    }

    private func incomingCapture() throws -> WallpaperFrameCapture {
        try makeCapture(color: MTLClearColor(red: 0.1, green: 0.3, blue: 0.9, alpha: 1))
    }

    @Test("A side with no frame falls back to the crossfade after releasing the incoming hold",
          .timeLimit(.minutes(1)), arguments: [true, false])
    func missingFrameCrossfades(oldMissing: Bool) async throws {
        let log = DistortionEventLog()
        let clocks = DistortionClockFactory()
        let screen = try makeScreen(clocks: clocks, lowPower: true)
        let old = try DistortionTestSession("old", capture: oldMissing ? nil : makeCapture(), log: log)
        let new = try DistortionTestSession("new", capture: oldMissing ? incomingCapture() : nil, log: log)
        defer { screen.resetRuntimeSession() }
        screen.installRuntimeSession(old)
        screen.installRuntimeSession(new)

        try await waitUntil("the fallback") { screen.pendingDistortions.isEmpty }
        #expect(new.holds == [true, false])
        #expect(old.profiles == [.suspended])
        let release = try #require(log.entries.firstIndex(of: "new.hold(false)"))
        let suspend = try #require(log.entries.firstIndex(of: "old.profile(suspended)"))
        #expect(release < suspend)
        #expect(screen.distortionTransitions.isEmpty && clocks.clocks.isEmpty)
        #expect(old.cleanupCallCount == 0 && screen.retiringSessions[ObjectIdentifier(old)] != nil)

        try await waitUntil("the crossfade to end") { old.cleanupCallCount > 0 }
        try await settle()
        #expect(old.cleanupCallCount == 1 && screen.retiringSessions.isEmpty)
        #expect(new.cleanupCallCount == 0)
    }

    @Test("Removing the display while frames are captured tears down both sessions; late frames change nothing",
          .timeLimit(.minutes(1)))
    func resetDuringCapture() async throws {
        let log = DistortionEventLog()
        let clocks = DistortionClockFactory()
        let screen = try makeScreen(clocks: clocks)
        let old = try DistortionTestSession("old", capture: makeCapture(), log: log)
        let new = try DistortionTestSession("new", capture: incomingCapture(), log: log)
        old.holdsCapture = true
        defer {
            old.releaseCapture()
            screen.resetRuntimeSession()
        }
        screen.installRuntimeSession(old)
        screen.installRuntimeSession(new)
        try await waitUntil("the old capture") { !old.captureRequests.isEmpty }

        screen.resetRuntimeSession()

        #expect(old.cleanupCallCount == 1)
        #expect(new.holds == [true, false] && new.cleanupCallCount == 1)
        let release = try #require(log.entries.firstIndex(of: "new.hold(false)"))
        let cleanup = try #require(log.entries.firstIndex(of: "new.cleanup"))
        #expect(release < cleanup)
        #expect(screen.pendingDistortions.isEmpty && screen.retiringSessions.isEmpty)

        let settledLog = log.entries
        old.releaseCapture()
        try await settle()
        #expect(screen.distortionTransitions.isEmpty && clocks.clocks.isEmpty)
        #expect(old.cleanupCallCount == 1 && new.cleanupCallCount == 1)
        #expect(old.profiles.isEmpty)
        #expect(log.entries.dropFirst(settledLog.count).allSatisfy { $0.hasSuffix(".capture") })
    }

    @Test("A second swap mid-distortion ends the first one and starts the next", .timeLimit(.minutes(1)))
    func swapDuringPlayback() async throws {
        let log = DistortionEventLog()
        let clocks = DistortionClockFactory()
        let screen = try makeScreen(clocks: clocks)
        let first = try DistortionTestSession("first", capture: makeCapture(), log: log)
        let second = try DistortionTestSession("second", capture: incomingCapture(), log: log)
        let third = try DistortionTestSession("third", capture: makeCapture(), log: log)
        defer { screen.resetRuntimeSession() }
        screen.installRuntimeSession(first)
        screen.installRuntimeSession(second)
        try await waitUntil("the first composite") { screen.distortionTransitions[ObjectIdentifier(first)] != nil }
        let firstTransition = try #require(screen.distortionTransitions[ObjectIdentifier(first)])
        let firstComposite = try #require(firstTransition.compositeWindow)
        let firstClock = try #require(clocks.clocks.last)
        firstClock.fire(0)
        firstClock.fire(firstTransition.duration / 3)

        screen.installRuntimeSession(third)

        #expect(firstTransition.isFinished && !firstClock.isRunning)
        #expect(first.cleanupCallCount == 1 && first.alphaAtCleanup == 0)
        #expect(!firstComposite.isVisible)
        #expect(second.holds == [true, false, true])
        #expect(third.holds == [true])
        #expect(screen.pendingDistortions.keys.contains(ObjectIdentifier(second)))

        try await waitUntil("the second composite") {
            screen.distortionTransitions[ObjectIdentifier(second)]?.compositeWindow != nil
        }
        #expect(second.profiles == [.suspended] && second.cleanupCallCount == 0)
        #expect(clocks.clocks.count == 2)
    }
}
