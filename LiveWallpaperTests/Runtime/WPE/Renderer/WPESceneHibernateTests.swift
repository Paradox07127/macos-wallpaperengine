#if !LITE_BUILD
import AppKit
import CoreGraphics
import Foundation
import LiveWallpaperCore
import LiveWallpaperProWPE
import Metal
import MetalKit
import os
import Testing
@testable import LiveWallpaper

@MainActor
@Suite("WPE deep hibernate", .serialized)
struct WPESceneHibernateTests {
    @Test("Hibernate releases the parity renderer and reload creates a loaded replacement")
    func hibernateReleasesAndReloadRestoresFrame() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let fixture = try ParityLifecycleFixture.make()
        defer { fixture.cleanup() }
        let surface = WPERenderSurface(frame: CGRect(x: 0, y: 0, width: 64, height: 64), device: device)
        let actor = WPEDisplayRenderActor(backing: .main)
        defer { Task { await actor.teardownRenderer(); await actor.shutdown() } }
        try await actor.adoptParity(fixture.inputs(surface: surface, actor: actor))
        try await actor.load()
        let before = try #require(await actor.rendererStateSnapshot()).currentLoadGeneration
        await actor.applyPerformanceProfile(.suspended)
        #expect(await actor.hibernate())
        #expect(await actor.rendererStateSnapshot()?.isLoaded == false)
        #expect(await actor.run { $0.parityDriverForTesting?.renderer == nil })
        await actor.renderFrame()
        #expect(await actor.run { $0.parityDriverForTesting?.renderer == nil })
        try await actor.reload()
        let after = try #require(await actor.rendererStateSnapshot()).currentLoadGeneration
        #expect(after != before)
        #expect(await actor.rendererStateSnapshot()?.isLoaded == true)
    }

    @Test("Hibernate refuses when nothing is loaded")
    func hibernateWithoutLoadIsRejected() async throws {
        let fixture = try ParityLifecycleFixture.make()
        defer { fixture.cleanup() }
        let surface = try WPERenderSurface(frame: CGRect(x: 0, y: 0, width: 64, height: 64), device: #require(MTLCreateSystemDefaultDevice()))
        let actor = WPEDisplayRenderActor(backing: .main)
        defer { Task { await actor.teardownRenderer(); await actor.shutdown() } }
        try await actor.adoptParity(fixture.inputs(surface: surface, actor: actor))
        #expect(await actor.hibernate() == false)
    }

    @Test("Session hibernates after the eligibility dwell and wakes with a reload")
    func sessionHibernatesAndWakes() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let fixture = try ParityLifecycleFixture.make()
        defer { fixture.cleanup() }
        let surface = WPERenderSurface(frame: CGRect(x: 0, y: 0, width: 64, height: 64), device: device)
        let actor = WPEDisplayRenderActor(backing: .main)

        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 64, height: 64),
            styleMask: .borderless,
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        let session = SceneWallpaperSession(
            window: window,
            renderActor: actor,
            surface: surface,
            audioCaptureDemandController: HibernateStubAudioDemand(),
            hibernationDelay: .milliseconds(50)
        )
        defer { session.cleanup() }
        session.startAdoptingParityScene(fixture.inputs(surface: surface, actor: actor))
        try await Self.poll("initial load") {
            await actor.rendererStateSnapshot()?.isLoaded == true
        }

        session.applyPerformanceProfile(.suspended)
        session.setHibernationEligible(true)
        try await Self.poll("hibernate after dwell") { session.isHibernated }
        let hibernatedSnapshot = await actor.rendererStateSnapshot()
        #expect(hibernatedSnapshot?.isLoaded == false)

        session.applyPerformanceProfile(.quality)
        try await Self.poll("wake reload") {
            // `&&`'s right operand is a non-async autoclosure, so the await
            // must live in its own statement.
            guard session.isHibernated == false else { return false }
            return await actor.rendererStateSnapshot()?.isLoaded == true
        }
        #expect(session.loadError == nil)
    }

    @Test("Testing reports count one attempt per session load and none while hibernated")
    func diagnosticAttemptsFollowSessionLoads() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let fixture = try ParityLifecycleFixture.make()
        defer { fixture.cleanup() }
        let surface = WPERenderSurface(frame: CGRect(x: 0, y: 0, width: 64, height: 64), device: device)
        let actor = WPEDisplayRenderActor(backing: .main)

        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 64, height: 64), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let session = SceneWallpaperSession(
            window: window,
            renderActor: actor,
            surface: surface,
            audioCaptureDemandController: HibernateStubAudioDemand(),
            hibernationDelay: .milliseconds(50)
        )
        defer { session.cleanup() }
        session.startAdoptingParityScene(fixture.inputs(surface: surface, actor: actor))
        try await Self.poll("initial load") {
            await actor.rendererStateSnapshot()?.isLoaded == true
        }
        await session.pollRendererState()
        let loaded = try #require(session.lastRecordedDiagnosticAttempt)

        session.applyPerformanceProfile(.suspended)
        session.setHibernationEligible(true)
        try await Self.poll("hibernate after dwell") { session.isHibernated }
        await session.pollRendererState()
        #expect(session.lastRecordedDiagnosticAttempt == loaded, "a hibernated poll recorded a new attempt")

        session.applyPerformanceProfile(.quality)
        try await Self.poll("wake reload") {
            guard session.isHibernated == false else { return false }
            return await actor.rendererStateSnapshot()?.isLoaded == true
        }
        await session.pollRendererState()
        let woken = try #require(session.lastRecordedDiagnosticAttempt)
        #expect(woken.session == loaded.session)
        #expect(woken.generation == loaded.generation + 1, "wake reload is one attempt: \(loaded) -> \(woken)")
    }

    @Test("The diagnostic poll leaves a hibernated renderer alone", .timeLimit(.minutes(1)))
    func diagnosticPollSkipsHibernatedRenderer() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let fixture = try ParityLifecycleFixture.make()
        defer { fixture.cleanup() }
        let surface = WPERenderSurface(frame: CGRect(x: 0, y: 0, width: 64, height: 64), device: device)
        let actor = WPEDisplayRenderActor(backing: .main)

        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 64, height: 64), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let session = SceneWallpaperSession(
            window: window,
            renderActor: actor,
            surface: surface,
            audioCaptureDemandController: HibernateStubAudioDemand(),
            hibernationDelay: .milliseconds(50)
        )
        defer { session.cleanup() }
        session.startAdoptingParityScene(fixture.inputs(surface: surface, actor: actor))
        try await Self.poll("initial load") {
            await actor.rendererStateSnapshot()?.isLoaded == true
        }
        await session.pollRendererState()
        let loadedDiagnostics = try #require(session.rendererDiagnostics?.parity)

        session.applyPerformanceProfile(.suspended)
        session.setHibernationEligible(true)
        try await Self.poll("hibernate after dwell") { session.isHibernated }
        let hibernated = try #require(await actor.rendererStateSnapshot())
        #expect(hibernated.parity == nil, "the released renderer must have no runtime diagnostics")

        try await Task.sleep(for: .seconds(4))
        #expect(session.rendererDiagnostics?.parity == loadedDiagnostics,
                "the 3 s diagnostic poll fetched a snapshot from the hibernated renderer")
    }

    @Test("Eligibility flapping cancels the dwell instead of hibernating")
    func eligibilityFlapCancelsDwell() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let fixture = try ParityLifecycleFixture.make()
        defer { fixture.cleanup() }
        let surface = WPERenderSurface(frame: CGRect(x: 0, y: 0, width: 64, height: 64), device: device)
        let actor = WPEDisplayRenderActor(backing: .main)

        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 64, height: 64),
            styleMask: .borderless,
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        let session = SceneWallpaperSession(
            window: window,
            renderActor: actor,
            surface: surface,
            audioCaptureDemandController: HibernateStubAudioDemand(),
            hibernationDelay: .milliseconds(80)
        )
        defer { session.cleanup() }
        session.startAdoptingParityScene(fixture.inputs(surface: surface, actor: actor))
        try await Self.poll("initial load") {
            await actor.rendererStateSnapshot()?.isLoaded == true
        }

        session.applyPerformanceProfile(.suspended)
        session.setHibernationEligible(true)
        session.setHibernationEligible(false)
        try await Task.sleep(for: .milliseconds(250))
        #expect(!session.isHibernated)
        let snapshot = await actor.rendererStateSnapshot()
        #expect(snapshot?.isLoaded == true)
    }

    @Test("Manually paused session hibernates after its own dwell and unpause reloads")
    func manualPauseHibernatesAfterOwnDwell() async throws {
        // Absence dwell is effectively infinite so only the pause class can fire.
        let harness = try HibernateSessionHarness.make(
            hibernationDelay: .seconds(3600),
            userPauseHibernationDelay: .milliseconds(50)
        )
        defer { harness.teardown() }
        let session = harness.session
        try await Self.poll("initial load") {
            await harness.actor.rendererStateSnapshot()?.isLoaded == true
        }

        session.pause()
        // Routine policy refreshes push absence ineligibility constantly; they
        // must not cancel the pause-class dwell.
        session.setHibernationEligible(false)
        try await Self.poll("hibernate after pause dwell") { session.isHibernated }
        let hibernatedSnapshot = await harness.actor.rendererStateSnapshot()
        #expect(hibernatedSnapshot?.isLoaded == false)

        session.play()
        try await Self.poll("wake reload after unpause") {
            guard session.isHibernated == false else { return false }
            return await harness.actor.rendererStateSnapshot()?.isLoaded == true
        }
        #expect(session.loadError == nil)
    }

    @Test("Unpausing before the pause dwell elapses cancels it")
    func unpauseBeforePauseDwellCancels() async throws {
        let harness = try HibernateSessionHarness.make(
            hibernationDelay: .seconds(3600),
            userPauseHibernationDelay: .milliseconds(120)
        )
        defer { harness.teardown() }
        let session = harness.session
        try await Self.poll("initial load") {
            await harness.actor.rendererStateSnapshot()?.isLoaded == true
        }

        session.pause()
        session.play()
        try await Task.sleep(for: .milliseconds(400))
        #expect(!session.isHibernated)
        let snapshot = await harness.actor.rendererStateSnapshot()
        #expect(snapshot?.isLoaded == true)
    }

    @Test("Critical memory pressure hibernates immediately, bypassing every dwell")
    func criticalPressureBypassesDwell() async throws {
        let harness = try HibernateSessionHarness.make(
            hibernationDelay: .seconds(3600),
            userPauseHibernationDelay: .seconds(3600)
        )
        defer { harness.teardown() }
        let session = harness.session
        try await Self.poll("initial load") {
            await harness.actor.rendererStateSnapshot()?.isLoaded == true
        }

        session.applyPerformanceProfile(.suspended)
        session.setCriticalMemoryPressureActive(true)
        try await Self.poll("immediate hibernate") { session.isHibernated }
        let hibernatedSnapshot = await harness.actor.rendererStateSnapshot()
        #expect(hibernatedSnapshot?.isLoaded == false)

        session.applyPerformanceProfile(.quality)
        try await Self.poll("wake reload after pressure clears") {
            guard session.isHibernated == false else { return false }
            return await harness.actor.rendererStateSnapshot()?.isLoaded == true
        }
        #expect(session.loadError == nil)
    }

    @Test("Critical pressure from the watcher hibernates an installed scene session")
    func criticalPressureWatcherHibernatesInstalledScene() async throws {
        let nsScreen = try #require(NSScreen.screens.first)
        let screen = Screen(nsScreen: nsScreen)
        let watcher = HibernateFakePressureWatcher()
        let harness = try HibernateSessionHarness.make(
            hibernationDelay: .seconds(3600),
            userPauseHibernationDelay: .seconds(3600)
        )
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            powerMonitor: FakePowerMonitor(),
            fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(),
            displayRegistry: FakeDisplayRegistry(screens: [screen]),
            memoryPressureWatcher: watcher,
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        defer {
            manager.tearDownForTermination()
            harness.fixture.cleanup()
        }
        let liveScreen = try #require(manager.screens.first(where: { $0.id == screen.id }))
        liveScreen.installRuntimeSession(harness.session)
        try await Self.poll("initial load") {
            await harness.actor.rendererStateSnapshot()?.isLoaded == true
        }

        watcher.emit(.critical)
        try await Self.poll("watcher-driven immediate hibernate") {
            harness.session.isHibernated
        }
        #expect(manager.memoryPressureLevel != .normal)
        let snapshot = await harness.actor.rendererStateSnapshot()
        #expect(snapshot?.isLoaded == false)
    }

    @Test("A scene installed while pressure is already critical still hibernates")
    func sessionInstalledUnderCriticalPressureHibernates() async throws {
        let nsScreen = try #require(NSScreen.screens.first)
        let screen = Screen(nsScreen: nsScreen)
        let watcher = HibernateFakePressureWatcher()
        let harness = try HibernateSessionHarness.make(
            hibernationDelay: .seconds(3600),
            userPauseHibernationDelay: .seconds(3600)
        )
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            powerMonitor: FakePowerMonitor(),
            fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(),
            displayRegistry: FakeDisplayRegistry(screens: [screen]),
            memoryPressureWatcher: watcher,
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        defer {
            manager.tearDownForTermination()
            harness.fixture.cleanup()
        }

        // Pressure is critical BEFORE the wallpaper exists — the restore-at-launch
        // and swap-in cases. A level-change-only push never reaches this session.
        watcher.emit(.critical)
        // The watcher hop is a MainActor Task: without this barrier the install races ahead
        // and the test degenerates into the already-covered "pressure after install" ordering.
        try await Self.poll("pressure applied before install") {
            manager.memoryPressureLevel != .normal
        }
        let liveScreen = try #require(manager.screens.first(where: { $0.id == screen.id }))
        liveScreen.installRuntimeSession(harness.session)
        try await Self.poll("initial load") {
            await harness.actor.rendererStateSnapshot()?.isLoaded == true
        }
        manager.refreshPerformancePolicyForAllScreens()

        try await Self.poll("hibernate under standing critical pressure") {
            harness.session.isHibernated
        }
        let snapshot = await harness.actor.rendererStateSnapshot()
        #expect(snapshot?.isLoaded == false)
    }

    @Test("Pressure returning to normal revokes the critical-pressure dwell")
    func normalPressureRevokesCriticalDwell() async throws {
        let nsScreen = try #require(NSScreen.screens.first)
        let screen = Screen(nsScreen: nsScreen)
        let watcher = HibernateFakePressureWatcher()
        // Long dwells: only the critical path could hibernate inside the poll
        // window, so a hibernate here proves the emergency outlived the emergency.
        let harness = try HibernateSessionHarness.make(
            hibernationDelay: .seconds(3600),
            userPauseHibernationDelay: .seconds(3600)
        )
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            powerMonitor: FakePowerMonitor(),
            fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(),
            displayRegistry: FakeDisplayRegistry(screens: [screen]),
            memoryPressureWatcher: watcher,
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        defer {
            manager.tearDownForTermination()
            harness.fixture.cleanup()
        }
        let liveScreen = try #require(manager.screens.first(where: { $0.id == screen.id }))
        liveScreen.installRuntimeSession(harness.session)
        try await Self.poll("initial load") {
            await harness.actor.rendererStateSnapshot()?.isLoaded == true
        }

        harness.session.pause()
        watcher.emit(.critical)
        watcher.emit(.normal)

        try? await Task.sleep(for: .milliseconds(1500))
        #expect(
            harness.session.isHibernated == false,
            "Critical-pressure dwell survived the pressure and hibernated on its 1s retry cadence, bypassing the manual-pause dwell"
        )
    }

    @Test("A wake reload that fails is retried once and heals the session")
    func failedWakeReloadRetriesAutomatically() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let fixture = try ParityLifecycleFixture.make()
        defer { fixture.cleanup() }
        let surface = WPERenderSurface(frame: CGRect(x: 0, y: 0, width: 64, height: 64), device: device)
        let actor = WPEDisplayRenderActor(backing: .main)

        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 64, height: 64),
            styleMask: .borderless,
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        let session = SceneWallpaperSession(
            window: window,
            renderActor: actor,
            surface: surface,
            audioCaptureDemandController: HibernateStubAudioDemand(),
            hibernationDelay: .milliseconds(50),
            wakeRetryDelay: .milliseconds(400)
        )
        defer { session.cleanup() }
        session.startAdoptingParityScene(fixture.inputs(surface: surface, actor: actor))
        try await Self.poll("initial load") {
            await actor.rendererStateSnapshot()?.isLoaded == true
        }

        session.applyPerformanceProfile(.suspended)
        session.setHibernationEligible(true)
        try await Self.poll("hibernate after dwell") { session.isHibernated }

        // Stashing the entry file makes exactly the wake reload fail; the wake
        // has no user behind it, so without a retry the session stays dead.
        let entry = fixture.root.appendingPathComponent("scene.json")
        let stash = fixture.root.appendingPathComponent("scene.json.stashed")
        try FileManager.default.moveItem(at: entry, to: stash)
        session.applyPerformanceProfile(.quality)
        try await Self.poll("wake reload fails") { session.loadError != nil }
        try FileManager.default.moveItem(at: stash, to: entry)

        try await Self.poll("automatic retry heals the session") {
            guard session.loadError == nil else { return false }
            return await actor.rendererStateSnapshot()?.isLoaded == true
        }
        #expect(!session.isHibernated)
    }

    @Test("A newer wake supersedes the retry still pending from the wake it replaced")
    func newerWakeSupersedesPendingRetry() async throws {
        let retryDelay = Duration.milliseconds(1500)
        let device = try #require(MTLCreateSystemDefaultDevice())
        let fixture = try ParityLifecycleFixture.make()
        defer { fixture.cleanup() }
        let surface = WPERenderSurface(frame: CGRect(x: 0, y: 0, width: 64, height: 64), device: device)
        let actor = WPEDisplayRenderActor(backing: .main)

        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 64, height: 64),
            styleMask: .borderless,
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        let session = SceneWallpaperSession(
            window: window,
            renderActor: actor,
            surface: surface,
            audioCaptureDemandController: HibernateStubAudioDemand(),
            hibernationDelay: .milliseconds(50),
            wakeRetryDelay: retryDelay
        )
        defer { session.cleanup() }
        session.startAdoptingParityScene(fixture.inputs(surface: surface, actor: actor))
        try await Self.poll("initial load") {
            await actor.rendererStateSnapshot()?.isLoaded == true
        }

        let entry = fixture.root.appendingPathComponent("scene.json")
        let stash = fixture.root.appendingPathComponent("scene.json.stashed")

        session.applyPerformanceProfile(.suspended)
        session.setHibernationEligible(true)
        try await Self.poll("first hibernate") { session.isHibernated }
        try FileManager.default.moveItem(at: entry, to: stash)
        session.applyPerformanceProfile(.quality)
        try await Self.poll("first wake fails") { session.loadError != nil }
        let firstRetryDeadline = ContinuousClock.now + retryDelay

        // Wake #2 must start inside wake #1's countdown; the extra hold keeps the two
        // retry deadlines far enough apart to tell them apart.
        try FileManager.default.moveItem(at: stash, to: entry)
        await session.retry()
        #expect(session.loadError == nil)
        try await Task.sleep(for: .milliseconds(900))
        session.applyPerformanceProfile(.suspended)
        session.setHibernationEligible(true)
        try await Self.poll("second hibernate") { session.isHibernated }
        try FileManager.default.moveItem(at: entry, to: stash)
        session.applyPerformanceProfile(.quality)
        try await Self.poll("second wake fails") { session.loadError != nil }
        let secondRetryDeadline = ContinuousClock.now + retryDelay

        // Between the two deadlines only wake #2 may still be alive: a stale wake #1 would
        // flip `isHibernated` behind the live wake's back and leave it set on a loaded session.
        try await Task.sleep(until: firstRetryDeadline + .milliseconds(400), clock: .continuous)
        #expect(
            ContinuousClock.now < secondRetryDeadline,
            "rig broken: the two retry windows overlapped, so this proves nothing"
        )
        #expect(!session.isHibernated, "a superseded wake acted after a newer wake replaced it")

        // The live wake's own give-up still restores the gate.
        try await Self.poll("live wake restores the hibernated gate") { session.isHibernated }
    }

    // MARK: - Helpers

    private static func poll(
        _ label: String,
        timeout: Duration = .seconds(10),
        until condition: @MainActor () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for: \(label)")
    }


}

