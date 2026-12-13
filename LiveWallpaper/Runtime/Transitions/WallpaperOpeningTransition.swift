import AppKit
import LiveWallpaperCore
import QuartzCore

/// Uncovers a freshly prepared wallpaper window with a Metal-drawn layer mask while an overlay
/// window darkens the still-covered desktop and draws the light.
@MainActor
final class WallpaperOpeningTransition {
    private let window: NSWindow
    private let driver: WallpaperMaskProgressDriver
    private let makeClock: @MainActor (NSWindow) -> any WallpaperTransitionClock
    private var clock: (any WallpaperTransitionClock)?
    private let onFinish: @MainActor () -> Void
    private let finishDeadline: Duration
    private var deadlineTask: Task<Void, Never>?
    private var orderFrontObserver: NSObjectProtocol?
    private(set) var isFinished = false

    var shaders: WallpaperMaskShaders {
        driver.shaders
    }

    var duration: TimeInterval {
        driver.duration
    }

    var uniforms: WallpaperTransitionUniforms {
        driver.uniforms
    }

    var lightWindow: NSWindow? {
        driver.lightWindow
    }

    /// nil when there is nothing to mask or no Metal renderer; the caller fades the window in instead.
    init?(
        shaders: WallpaperMaskShaders,
        duration: TimeInterval,
        window: NSWindow,
        renderer: (any WallpaperTransitionRendering)?,
        span: WallpaperSpanStart? = nil,
        region: WallpaperCanvasRegion? = nil,
        makeClock: @escaping @MainActor (NSWindow) -> any WallpaperTransitionClock,
        finishDeadline: Duration? = nil,
        onFinish: @escaping @MainActor () -> Void
    ) {
        guard let renderer, let contentView = window.contentView,
              contentView.bounds.width.isFinite, contentView.bounds.height.isFinite,
              contentView.bounds.width > 0, contentView.bounds.height > 0,
              duration.isFinite, duration > 0 else { return nil }
        self.window = window
        driver = WallpaperMaskProgressDriver(
            shaders: shaders,
            duration: duration,
            renderer: renderer,
            bounds: contentView.bounds.size,
            span: span,
            region: region
        )
        self.makeClock = makeClock
        self.onFinish = onFinish
        self.finishDeadline = finishDeadline ?? .seconds(duration + 0.5)
        driver.onAsyncFailure = { [weak self] in self?.finish() }
    }

    /// false attaches no mask or light window and leaves `alphaValue` untouched.
    @discardableResult
    func start() -> Bool {
        guard !isFinished, driver.maskLayer == nil,
              let contentView = window.contentView,
              contentView.bounds.width.isFinite, contentView.bounds.height.isFinite,
              contentView.bounds.width > 0, contentView.bounds.height > 0,
              driver.prepare() else { return false }
        contentView.wantsLayer = true
        guard let host = contentView.layer else { return false }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let attached = driver.attach(
            to: host,
            backingScale: window.backingScaleFactor,
            lightFrame: window.frame,
            lightLevel: WallpaperRevealTransition.overlayLevel(above: [window])
        )
        CATransaction.commit()
        guard attached else { return false }
        // Window alpha does not ride the CA transaction; raised before the commit it can show one unmasked frame.
        window.alphaValue = 1

        orderFrontObserver = NotificationCenter.default.addObserver(
            forName: VideoWallpaperWindow.didOrderFrontNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard let object = notification.object else { return }
            let identity = ObjectIdentifier(object as AnyObject)
            MainActor.assumeIsolated {
                guard let self, identity == ObjectIdentifier(self.window) else { return }
                self.restackLight()
            }
        }
        restackLight()
        let deadline = finishDeadline
        deadlineTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: deadline) } catch { return }
            self?.finish()
        }
        // The wallpaper window has only just left alpha 0, so its own display link is not relied on.
        let clock = makeClock(lightWindow ?? window)
        self.clock = clock
        clock.start { [weak self] time in
            self?.advance(to: time)
        }
        return true
    }

    func advance(to time: CFTimeInterval) {
        guard !isFinished else { return }
        if !driver.advance(to: time) {
            finish()
        }
    }

    isolated deinit {
        // Unstarted, it owns nothing yet and must leave `alphaValue` to the caller's fade.
        guard !isFinished, driver.maskLayer != nil else { return }
        tearDown()
    }

    /// Idempotent. Leaves the wallpaper fully shown and closes the light overlay.
    func finish() {
        guard !isFinished else { return }
        tearDown()
        onFinish()
    }

    private func tearDown() {
        isFinished = true
        deadlineTask?.cancel()
        deadlineTask = nil
        clock?.stop()
        if let orderFrontObserver {
            NotificationCenter.default.removeObserver(orderFrontObserver)
        }
        orderFrontObserver = nil
        driver.detach()
        window.alphaValue = 1
    }

    private func restackLight() {
        guard !isFinished, let lightWindow else { return }
        lightWindow.level = WallpaperRevealTransition.overlayLevel(above: [window])
        lightWindow.orderFrontRegardless()
    }
}

struct WallpaperOpeningClaim {
    let effect: WallpaperOpeningEffect
    let barrier: WallpaperStartBarrier
}

/// The displays present at launch, each allowed to play the launch opening once.
@MainActor
final class WallpaperOpeningBatch {
    let barrier: WallpaperStartBarrier
    private let effect: WallpaperOpeningEffect
    private var unclaimed: Set<CGDirectDisplayID>
    private let deadline: ContinuousClock.Instant
    private let now: () -> ContinuousClock.Instant

    init(
        displayIDs: Set<CGDirectDisplayID>,
        effect: WallpaperOpeningEffect,
        lifetime: Duration = .seconds(60),
        barrier: WallpaperStartBarrier = WallpaperStartBarrier(),
        now: @escaping () -> ContinuousClock.Instant = { .now }
    ) {
        self.effect = effect
        self.barrier = barrier
        unclaimed = displayIDs
        self.now = now
        deadline = now().advanced(by: lifetime)
    }

    /// nil when the display was not present at launch, already claimed, or the lifetime has passed.
    func claim(_ displayID: CGDirectDisplayID) -> WallpaperOpeningClaim? {
        guard now() <= deadline, unclaimed.remove(displayID) != nil else { return nil }
        return WallpaperOpeningClaim(effect: effect, barrier: barrier)
    }
}
