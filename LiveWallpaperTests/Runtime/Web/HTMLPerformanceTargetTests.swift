import AppKit
import Foundation
import JavaScriptCore
import LiveWallpaperCore
import Testing
import WebKit
@testable import LiveWallpaper

/// WebKit exposes no frame-rate knob — `WKWebpagePreferences` has none, and
/// `setAllMediaPlaybackSuspended` is documented as "audio or video presentation",
/// so it cannot touch canvas/WebGL. The ceiling lands on the injected rAF gate.
@MainActor
@Suite("HTML performance target")
struct HTMLPerformanceTargetTests {
    @Test("A ceiling at the panel's own rate, and an unset one, install no gate")
    func fullRateInstallsNoGate() {
        #expect(
            HTMLFramePacingPolicy.minimumFrameIntervalMilliseconds(
                forCeiling: 60, displayRefreshRate: 60
            ) == 0
        )
        #expect(
            HTMLFramePacingPolicy.minimumFrameIntervalMilliseconds(
                forCeiling: nil, displayRefreshRate: 60
            ) == 0
        )
        // WPE web wallpapers read `applyGeneralProperties({fps})` as their tempo
        // and have no "as fast as the display" value.
        #expect(HTMLFramePacingPolicy.wallpaperEngineFPS(forCeiling: nil) == 60)
        #expect(HTMLFramePacingPolicy.wallpaperEngineFPS(forCeiling: 30) == 30)
    }

    /// Covers the frames that receive the injected script (`forMainFrameOnly: false`)
    /// — not a claim about frames WebKit never injects.
    @Test("The main frame relays the ceiling down to child frames")
    func mainFrameRelaysTheCeilingToChildFrames() throws {
        let context = try makeRafHarness()
        context.evaluateScript("window.__lwSetRafTargetInterval__(33.333);")

        #expect(context.exception?.toString() == nil)
        #expect(context.evaluateScript("pacingPostedToChildren.length")?.toInt32() == 1)
        #expect(
            context.evaluateScript("pacingPostedToChildren[0].intervalMs")?.toDouble() == 33.333
        )
    }

    @Test("A child frame asks its parent for the pacing as soon as it is injected")
    func childFrameAsksItsParentOnInstall() throws {
        let context = try makeRafHarness(isTopFrame: false)

        #expect(context.exception?.toString() == nil)
        #expect(context.evaluateScript("postedToParent.length")?.toInt32() == 1)
        #expect(
            context.evaluateScript("postedToParent[0].__lwPacingRequest__")?.toBool() == true
        )
    }

    @Test("Throttle updates while suspended take effect on resume", arguments: [1, 2])
    func suspendedThrottleChangesApplyOnResume(ratio: Int) throws {
        let context = try makeRafHarness()
        context.evaluateScript("""
        startLoop();
        window.__lwSuspend__();
        window.__lwSetRafThrottle__(\(ratio));
        run(10, 1000 / 60);
        """)
        #expect(context.evaluateScript("dispatched")?.toInt32() == 0)
        context.evaluateScript("window.__lwResume__(); run(60, 1000 / 60);")
        #expect(context.exception?.toString() == nil)
        #expect(context.evaluateScript("dispatched")?.toInt32() == Int32(60 / ratio))
    }

    /// Control group: without the signal the same suspended session stays warm,
    /// so the assertions above are pinned to the pressure and not to the suspend.
    @Test("A suspended HTML session with no pressure signal is not made eligible")
    func suspendedSessionWithoutPressureStaysWarm() {
        let harness = PressureHarness()
        defer { harness.session.cleanup() }

        harness.session.applyPerformanceProfile(.suspended)

        #expect(harness.target.eligibility.isEmpty)
    }

    @Test("Critical pressure drops the document, and the resume rebuilds it")
    func criticalPressureDropsAndRestoresTheDocument() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LWHTMLPacing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("<html><body>live</body></html>".utf8)
            .write(to: folder.appendingPathComponent("index.html"))
        let bookmark = try #require(ResourceUtilities.createBookmark(for: folder))
        let source = HTMLSource.folder(bookmarkData: bookmark, indexFileName: "index.html")

        let view = HTMLWallpaperView(frame: CGRect(x: 0, y: 0, width: 64, height: 64))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 64, height: 64),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        let session = AmbientWallpaperSession(
            window: window,
            wallpaperType: .html,
            performanceTarget: view
        )
        defer { session.cleanup() }

        view.loadSource(source)
        try await poll("the source finishes loading") {
            view.completedNavigationGeneration == view.preparationGeneration
        }

        session.applyPerformanceProfile(.suspended)
        pushCriticalMemoryPressure(true, to: session)
        try await poll("the document is dropped for hibernation") {
            view.webView.url == HTMLWallpaperView.aboutBlank
        }

        session.applyPerformanceProfile(.quality)
        pushCriticalMemoryPressure(false, to: session)
        try await poll("the source is rebuilt on the way back") {
            view.webView.url?.scheme == FolderURLSchemeHandler.scheme
        }
    }

    /// The cover is a `takeSnapshot` round trip, so every reason to hibernate has to
    /// be re-read when the reply lands.
    @Test("A pressure clear inside the cover request leaves the document alone")
    func pressureClearInsideTheCoverRequestKeepsTheDocument() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LWHTMLCover-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("<html><body>live</body></html>".utf8)
            .write(to: folder.appendingPathComponent("index.html"))
        let bookmark = try #require(ResourceUtilities.createBookmark(for: folder))
        let source = HTMLSource.folder(bookmarkData: bookmark, indexFileName: "index.html")

        let view = HTMLWallpaperView(frame: CGRect(x: 0, y: 0, width: 256, height: 256))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 256, height: 256),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        let session = AmbientWallpaperSession(
            window: window,
            wallpaperType: .html,
            performanceTarget: view,
            // The manual-pause dwell must not fire during the test; the point is
            // that the wallpaper still has that whole dwell left.
            userPauseHibernationDelay: .seconds(600)
        )
        defer { session.cleanup() }

        view.loadSource(source)
        try await poll("the source finishes loading") {
            view.completedNavigationGeneration == view.preparationGeneration
        }

        session.applyPerformanceProfile(.suspended)
        try await poll("the suspend snapshot lands") { view.isSnapshotOverlayPresenting }
        // `presentHibernationCover` answers synchronously while the overlay is up, so
        // the overlay is hidden first to model pressure arriving before it settled.
        view.hideSnapshotOverlay()

        pushCriticalMemoryPressure(true, to: session)
        try await spinUntil("the cover request is in flight") {
            view.hibernationState.isPresentingCover
        }
        // No suspension point between these two lines, so the clear provably
        // lands while the snapshot reply is still outstanding rather than after.
        #expect(view.hibernationState.isPresentingCover)
        pushCriticalMemoryPressure(false, to: session)

        try await poll("the cover reply lands") { !view.hibernationState.isPresentingCover }
        #expect(
            view.webView.url != HTMLWallpaperView.aboutBlank,
            "the teardown ran on a wallpaper that is no longer eligible"
        )
        #expect(view.hibernationState.phase == .live)
    }

    // MARK: - Harnesses

    /// Yields rather than sleeps: the window this waits for is one main-actor
    /// job wide, and a millisecond poll would step over it.
    private func spinUntil(
        _ what: String,
        iterations: Int = 100_000,
        _ condition: @MainActor () -> Bool
    ) async throws {
        for _ in 0..<iterations {
            if condition() { return }
            await Task.yield()
        }
        Issue.record("Spun out waiting for: \(what)")
        throw HarnessError.timedOut(what)
    }

    private func poll(
        _ what: String,
        timeout: Duration = .seconds(10),
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for: \(what)")
        throw HarnessError.timedOut(what)
    }

    private enum HarnessError: Error {
        case timedOut(String)
    }

    /// Dispatched exactly the way both `ScreenManager` sites do — through the
    /// capability protocol on an erased session — so a dropped conformance fails here.
    private func pushCriticalMemoryPressure(
        _ active: Bool,
        to session: any WallpaperRuntimeSession
    ) {
        (session as? any WallpaperCriticalMemoryPressureResponding)?
            .setCriticalMemoryPressureActive(active)
    }

    /// Stubs the globals the lifecycle controller patches at document start, plus
    /// a driven rAF clock: `tick` is the display's vsync, `run` a stretch of them.
    private func makeRafHarness(isTopFrame: Bool = true) throws -> JSContext {
        let context = try #require(JSContext())
        context.evaluateScript(
            """
            var window = this;
            var now = 0;
            window.performance = { now: function () { return now; } };

            var nativeTimers = {};
            var nextNativeTimerId = 1;
            window.setTimeout = function (callback) {
                var id = nextNativeTimerId++;
                nativeTimers[id] = callback;
                return id;
            };
            window.clearTimeout = function (id) { delete nativeTimers[id]; };
            window.setInterval = window.setTimeout;
            window.clearInterval = window.clearTimeout;

            var rafPending = [];
            var rafNextId = 1;
            window.requestAnimationFrame = function (cb) {
                var id = rafNextId++;
                rafPending.push({ id: id, cb: cb });
                return id;
            };
            window.cancelAnimationFrame = function (id) {
                for (var i = 0; i < rafPending.length; i++) {
                    if (rafPending[i].id === id) { rafPending.splice(i, 1); return; }
                }
            };
            var dispatched = 0;
            function startLoop() {
                function frame(t) {
                    dispatched += 1;
                    window.requestAnimationFrame(frame);
                }
                window.requestAnimationFrame(frame);
            }
            function tick(intervalMs) {
                now += intervalMs;
                var due = rafPending;
                rafPending = [];
                for (var i = 0; i < due.length; i++) due[i].cb(now);
            }
            function run(frames, intervalMs) {
                for (var i = 0; i < frames; i++) tick(intervalMs);
            }

            var messageListeners = [];
            window.addEventListener = function (type, handler) {
                if (type === 'message') messageListeners.push(handler);
            };
            function deliverMessage(data, source) {
                for (var i = 0; i < messageListeners.length; i++) {
                    messageListeners[i]({ data: data, source: source });
                }
            }

            var pacingPostedToChildren = [];
            var childFrame = {
                postMessage: function (message) {
                    if (message.__lwPacing__) pacingPostedToChildren.push(message.__lwPacing__);
                }
            };

            function Event(type) { this.type = type; }
            function Document() {}
            var document = Object.create(Document.prototype);
            var installedStyle = null;
            document.dispatchEvent = function () {};
            document.getElementById = function () { return installedStyle; };
            document.createElement = function () { return { id: '', textContent: '' }; };
            document.querySelectorAll = function () { return []; };
            document.documentElement = {
                classList: { toggle: function () {} },
                appendChild: function (element) { installedStyle = element; }
            };
            document.head = { appendChild: function (element) { installedStyle = element; } };

            function NativeWorker() {
                this.postMessage = function () {};
                this.terminate = function () {};
            }
            window.Worker = NativeWorker;
            """
        )
        if isTopFrame {
            context.evaluateScript(
                "window.top = window; window.parent = window; window.frames = [childFrame];"
            )
        } else {
            context.evaluateScript(
                """
                var postedToParent = [];
                var parentFrame = {
                    postMessage: function (message) { postedToParent.push(message); }
                };
                window.top = { name: 'top' };
                window.parent = parentFrame;
                window.frames = [];
                """
            )
        }
        context.evaluateScript(
            HTMLWallpaperRuntimeScript.lifecycleController(aggressiveSuspend: false)
        )
        #expect(context.exception?.toString() == nil)
        return context
    }
}

