import AppKit
import Foundation
@testable import LiveWallpaper
@testable import LiveWallpaperCore
import Testing

@Suite("Screen runtime ownership")
@MainActor
struct ScreenRuntimeOwnershipTests {
    @Test("Failure diagnostics are captured before candidate cleanup while A stays installed")
    func captureFailureBeforeCleanup() async throws {
        let screen = try Screen(nsScreen: #require(NSScreen.screens.first))
        let active = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .video)
        let candidate = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .scene, preparationResult: .failed)
        screen.installRuntimeSession(active)
        var captured = false
        let result = await WallpaperSessionTransaction.prepareAndCommit(
            candidate, to: screen, replacing: active, timeout: .seconds(1), isStillCurrent: { true },
            beforeDiscard: { result in
                #expect(result == .failed)
                #expect(candidate.cleanupCallCount == 0)
                #expect(screen.runtimeSession === active)
                captured = true
            }
        )
        #expect(captured)
        #expect(result == .failed)
        #expect(candidate.cleanupCallCount == 1)
        #expect(active.cleanupCallCount == 0)
        #expect(screen.runtimeSession === active)
    }

    @Test("Failed or stale prepared session cannot replace the current runtime")
    func failedOrStalePreparedSessionDoesNotReplaceCurrentRuntime() async {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for test")
            return
        }

        let screen = Screen(nsScreen: nsScreen)
        let old = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .html)
        screen.installRuntimeSession(old)

        let failed = TestWallpaperRuntimeSession(
            summary: .notConfigured,
            wallpaperType: .video,
            preparationResult: .failed
        )
        #expect(
            await WallpaperSessionTransaction.prepareAndCommit(
                failed,
                to: screen,
                replacing: old,
                timeout: .seconds(1),
                isStillCurrent: { true }
            ) == .failed
        )
        #expect((screen.runtimeSession as AnyObject?) === old)
        #expect(failed.cleanupCallCount == 1)

        let stale = TestWallpaperRuntimeSession(
            summary: .notConfigured,
            wallpaperType: .video,
            preparationResult: .ready
        )
        #expect(
            await WallpaperSessionTransaction.prepareAndCommit(
                stale,
                to: screen,
                replacing: old,
                timeout: .seconds(1),
                isStillCurrent: { false }
            ) == .cancelled
        )
        #expect((screen.runtimeSession as AnyObject?) === old)
        #expect(stale.cleanupCallCount == 1)
        #expect(old.cleanupCallCount == 0)
    }

    @Test("Stale CAS never executes configuration commit")
    func staleCASDoesNotPersistProposal() async {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for test")
            return
        }
        let screen = Screen(nsScreen: nsScreen)
        let expected = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .video)
        let winner = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .html)
        let candidate = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .video)
        screen.installRuntimeSession(expected)
        screen.installRuntimeSession(winner)
        var commitCalls = 0

        let result = await WallpaperSessionTransaction.prepareAndCommit(
            candidate,
            to: screen,
            replacing: expected,
            timeout: .seconds(1),
            isStillCurrent: { true },
            beforeCommit: {
                commitCalls += 1
                return true
            }
        )

        #expect(result == .cancelled)
        #expect(commitCalls == 0)
        #expect((screen.runtimeSession as AnyObject?) === winner)
        #expect(candidate.cleanupCallCount == 1)
    }

    @Test("Async explicit edits reject newer transition, configuration, and session identities")
    func asyncExplicitEditUsesFullIntentCAS() {
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        guard let screen = manager.screens.first else {
            Issue.record("No NSScreen available for explicit-intent CAS test")
            return
        }
        let originalConfiguration = manager.configurationStore.get(
            for: screen.id,
            fingerprint: screen.displayFingerprint
        )
        defer {
            if let originalConfiguration {
                manager.configurationStore.save(originalConfiguration)
            } else {
                manager.configurationStore.remove(for: screen.id)
            }
            screen.resetRuntimeSession()
        }

        let firstSession = TestWallpaperRuntimeSession(
            summary: .notConfigured,
            wallpaperType: .scene
        )
        screen.installRuntimeSession(firstSession)
        let firstRevision = manager.configurationStore.revision(for: screen.id)
        let firstGeneration = manager.beginExplicitWallpaperSelection(for: screen)
        #expect(manager.isCurrentExplicitWallpaperSelection(
            firstGeneration,
            expectedConfigurationRevision: firstRevision,
            expectedSession: firstSession,
            for: screen
        ))

        _ = manager.bumpTransition(for: screen.id)
        #expect(!manager.isCurrentExplicitWallpaperSelection(
            firstGeneration,
            expectedConfigurationRevision: firstRevision,
            expectedSession: firstSession,
            for: screen
        ))

        let secondGeneration = manager.beginExplicitWallpaperSelection(for: screen)
        let secondRevision = manager.configurationStore.revision(for: screen.id)
        manager.configurationStore.save(ScreenConfiguration(
            screenID: screen.id,
            wallpaper: .html(source: .inline("<p>x</p>"), config: .default)
        ))
        #expect(!manager.isCurrentExplicitWallpaperSelection(
            secondGeneration,
            expectedConfigurationRevision: secondRevision,
            expectedSession: firstSession,
            for: screen
        ))

        let thirdGeneration = manager.beginExplicitWallpaperSelection(for: screen)
        let thirdRevision = manager.configurationStore.revision(for: screen.id)
        let replacementSession = TestWallpaperRuntimeSession(
            summary: .notConfigured,
            wallpaperType: .video
        )
        screen.installRuntimeSession(replacementSession)
        #expect(!manager.isCurrentExplicitWallpaperSelection(
            thirdGeneration,
            expectedConfigurationRevision: thirdRevision,
            expectedSession: firstSession,
            for: screen
        ))
    }

    @Test("A pre-refresh ambient proposal cannot overwrite its normalized bookmark")
    func ambientCommitKeepsRefreshedBookmark() throws {
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        let screenID: CGDirectDisplayID = 77
        let original = Data([0x01, 0x02])
        let refreshed = Data([0x03, 0x04])
        let proposed = ScreenConfiguration(
            screenID: screenID,
            wallpaper: .html(
                source: .folder(
                    bookmarkData: original,
                    indexFileName: "index.html"
                ),
                config: .default
            )
        )
        let effective = try #require(
            proposed.replacingHTMLBookmark(
                matching: original,
                with: refreshed
            )
        )

        manager.configurationStore.save(effective)
        let committed = manager.commitPreparedAmbientConfiguration(
            proposed: proposed,
            effective: effective,
            screenID: screenID,
            ownerCommit: {
                manager.saveConfiguration(proposed)
                return true
            }
        )

        #expect(committed)
        #expect(manager.configurationStore.get(for: screenID) == effective)
    }

    @Test("Rejected configuration commit keeps the old runtime")
    func rejectedCommitKeepsOldRuntime() async {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for test")
            return
        }
        let screen = Screen(nsScreen: nsScreen)
        let old = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .video)
        let candidate = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .html)
        screen.installRuntimeSession(old)

        let result = await WallpaperSessionTransaction.prepareAndCommit(
            candidate,
            to: screen,
            replacing: old,
            timeout: .seconds(1),
            isStillCurrent: { true },
            beforeCommit: { false }
        )

        #expect(result == .failed)
        #expect((screen.runtimeSession as AnyObject?) === old)
        #expect(old.cleanupCallCount == 0)
        #expect(candidate.cleanupCallCount == 1)
    }

    @Test("Hard deadline cleans a candidate before cancellation-insensitive preparation drains")
    func hardDeadlineCleansCandidateBeforePreparationDrains() async {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for test")
            return
        }
        let screen = Screen(nsScreen: nsScreen)
        let old = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .video)
        let candidate = TestWallpaperRuntimeSession(
            summary: .notConfigured,
            wallpaperType: .html,
            preparationResult: nil
        )
        screen.installRuntimeSession(old)

        let result = await WallpaperSessionTransaction.prepareAndCommit(
            candidate,
            to: screen,
            replacing: old,
            timeout: .milliseconds(30),
            isStillCurrent: { true }
        )

        #expect(result == .timedOut)
        #expect(candidate.cleanupCallCount == 1)
        #expect((screen.runtimeSession as AnyObject?) === old)
        #expect(old.cleanupCallCount == 0)

        // The fake ignores cancellation: resume it after the assertions, or its
        // continuation leaks into the rest of the run.
        candidate.completePreparation(with: .ready)
        await Task.yield()
        #expect((screen.runtimeSession as AnyObject?) === old)
    }

    @Test("Screen refresh during preparation cannot commit into the retired instance")
    func screenRefreshDuringPreparationKeepsAdoptedSessionAlive() async {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for test")
            return
        }
        let original = Screen(nsScreen: nsScreen)
        let old = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .video)
        let candidate = TestWallpaperRuntimeSession(
            summary: .notConfigured,
            wallpaperType: .video,
            preparationResult: nil
        )
        original.installRuntimeSession(old)
        var currentScreen = original

        let transaction = Task { @MainActor in
            await WallpaperSessionTransaction.prepareAndCommit(
                candidate,
                to: original,
                replacing: old,
                timeout: .seconds(1),
                isStillCurrent: { currentScreen === original }
            )
        }
        for _ in 0 ..< 20 where candidate.prepareCallCount == 0 {
            await Task.yield()
        }

        let refreshed = Screen(nsScreen: nsScreen)
        refreshed.adoptRuntimeSession(from: original)
        currentScreen = refreshed
        candidate.completePreparation(with: .ready)

        #expect(await transaction.value == .cancelled)
        #expect((refreshed.runtimeSession as AnyObject?) === old)
        #expect(old.cleanupCallCount == 0)
        #expect(candidate.cleanupCallCount == 1)
    }

    @Test(
        "Screen refresh mid-crossfade closes the session that was still fading out",
        .enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                 "Reduce Motion takes the immediate-cleanup path; there is no fade to orphan")
    )
    func screenRefreshMidCrossfadeCleansUpRetiringSession() {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for test")
            return
        }
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 8, height: 8),
            styleMask: .borderless,
            backing: .buffered,
            defer: true
        )
        // AppKit releases a closed window by default; the fade animation and
        // ARC would then both let go of it.
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let original = Screen(nsScreen: nsScreen)
        let fading = TestWallpaperRuntimeSession(
            summary: .notConfigured,
            wallpaperType: .video,
            wallpaperWindow: window
        )
        let current = TestWallpaperRuntimeSession(summary: .notConfigured, wallpaperType: .video)
        original.installRuntimeSession(fading)
        original.installRuntimeSession(current)
        // Control: with a window to fade, replacement retires rather than cleans up.
        #expect(fading.cleanupCallCount == 0)

        let refreshed = Screen(nsScreen: nsScreen)
        refreshed.adoptRuntimeSession(from: original)

        #expect(fading.cleanupCallCount == 1)
        #expect(current.cleanupCallCount == 0)
        #expect((refreshed.runtimeSession as AnyObject?) === current)
    }

    @Test("Invalid proposal keeps the current runtime and skips configuration commit")
    func invalidProposalKeepsCurrentRuntimeAndConfiguration() {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for test")
            return
        }
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        manager.wallpapersGloballyEnabled = true
        let screen = Screen(nsScreen: nsScreen)
        let current = TestWallpaperRuntimeSession(
            summary: .notConfigured,
            wallpaperType: .video
        )
        screen.installRuntimeSession(current)
        let invalidProposal = ScreenConfiguration(
            screenID: screen.id,
            wallpaper: .html(source: .inline(""), config: .default)
        )
        var commitCalls = 0

        manager.restoreWallpaperSession(
            for: screen,
            configuration: invalidProposal,
            preservingState: false,
            intent: .proposal,
            beforeCommit: {
                commitCalls += 1
                return true
            }
        )

        #expect((screen.runtimeSession as AnyObject?) === current)
        #expect(current.cleanupCallCount == 0)
        #expect(commitCalls == 0)
    }

    @Test("Invalid persisted restore preserves the existing cleanup policy")
    func invalidPersistedRestoreCleansCurrentRuntime() {
        guard let nsScreen = NSScreen.screens.first else {
            Issue.record("No NSScreen available for test")
            return
        }
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        manager.wallpapersGloballyEnabled = true
        let screen = Screen(nsScreen: nsScreen)
        let current = TestWallpaperRuntimeSession(
            summary: .notConfigured,
            wallpaperType: .video
        )
        screen.installRuntimeSession(current)
        let invalidPersistedConfiguration = ScreenConfiguration(
            screenID: screen.id,
            wallpaper: .html(source: .inline(""), config: .default)
        )

        manager.restoreWallpaperSession(
            for: screen,
            configuration: invalidPersistedConfiguration,
            preservingState: false
        )

        #expect(screen.runtimeSession == nil)
        #expect(current.cleanupCallCount == 1)
    }
}

