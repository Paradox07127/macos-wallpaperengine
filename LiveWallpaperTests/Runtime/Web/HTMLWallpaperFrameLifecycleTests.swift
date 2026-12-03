import Testing
import Foundation
import JavaScriptCore
import WebKit
import LiveWallpaperCore
@testable import LiveWallpaper

private func makeLifecycleHarnessContext(isTopFrame: Bool) throws -> JSContext {
    let context = try #require(JSContext())
    context.evaluateScript(
        """
        var window = this;
        var nativeTimers = {};
        var nextNativeTimerId = 1;
        window.performance = { now: function () { return 100; } };
        window.setTimeout = function (callback, delay) {
            var id = nextNativeTimerId++;
            nativeTimers[id] = callback;
            return id;
        };
        window.clearTimeout = function (id) { delete nativeTimers[id]; };
        window.setInterval = window.setTimeout;
        window.clearInterval = window.clearTimeout;
        window.requestAnimationFrame = function () { return 1; };
        window.cancelAnimationFrame = function () {};

        var messageListeners = [];
        window.addEventListener = function (type, handler) {
            if (type === 'message') messageListeners.push(handler);
        };
        function deliverMessage(data, source) {
            for (var i = 0; i < messageListeners.length; i++) {
                messageListeners[i]({ data: data, source: source });
            }
        }

        var postedToChildren = [];
        var childFrame = {
            postMessage: function (message) { postedToChildren.push(message.__lwLifecycle__); }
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

        var workerMessages = [];
        var liveWorkers = 0;
        function NativeWorker() {
            liveWorkers += 1;
            this.postMessage = function (message) { workerMessages.push(message.type); };
            this.terminate = function () { liveWorkers -= 1; };
        }
        window.Worker = NativeWorker;
        """
    )
    if isTopFrame {
        context.evaluateScript("window.top = window; window.parent = window; window.frames = [childFrame];")
    } else {
        context.evaluateScript(
            """
            var parentFrame = { postMessage: function () {} };
            window.top = { name: 'top' };
            window.parent = parentFrame;
            window.frames = [];
            """
        )
    }
    return context
}

@Suite("HTML wallpaper subframe and worker lifecycle")
struct HTMLWallpaperFrameLifecycleTests {
    @Test("A child frame suspends on its parent's relay and ignores other senders")
    func childFrameHonoursParentRelayOnly() throws {
        let context = try makeLifecycleHarnessContext(isTopFrame: false)
        context.evaluateScript(
            HTMLWallpaperRuntimeScript.lifecycleController(aggressiveSuspend: false)
        )
        #expect(context.exception?.toString() == nil)

        context.evaluateScript(
            """
            deliverMessage({ __lwLifecycle__: 'suspend' }, { name: 'stranger' });
            var hiddenAfterStranger = document.hidden === true;
            deliverMessage({ __lwLifecycle__: 'suspend' }, parentFrame);
            var hiddenAfterParent = document.hidden === true;
            deliverMessage({ __lwLifecycle__: 'resume' }, parentFrame);
            var hiddenAfterResume = document.hidden === true;
            """
        )

        #expect(context.exception?.toString() == nil)
        #expect(context.objectForKeyedSubscript("hiddenAfterStranger")?.toBool() == false)
        #expect(context.objectForKeyedSubscript("hiddenAfterParent")?.toBool() == true)
        #expect(context.objectForKeyedSubscript("hiddenAfterResume")?.toBool() == false)
    }

    @Test("A late child frame receives its parent's current suspended phase")
    func lateChildReceivesCurrentSuspendedPhase() throws {
        let context = try makeLifecycleHarnessContext(isTopFrame: true)
        context.evaluateScript(HTMLWallpaperRuntimeScript.lifecycleController(aggressiveSuspend: false))
        context.evaluateScript("""
        window.__lwSuspend__();
        postedToChildren = [];
        deliverMessage({ __lwPacingRequest__: true }, childFrame);
        """)

        #expect(context.exception == nil)
        #expect(context.evaluateScript("postedToChildren.indexOf('suspend') >= 0")?.toBool() == true)

        context.evaluateScript("""
        postedToChildren = [];
        deliverMessage({ __lwPacingRequest__: true }, { postMessage: function () { throw new Error('stranger'); } });
        """)
        #expect(context.exception == nil)
        #expect(context.evaluateScript("postedToChildren.length")?.toInt32() == 0)

        let child = try makeLifecycleHarnessContext(isTopFrame: false)
        child.evaluateScript("window.frames = [childFrame];")
        child.evaluateScript(HTMLWallpaperRuntimeScript.lifecycleController(aggressiveSuspend: false))
        child.evaluateScript("""
        deliverMessage({ __lwPacing__: { ratio: 1, intervalMs: 33 }, __lwLifecycle__: 'suspend' }, parentFrame);
        """)
        #expect(child.exception == nil)
        #expect(child.evaluateScript("document.hidden === true")?.toBool() == true)
        #expect(child.evaluateScript("postedToChildren.indexOf('resume')")?.toInt32() == -1)
    }