@MainActor
private final class RecordingHTMLPerformanceTarget:
    WallpaperPerformanceConfigurable,
    WallpaperHibernationEligible,
    HTMLWallpaperFrameRateTargeting
{
    private(set) var profiles: [WallpaperPerformanceProfile] = []
    private(set) var eligibility: [Bool] = []
    private(set) var immediate: [Bool] = []
    private(set) var targets: [Int] = []

    func applyPerformanceProfile(_ profile: WallpaperPerformanceProfile) {
        profiles.append(profile)
    }

    func setHibernationEligible(_ eligible: Bool, immediately: Bool) {
        eligibility.append(eligible)
        immediate.append(immediately)
    }

    func setTargetFrameRate(_ framesPerSecond: Int) {
        targets.append(framesPerSecond)
    }
}

@MainActor
private struct PressureHarness {
    let target = RecordingHTMLPerformanceTarget()
    let session: AmbientWallpaperSession

    func pushCriticalMemoryPressure(_ active: Bool) {
        let runtime: any WallpaperRuntimeSession = session
        (runtime as? any WallpaperCriticalMemoryPressureResponding)?
            .setCriticalMemoryPressureActive(active)
    }

    init() {
        session = AmbientWallpaperSession(
            window: NSWindow(),
            wallpaperType: .html,
            performanceTarget: target,
            // Longer than any test could wait out, so only the immediate
            // handover can produce an eligibility push.
            userPauseHibernationDelay: .seconds(600)
        )
    }
}