@MainActor
private final class TestWallpaperRuntimeSession: WallpaperRuntimeSession {
    let wallpaperType: WallpaperType
    let summary: WallpaperSessionSummary
    let videoPlayer: WallpaperVideoPlayer? = nil
    let wallpaperWindow: NSWindow?
    private(set) var cleanupCallCount = 0
    private(set) var prepareCallCount = 0
    private var preparationResult: WallpaperPreparationResult?
    private var preparationContinuation: CheckedContinuation<WallpaperPreparationResult, Never>?

    init(
        summary: WallpaperSessionSummary,
        wallpaperType: WallpaperType,
        preparationResult: WallpaperPreparationResult? = .ready,
        wallpaperWindow: NSWindow? = nil
    ) {
        self.summary = summary
        self.wallpaperType = wallpaperType
        self.preparationResult = preparationResult
        self.wallpaperWindow = wallpaperWindow
    }

    func updateFrame(to _: CGRect) {}

    func show() {}

    func applyPerformanceProfile(_: WallpaperPerformanceProfile) {}

    func prepareForDisplay(timeout _: Duration) async -> WallpaperPreparationResult {
        prepareCallCount += 1
        if let preparationResult {
            return preparationResult
        }
        return await withCheckedContinuation { continuation in
            preparationContinuation = continuation
        }
    }

    func completePreparation(with result: WallpaperPreparationResult) {
        preparationResult = result
        preparationContinuation?.resume(returning: result)
        preparationContinuation = nil
    }

    func cleanup() {
        cleanupCallCount += 1
    }
}

// MARK: - Infrastructure ↔ Runtime boundary