    @MainActor
    @Test("Mute and volume changes reseed the document-start audio script used by the next reload")
    func audioSettingChangesReseedDocumentStartScript() {
        let view = HTMLWallpaperView(frame: CGRect(x: 0, y: 0, width: 64, height: 64))
        defer { view.cleanup() }
        let controller = view.webView.configuration.userContentController
        var config = HTMLConfig()
        view.apply(config)

        config.muteAudio = true
        view.apply(config)
        let muted = HTMLWallpaperRuntimeScript.masterAudioController(initialVolume: 1, initialMuted: true)
        #expect(controller.userScripts.contains { $0.source == muted })

        config.audioVolume = 0.3
        view.apply(config)
        let quiet = HTMLWallpaperRuntimeScript.masterAudioController(initialVolume: 0.3, initialMuted: true)
        #expect(controller.userScripts.contains { $0.source == quiet })
        #expect(!controller.userScripts.contains { $0.source == muted })
    }
}

// MARK: - Criterion 3: absence-dwell hibernation ordering

@Suite("HTML wallpaper absence-dwell hibernation")
struct HTMLWallpaperHibernationStateTests {
    @Test("A snapshot reply from an abandoned dwell cannot decide for the next one")
    func staleSnapshotReplyIsRejected() {
        var state = HibernationPhase()
        #expect(state.begin() == .presentCover)
        let staleGeneration = state.generation

        state.noteRebuildStarted()
        #expect(state.begin() == .presentCover)
        #expect(state.generation != staleGeneration)

        #expect(state.coverDidPresent(true, generation: staleGeneration) == nil)
        #expect(state.phase == .live)
        #expect(state.coverDidPresent(true, generation: state.generation) == .releaseResources)
    }

    @Test("A resume while the cover is being captured cancels the teardown")
    func resumeDuringCaptureCancelsTeardown() {
        var state = HibernationPhase()
        #expect(state.begin() == .presentCover)
        let generation = state.generation

        #expect(state.requestRestore() == nil)

        #expect(state.coverDidPresent(true, generation: generation) == nil)
        #expect(state.phase == .live)
    }

    /// A suspend mid-restore must land on `.live`: the guards only arm from `.live`,
    /// so `.hibernated` would block the dwell that releases the rebuilt resources.
    @Test("A suspend during an in-flight restore returns to an armable phase")
    func suspendDuringRestoreStaysArmable() {
        var state = HibernationPhase()
        #expect(state.begin() == .presentCover)
        #expect(state.coverDidPresent(true, generation: state.generation) == .releaseResources)
        #expect(state.requestRestore() == .rebuild)

        state.noteSuspendedDuringRestore()
        #expect(state.phase == .live, "the rebuild in flight will make resources live")
        #expect(!state.isPresentingCover)
        #expect(state.begin() == .presentCover)
    }
}

// MARK: - Manual-pause deep hibernation (parity with the scene session)

/// The view's own dwell/cover/teardown live in `HTMLWallpaperHibernationStateTests`.
@MainActor
private final class RecordingHibernationTarget:
    WallpaperPerformanceConfigurable,
    WallpaperHibernationEligible
{
    private(set) var appliedProfiles: [WallpaperPerformanceProfile] = []
    private(set) var eligibilityPushes: [Bool] = []
    private(set) var immediatePushes: [Bool] = []

    var lastEligibility: Bool? { eligibilityPushes.last }
    var lastPushWasImmediate: Bool? { immediatePushes.last }

    func applyPerformanceProfile(_ profile: WallpaperPerformanceProfile) {
        appliedProfiles.append(profile)
    }

    func setHibernationEligible(_ eligible: Bool, immediately: Bool) {
        eligibilityPushes.append(eligible)
        immediatePushes.append(immediately)
    }
}

@MainActor
private struct ManualPauseHarness {
    let target: RecordingHibernationTarget
    let session: AmbientWallpaperSession

    init(userPauseHibernationDelay: Duration) {
        let target = RecordingHibernationTarget()
        self.target = target
        session = AmbientWallpaperSession(
            window: NSWindow(),
            wallpaperType: .html,
            performanceTarget: target,
            userPauseHibernationDelay: userPauseHibernationDelay
        )
    }

    static func poll(
        _ what: String,
        timeout: Duration = .seconds(3),
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("timed out waiting for \(what)")
    }
}

@MainActor
@Suite("HTML manual-pause hibernation")
struct HTMLManualPauseHibernationTests {
    @Test("Unpausing a hibernated wallpaper drops the eligibility and resumes it")
    func unpauseAfterHibernationRestores() async throws {
        let harness = ManualPauseHarness(userPauseHibernationDelay: .milliseconds(60))
        defer { harness.session.cleanup() }

        harness.session.pause()
        try await ManualPauseHarness.poll("eligibility after the pause dwell") {
            harness.target.lastEligibility == true
        }

        harness.session.play()

        #expect(harness.target.lastEligibility == false)
        #expect(harness.target.appliedProfiles.last == .quality)
        #expect(harness.session.isPlaying)
    }

    @Test("A policy suspend with play intent never arms the pause dwell")
    func policySuspendDoesNotArmPauseDwell() async throws {
        let harness = ManualPauseHarness(userPauseHibernationDelay: .milliseconds(60))
        defer { harness.session.cleanup() }

        harness.session.applyPerformanceProfile(.suspended)
        try await Task.sleep(for: .milliseconds(400))

        #expect(harness.session.userIntendsToPlay)
        #expect(!harness.target.eligibilityPushes.contains(true))
    }
}