@MainActor
private struct HibernateSessionHarness {
    let fixture: ParityLifecycleFixture
    let actor: WPEDisplayRenderActor
    let session: SceneWallpaperSession

    static func make(
        hibernationDelay: Duration,
        userPauseHibernationDelay: Duration
    ) throws -> Self {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let fixture = try ParityLifecycleFixture.make()
        let surface = WPERenderSurface(frame: CGRect(x: 0, y: 0, width: 64, height: 64), device: device)
        let actor = WPEDisplayRenderActor(backing: .main)

        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 64, height: 64),
            styleMask: .borderless,
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        let session = SceneWallpaperSession(
            window: window,
            renderActor: actor,
            surface: surface,
            audioCaptureDemandController: HibernateStubAudioDemand(),
            hibernationDelay: hibernationDelay,
            userPauseHibernationDelay: userPauseHibernationDelay
        )
        session.startAdoptingParityScene(fixture.inputs(surface: surface, actor: actor))
        return Self(fixture: fixture, actor: actor, session: session)
    }

    func teardown() {
        session.cleanup()
        fixture.cleanup()
    }
}

private final class HibernateFakePressureWatcher: MemoryPressureWatching {
    private struct State {
        var level = SystemMemoryPressureLevel.normal
        var handler: SystemMemoryPressureChangeHandler?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func start(onChange: SystemMemoryPressureChangeHandler?) {
        state.withLock { $0.handler = onChange }
    }

    func stop() {
        state.withLock { $0.handler = nil }
    }

    func currentLevel() -> SystemMemoryPressureLevel {
        state.withLock { $0.level }
    }

    func emit(_ level: SystemMemoryPressureLevel) {
        let handler = state.withLock { state -> SystemMemoryPressureChangeHandler? in
            state.level = level
            return state.handler
        }
        handler?(level)
    }
}

@MainActor
private final class HibernateStubAudioDemand: SystemAudioCaptureDemandControlling {
    func retain() {}
    func release() {}
}
#endif
