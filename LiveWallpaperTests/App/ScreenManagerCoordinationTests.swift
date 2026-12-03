import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Observation
import Testing
import WebKit

@Suite("ScreenManager ↔ PlaybackCoordinator coordination", .serialized)
@MainActor
struct ScreenManagerCoordinationTests {
    @Test("App-window policy pauses only the occupied display and resumes without changing user intent")
    func appWindowPauseIsPerDisplay() {
        let screens = [UInt32(0xEDFA_0101), UInt32(0xEDFA_0102)].map { id in
            let display = AppWindowPauseTestScreen(displayID: id)
            return Screen(nsScreen: display, displayPixelSize: { _ in nil })
        }
        let detector = FakeFullScreenDetector()
        let previous = SettingsManager.shared.loadGlobalSettings()
        defer { SettingsManager.shared.saveGlobalSettings(previous) }
        var settings = GlobalSettings(pauseOnFullScreen: false, pauseOnWindowOcclusion: false, pauseOnAppWindow: true, pauseInLowPowerMode: false)
        SettingsManager.shared.saveGlobalSettings(settings)
        let state = ScreenManagerFixtureState()
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: detector,
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: FakeDisplayRegistry(screens: screens),
            configurationStore: WallpaperConfigurationStore(persistence: state), userPauseState: state,
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        defer { manager.tearDownForTermination() }
        manager.wallpapersGloballyEnabled = true
        let sessions = screens.map { screen in
            let session = TestRuntimeSession(wallpaperType: .html)
            screen.installRuntimeSession(session)
            return session
        }
        for occupied in screens {
            detector.appWindowScreens = [occupied.id: true]
            for (screen, session) in zip(screens, sessions) {
                manager.applyPerformancePolicy(to: screen)
                #expect(session.appliedProfiles.last == (screen.id == occupied.id ? .suspended : .quality))
            }
        }
        detector.appWindowScreens = [:]
        for (screen, session) in zip(screens, sessions) {
            manager.applyPerformancePolicy(to: screen)
            #expect(session.appliedProfiles.last == .quality)
        }
        settings.pauseOnAppWindow = false
        SettingsManager.shared.saveGlobalSettings(settings)
        detector.appWindowScreens = [screens[0].id: true]
        manager.applyPerformancePolicy(to: screens[0])
        #expect(sessions[0].appliedProfiles.last == .quality)
        #expect(state.loadGlobalSettings().pausedDisplayKeys.isEmpty)
    }

    @Test("A prepared wallpaper follows a refreshed Screen, but not removal or a newer selection",
          arguments: [false, true], ["refresh", "disconnect", "new-selection"])
    func preparedWallpaperFollowsDisplayRefresh(hasOutgoing: Bool, change: String) async throws {
        let display = try #require(NSScreen.screens.first)
        let screen = Screen(nsScreen: display)
        let refreshed = Screen(nsScreen: display)
        let registry = FakeDisplayRegistry(screens: [screen])
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(), displayRegistry: registry,
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        defer { manager.tearDownForTermination() }
        manager.wallpapersGloballyEnabled = true
        let outgoing = hasOutgoing ? TestRuntimeSession(wallpaperType: .html) : nil
        if let outgoing {
            screen.installRuntimeSession(outgoing)
        }
        let candidate = TestRuntimeSession(wallpaperType: .html)
        candidate.prepareAction = {
            if change == "new-selection" {
                manager.beginExplicitWallpaperSelection(for: screen)
            } else {
                registry.screens = change == "disconnect" ? [] : [refreshed]
                manager.refreshScreens()
            }
            return .ready
        }
        let generation = manager.bumpTransition(for: screen.id)
        let configuration = ScreenConfiguration(screenID: screen.id, wallpaper: .html(source: .inline("new"), config: .default))
        var committed = false
        var completed: WallpaperPreparationResult?
        let work = manager.beginPreparedAmbientSession(
            candidate, for: screen, replacing: outgoing, generation: generation,
            proposedConfiguration: configuration,
            expectedConfigurationRevision: manager.configurationStore.revision(for: screen.id),
            timeout: .seconds(2), beforeCommit: { committed = true; return true },
            afterCommit: {}, completion: { result, _ in completed = result }
        )
        await work.task?.value
        if change == "refresh" {
            #expect(committed)
            #expect(completed == .ready)
            #expect(manager.screens.first === refreshed)
            #expect((refreshed.runtimeSession as AnyObject?) === candidate)
            #expect(candidate.cleanupCount == 0)
        } else {
            #expect(!committed)
            #expect(completed == .cancelled)
            #expect(candidate.cleanupCount == 1)
        }
    }

    @Test("A manual selection cancels an automatic retry still waiting on source availability")
    func manualSelectionCancelsPendingAutomaticRetry() async throws {
        let entry = WallpaperQueueEntry(id: "auto", title: "Auto", content: .html(source: .inline("auto"), config: .default))
        try await Self.runWithHTMLConfiguration { manager, screen in
            var config = try #require(manager.getConfiguration(for: screen))
            config.wallpaperMode = .libraryShuffle
            manager.configurationStore.save(config)
            var prepareCalls = 0
            var availabilityChecks = 0
            var resumeAvailability: CheckedContinuation<Bool, Never>?
            manager.automationOrchestrator = WallpaperAutomationOrchestrator(
                configurationStore: manager.configurationStore, automationCoordinator: WallpaperAutomationCoordinator(), screensProvider: { [screen] },
                saveConfiguration: { manager.configurationStore.save($0) }, restoreProposedConfiguration: { _, _ in },
                bumpTransition: { manager.bumpTransition(for: $0) },
                isCurrentTransition: { manager.isCurrentTransition($0, for: $1) },
                prepareAutomation: { _, _, _, _ in
                    prepareCalls += 1
                    return .failed
                },
                libraryEntries: { [LibraryShuffleCandidate(entry)] },
                libraryEntryAvailable: { _ in
                    availabilityChecks += 1
                    guard availabilityChecks > 1 else { return true }
                    return await withCheckedContinuation { resumeAvailability = $0 }
                }
            )
            manager.automationOrchestrator.advanceLibraryShuffle(for: screen)
            for _ in 0 ..< 100 where resumeAvailability == nil {
                await Task.yield()
            }
            let resume = try #require(resumeAvailability)
            #expect(prepareCalls == 1)
            manager.beginExplicitWallpaperSelection(for: screen)
            resume.resume(returning: true)
            for _ in 0 ..< 100 {
                await Task.yield()
            }
            #expect(prepareCalls == 1)
        }
    }

    @Test("Bumping a transition cancels the candidate runtime preparation")
    func bumpTransitionCancelsRuntimePreparation() {
        let registry = PlaybackTransitionRegistry()
        let screenID: CGDirectDisplayID = 350
        let task = Self.makeSuspendedTask()
        let work = RuntimePreparationWork()
        work.task = task
        registry.setRuntimePreparation(work, for: screenID)

        _ = registry.bumpTransition(for: screenID)

        #expect(task.isCancelled)
    }

    @Test("Deferred asset configuration rejects a retired player on the same screen")
    func deferredAssetConfigurationRequiresCurrentPlayerIdentity() throws {
        guard let screen = NSScreen.screens.first.map(Screen.init(nsScreen:)) else {
            Issue.record("No NSScreen available for asset-readiness identity test")
            return
        }
        let bookmark = Data([0xA1])
        let currentURL = URL(fileURLWithPath: "/tmp/asset-ready-current.mov")
        let retired = WallpaperVideoPlayer(
            url: URL(fileURLWithPath: "/tmp/asset-ready-retired.mov"),
            frame: screen.frame,
            loadImmediately: false
        )
        let current = WallpaperVideoPlayer(
            url: currentURL,
            frame: screen.frame,
            loadImmediately: false
        )
        screen.installRuntimeSession(VideoWallpaperSession(player: current))
        defer {
            retired.cleanup()
            screen.resetRuntimeSession()
        }

        let persistence = AssetReadinessConfigurationPersistence()
        let store = WallpaperConfigurationStore(persistence: persistence)
        var configuration = ScreenConfiguration(
            screenID: screen.id,
            videoBookmarkData: bookmark
        )
        configuration.displayFingerprint = screen.displayFingerprint
        configuration.effectConfig.blurRadius = 2
        store.save(configuration)

        var effectsApplyCount = 0
        let coordinator = PlaybackCoordinator(
            configurationStore: store,
            configurationCommands: DisplayConfigurationTestSupport.commands(for: store),
            playableVideoLoader: FakePlayableVideoLoader(),
            bookmarkResolver: SecurityScopedBookmarkResolver(
                resolveData: { _ in (currentURL, false) },
                refreshData: { _ in bookmark }
            ),
            applyPolicy: { _ in },
            applyVideoEffects: { _, _ in effectsApplyCount += 1 },
            refreshRateLookup: { _ in 60 },
            screensProvider: { [screen] },
            markSessionStateChanged: {},
            releaseRuntimeSession: { _ in },
            notifyWallpaperSessionChanged: {},
            originReconciler: PreservingOriginReconciler()
        )

        let didApply = coordinator.applyAssetReadyConfigurationIfCurrent(
            player: retired,
            screenID: screen.id
        )

        #expect(!didApply)
        #expect(effectsApplyCount == 0)
        #expect(screen.videoPlayer === current)
    }

    @Test("Retiring an outgoing video cancels readiness and player-scoped effects work")
    func retiringOutgoingVideoCancelsOwnedAsyncWork() {
        guard let screen = NSScreen.screens.first.map(Screen.init(nsScreen:)) else {
            Issue.record("No NSScreen available for outgoing-video retirement test")
            return
        }
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            powerMonitor: FakePowerMonitor(),
            fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(),
            displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        let outgoing = WallpaperVideoPlayer(
            url: URL(fileURLWithPath: "/tmp/outgoing-video-work.mov"),
            frame: screen.frame,
            loadImmediately: false
        )
        screen.installRuntimeSession(VideoWallpaperSession(player: outgoing))
        defer { screen.resetRuntimeSession() }

        var configuration = ScreenConfiguration(
            screenID: screen.id,
            videoBookmarkData: Data()
        )
        configuration.effectConfig.blurRadius = 2
        manager.effectsCoordinator.applyVideoEffects(
            for: screen,
            config: configuration
        )
        #expect(manager.effectsCoordinator.hasActiveWork(
            for: screen.id,
            player: outgoing
        ))
        let effectsRevisionBeforeRetirement =
            manager.effectsCoordinator.workRevision(
                for: screen.id,
                player: outgoing
            )

        let readinessTask = Self.makeSuspendedTask()
        manager.transitionRegistry.setAssetReadiness(
            Self.makeWork(task: readinessTask),
            for: screen.id
        )

        manager.retireOutgoingVideoWork(for: screen.id, player: outgoing)

        #expect(readinessTask.isCancelled)
        #expect(!manager.effectsCoordinator.hasActiveWork(
            for: screen.id,
            player: outgoing
        ))
        #expect(manager.effectsCoordinator.workRevision(
            for: screen.id,
            player: outgoing
        ) == 0)
        #expect(effectsRevisionBeforeRetirement > 0)
        #expect(manager.effectsCoordinator.trackedWorkKeyCount(for: screen.id) == 0)
    }

    @Test("Reading a display's configuration tracks changes to that display and no other")
    func configurationReadsTrackTheirOwnDisplay() async throws {
        try await Self.runWithSeededConfiguration(videoVolume: 0.9) { manager, screen in
            @MainActor final class Changes { var count = 0 }
            let changes = Changes()
            let configuration = try #require(manager.getConfiguration(for: screen))
            let current = configuration.muted
            withObservationTracking {
                _ = manager.getConfiguration(for: screen)?.muted
            } onChange: {
                MainActor.assumeIsolated { changes.count += 1 }
            }

            manager.saveConfiguration(ScreenConfiguration(
                screenID: screen.id &+ 1, wallpaper: .html(source: .inline("<p>y</p>"), config: .default)
            ))
            #expect(changes.count == 0, "saving another display's configuration invalidated this display's readers")

            manager.updateMuted(!current, for: screen)
            #expect(changes.count == 1, "a mute change left the readers of this display's configuration stale")
        }
    }

    // MARK: - Wallpaper type lifecycle regressions

    @Test("Switching to video without a saved video leaves the active HTML session intact")
    func switchToVideoWithoutSavedVideoIsNonDestructive() async throws {
        try await Self.runWithHTMLConfiguration { manager, screen in
            let session = TestRuntimeSession(wallpaperType: .html)
            screen.installRuntimeSession(session)

            let capture = Self.attachConfigurationObserver()
            defer { capture.detach() }

            manager.switchToVideoWallpaper(for: screen)
            await Self.drainMainQueue()

            #expect(session.cleanupCount == 0)
            #expect(Self.isSameSession(screen.runtimeSession, session))
            #expect(manager.getConfiguration(for: screen)?.wallpaperType == .html)
            #expect(capture.notifications.isEmpty)
        }
    }

    @Test("An unavailable scene candidate keeps the live session and persisted descriptor")
    func unavailableSceneCandidateKeepsSessionAndConfiguration() async throws {
        let original = Self.makeSceneDescriptor()
        let replacement = Self.makeSceneDescriptor()

        try await Self.runWithSceneConfiguration(descriptor: original) { manager, screen in
            let session = TestRuntimeSession(wallpaperType: .scene)
            screen.installRuntimeSession(session)

            manager.setSceneWallpaper(descriptor: replacement, origin: nil, for: screen)
            #expect(manager.inspectedWallpaperAttempt(for: screen) != nil)
            await Self.drainMainQueue()

            #expect(session.cleanupCount == 0)
            #expect(Self.isSameSession(screen.runtimeSession, session))
            #expect(manager.getConfiguration(for: screen)?.activeWallpaper == .scene(original))
        }
    }

    @Test("Applying a config to the existing video player syncs audio settings")
    func applyConfigurationSyncsAudioSettingsToExistingPlayer() throws {
        guard let screen = NSScreen.screens.first.map(Screen.init(nsScreen:)) else {
            Issue.record("No NSScreen available for PlaybackCoordinator audio sync test")
            return
        }

        let originalConfigurations = SettingsManager.shared.loadConfigurations()
        defer { SettingsManager.shared.replaceAllConfigurations(originalConfigurations) }

        let fixture = try Self.makeTemporaryVideoBookmark(prefix: "audio-sync")
        defer { try? FileManager.default.removeItem(at: fixture.url) }

        var configuration = ScreenConfiguration(screenID: screen.id, videoBookmarkData: fixture.bookmark)
        configuration.muted = true
        configuration.videoVolume = 0.35
        SettingsManager.shared.replaceAllConfigurations([configuration])
        let store = WallpaperConfigurationStore()
        _ = store.loadAll()

        let player = WallpaperVideoPlayer(url: fixture.url, frame: screen.frame, loadImmediately: false)
        player.setMuted(false)
        player.setVolume(0.9)
        screen.installRuntimeSession(VideoWallpaperSession(player: player))
        defer { screen.resetRuntimeSession() }

        let coordinator = PlaybackCoordinator(
            configurationStore: store,
            configurationCommands: DisplayConfigurationTestSupport.commands(for: store),
            playableVideoLoader: FakePlayableVideoLoader(),
            applyPolicy: { _ in },
            applyVideoEffects: { _, _ in },
            refreshRateLookup: { _ in 60 },
            screensProvider: { [screen] },
            markSessionStateChanged: {},
            releaseRuntimeSession: { target in target.resetRuntimeSession() },
            notifyWallpaperSessionChanged: {},
            originReconciler: PreservingOriginReconciler()
        )
        defer { coordinator.transition.cancelAssetReadiness(for: screen.id) }

        coordinator.applyConfiguration(configuration, to: screen, preservingState: true)

        let currentPlayer = try #require(screen.videoPlayer)
        #expect(currentPlayer === player)
        #expect(currentPlayer.isMuted)
        #expect(currentPlayer.audioVolume == 0.35)
    }

    @Test("Duplicate video audio leadership keeps only the first unmuted screen audible")
    func duplicateVideoAudioLeadershipKeepsSingleAudibleScreen() {
        let entries = [
            VideoAudioLeadershipPolicy.Entry(screenID: 1, urlKey: "/wallpapers/shared.mp4", userMuted: false),
            VideoAudioLeadershipPolicy.Entry(screenID: 2, urlKey: "/wallpapers/shared.mp4", userMuted: false),
            VideoAudioLeadershipPolicy.Entry(screenID: 3, urlKey: "/wallpapers/other.mp4", userMuted: false),
            VideoAudioLeadershipPolicy.Entry(screenID: 4, urlKey: "/wallpapers/shared.mp4", userMuted: true),
        ]

        let effective = VideoAudioLeadershipPolicy.effectiveMutedStates(for: entries)

        #expect(effective[1] == false)
        #expect(effective[2] == true)
        #expect(effective[3] == false)
        #expect(effective[4] == true)
    }

    @Test("Two HTML screens sharing a source elect exactly one audio leader")
    func duplicateHTMLAudioLeadershipElectsSingleLeader() {
        // Descending order on purpose: the election must be deterministic on
        // screenID, not on screen enumeration order.
        let entries = [
            VideoAudioLeadershipPolicy.Entry(screenID: 2, urlKey: "html:same-source", userMuted: false),
            VideoAudioLeadershipPolicy.Entry(screenID: 1, urlKey: "html:same-source", userMuted: false),
        ]

        let effective = HTMLWallpaperCoordinator.effectiveAudioMutedStates(for: entries)

        #expect(effective[1] == false)
        #expect(effective[2] == true)
    }

    @Test("Updating live HTML config hot-applies ordinary toggles without rebuilding the session")
    func updateHTMLConfigHotAppliesWithoutRebuild() async throws {
        try await Self.runWithHTMLConfiguration { manager, screen in
            let session = TestRuntimeSession(wallpaperType: .html)
            screen.installRuntimeSession(session)

            var updated = HTMLConfig.default
            updated.allowMouseInteraction = true
            updated.customCSS = "html { background: black; }"

            try await Self.expectChange(notificationFor: screen) {
                manager.updateHTMLConfig(updated, for: screen)
            }

            #expect(session.cleanupCount == 0)
            #expect(Self.isSameSession(screen.runtimeSession, session))
            #expect(session.appliedHTMLConfigs == [updated])
            #expect(manager.getConfiguration(for: screen)?.htmlConfig == updated)
        }
    }

    @Test("Revoking an origin reloads every display configured for it, live page or not, and no other display")
    func revokingOriginReloadsEveryDisplayShowingIt() throws {
        let display = try #require(NSScreen.screens.first)
        let live = UndoTestManager.makeScreen("Revoke Live", x: 0)
        let withoutPage = UndoTestManager.makeScreen("Revoke Without Page", x: 800)
        let bystander = UndoTestManager.makeScreen("Revoke Bystander", x: 1600)
        let revokedHost = "html-revoke-shared-\(UUID().uuidString).example.com"
        let liveURL = try #require(URL(string: "https://\(revokedHost)/one"))
        let withoutPageURL = try #require(URL(string: "https://\(revokedHost)/two"))
        let bystanderURL = try #require(URL(string: "https://html-revoke-other-\(UUID().uuidString).example.com/"))
        let origin = try #require(TrustedHTMLOrigin(url: liveURL))
        let bystanderOrigin = try #require(TrustedHTMLOrigin(url: bystanderURL))
        #expect(TrustedHostStore.shared.trust(origin))
        #expect(TrustedHostStore.shared.trust(bystanderOrigin))
        defer {
            _ = TrustedHostStore.shared.revoke(origin)
            _ = TrustedHostStore.shared.revoke(bystanderOrigin)
        }
        let manager = Self.makeOriginTrustManager(
            [(live, liveURL), (withoutPage, withoutPageURL), (bystander, bystanderURL)], display: display
        )
        defer {
            manager.tearDownForTermination()
            for screen in [live, withoutPage, bystander] {
                screen.resetRuntimeSession()
            }
        }
        live.installRuntimeSession(TestRuntimeSession(wallpaperType: .html))
        bystander.installRuntimeSession(TestRuntimeSession(wallpaperType: .html))
        // A reload request starts a new wallpaper transition on that display.
        let generations = [live, withoutPage, bystander].map { manager.bumpTransition(for: $0.id) }

        #expect(TrustedHostStore.shared.revoke(origin))
        manager.reloadHTMLWallpapers(servedFrom: origin)

        #expect(!manager.isCurrentTransition(generations[0], for: live.id), "the display showing the revoked origin was not reloaded")
        #expect(!manager.isCurrentTransition(generations[1], for: withoutPage.id), "a display configured for the revoked origin without a live page was not reloaded")
        #expect(manager.isCurrentTransition(generations[2], for: bystander.id), "a display showing a different origin was reloaded")
    }

    @Test("Revoking an origin drops a candidate still preparing it on a display without a live page", .timeLimit(.minutes(1)))
    func revokingOriginDropsPreparingCandidate() async throws {
        let display = try #require(NSScreen.screens.first)
        let screen = UndoTestManager.makeScreen("Revoke Preparing", x: 0)
        let url = try #require(URL(string: "https://html-revoke-preparing-\(UUID().uuidString).example.com/"))
        let origin = try #require(TrustedHTMLOrigin(url: url))
        #expect(TrustedHostStore.shared.trust(origin))
        defer { _ = TrustedHostStore.shared.revoke(origin) }
        let manager = Self.makeOriginTrustManager([(screen, url)], display: display)
        defer {
            manager.tearDownForTermination()
            screen.resetRuntimeSession()
        }
        let configuration = try #require(manager.getConfiguration(for: screen))
        let (candidate, finish) = await Self.holdPreparingCandidate(configuration, on: screen, manager: manager)

        #expect(TrustedHostStore.shared.revoke(origin))
        manager.reloadHTMLWallpapers(servedFrom: origin)

        #expect(await !finish(), "a candidate prepared with the revoked origin's scripts still committed")
        #expect(candidate.cleanupCount == 1)
        #expect((screen.runtimeSession as AnyObject?) !== candidate)
    }

    @Test("Revoking an origin keeps a pick of it with scripts off screen while the display still stores other content", .timeLimit(.minutes(1)))
    func revokingOriginDropsScriptedPickNotYetStored() async throws {
        let display = try #require(NSScreen.screens.first)
        let screen = UndoTestManager.makeScreen("Revoke Unsaved Pick", x: 0)
        let storedURL = try #require(URL(string: "https://html-revoke-stored-\(UUID().uuidString).example.com/"))
        let pickedURL = try #require(URL(string: "https://html-revoke-picked-\(UUID().uuidString).example.com/"))
        let origin = try #require(TrustedHTMLOrigin(url: pickedURL))
        #expect(TrustedHostStore.shared.trust(origin))
        defer { _ = TrustedHostStore.shared.revoke(origin) }
        let manager = Self.makeOriginTrustManager([(screen, storedURL)], display: display)
        defer {
            manager.tearDownForTermination()
            screen.resetRuntimeSession()
        }
        var config = HTMLConfig.default
        config.allowJavaScript = true
        let pick = ScreenConfiguration(screenID: screen.id, wallpaper: .html(source: .url(pickedURL), config: config))
        let (candidate, finish) = await Self.holdPreparingCandidate(pick, on: screen, manager: manager)

        #expect(TrustedHostStore.shared.revoke(origin))
        manager.reloadHTMLWallpapers(servedFrom: origin)

        #expect(await !finish(), "a pick prepared with scripts of an origin revoked before it was stored still committed")
        #expect(candidate.cleanupCount == 1)
    }

    /// Returns once a candidate for `proposal` is held mid-preparation; `finish` lets it go and reports whether it committed.
    private static func holdPreparingCandidate(
        _ proposal: ScreenConfiguration, on screen: Screen, manager: ScreenManager
    ) async -> (candidate: TestRuntimeSession, finish: () async -> Bool) {
        var finishPreparing: CheckedContinuation<Void, Never>?
        let candidate = TestRuntimeSession(wallpaperType: .html)
        candidate.prepareAction = {
            await withCheckedContinuation { finishPreparing = $0 }
            return .ready
        }
        var committed = false
        let work = manager.beginPreparedAmbientSession(
            candidate, for: screen, replacing: nil, generation: manager.bumpTransition(for: screen.id),
            proposedConfiguration: proposal,
            expectedConfigurationRevision: manager.configurationStore.revision(for: screen.id),
            timeout: .seconds(30), beforeCommit: { committed = true; return true }, afterCommit: {}
        )
        // Superseding the work clears its task handle, so keep it to await the candidate's end.
        let preparation = work.task
        while finishPreparing == nil {
            await Task.yield()
        }
        return (candidate, {
            finishPreparing?.resume()
            await preparation?.value
            return committed
        })
    }

    @Test("Revoking an origin stops a live page's scripts without waiting for its replacement", .timeLimit(.minutes(1)))
    func revokingOriginStopsLiveScripts() async throws {
        let display = try #require(NSScreen.screens.first)
        let screen = UndoTestManager.makeScreen("Revoke Scripts", x: 0)
        // No host here resolves, so the replacement page never loads.
        let url = try #require(URL(string: "https://html-revoke-scripts-\(UUID().uuidString).example.com/"))
        let origin = try #require(TrustedHTMLOrigin(url: url))
        #expect(TrustedHostStore.shared.trust(origin))
        defer { _ = TrustedHostStore.shared.revoke(origin) }
        let manager = Self.makeOriginTrustManager([(screen, url)], display: display)
        defer {
            manager.tearDownForTermination()
            screen.resetRuntimeSession()
        }
        let session = TestRuntimeSession(wallpaperType: .html)
        screen.installRuntimeSession(session)

        #expect(TrustedHostStore.shared.revoke(origin))
        manager.reloadHTMLWallpapers(servedFrom: origin)
        await Self.drainMainQueue()

        #expect(session.cleanupCount == 1, "the page whose origin lost trust kept running its scripts")
        #expect(!Self.isSameSession(screen.runtimeSession, session))
    }

    /// Every display gets a script-enabled page of its URL; the real NSScreen serves refresh-rate lookups, which the stand-ins trap on.
    private static func makeOriginTrustManager(_ pages: [(Screen, URL)], display: NSScreen) -> ScreenManager {
        var config = HTMLConfig.default
        config.allowJavaScript = true
        let state = ScreenManagerFixtureState()
        state.replaceAllConfigurations(pages.map { screen, url in
            ScreenConfiguration(screenID: screen.id, wallpaper: .html(source: .url(url), config: config))
        })
        let screens = pages.map(\.0)
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false, startAutomation: false,
            powerMonitor: FakePowerMonitor(), fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(),
            displayRegistry: FakeDisplayRegistry(
                screens: screens,
                nsScreensByID: Dictionary(uniqueKeysWithValues: screens.map { ($0.id, display) })
            ),
            configurationStore: WallpaperConfigurationStore(persistence: state), userPauseState: state,
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        manager.wallpapersGloballyEnabled = true
        return manager
    }

    // The candidate must be one that can never become ready: an inline source would commit
    // (`about:blank` is allowed), so this points at a port nothing listens on.
    static let unreachableSource = HTMLSource.url(URL(string: "http://127.0.0.1:1/")!)

    @Test("Late HTML navigation failures after cleanup do not surface as runtime errors")
    func lateHTMLNavigationFailureAfterCleanupIsIgnored() {
        let view = HTMLWallpaperView(frame: CGRect(x: 0, y: 0, width: 64, height: 64))

        var errors: [WallpaperRuntimeError] = []
        view.onError = { errors.append($0) }
        view.cleanup()

        view.webView(
            WKWebView(frame: .zero),
            didFailProvisionalNavigation: nil,
            withError: NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost)
        )

        #expect(errors.isEmpty)
    }

    @Test("Apply to All Displays releases its targets together", .timeLimit(.minutes(1)))
    func applyToAllDisplaysReleasesTargetsTogether() async throws {
        guard let display = NSScreen.screens.first else {
            Issue.record("No NSScreen available for ScreenManager coordination test")
            return
        }
        let source = UndoTestManager.makeScreen("Barrier Source", x: 0)
        let targets = [UndoTestManager.makeScreen("Barrier Target A", x: 800), UndoTestManager.makeScreen("Barrier Target B", x: 1600)]
        let originalConfigurations = SettingsManager.shared.loadConfigurations()
        defer { SettingsManager.shared.replaceAllConfigurations(originalConfigurations) }
        SettingsManager.shared.replaceAllConfigurations([
            ScreenConfiguration(screenID: source.id, wallpaper: .html(source: .inline("<p>all</p>"), config: .default)),
        ])
        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            powerMonitor: FakePowerMonitor(),
            fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(),
            // A real NSScreen for refresh-rate lookups: the stand-ins trap on `maximumFramesPerSecond`.
            displayRegistry: FakeDisplayRegistry(
                screens: [source] + targets,
                nsScreensByID: Dictionary(uniqueKeysWithValues: ([source] + targets).map { ($0.id, display) })
            ),
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))
        defer {
            manager.tearDownForTermination()
            for screen in [source] + targets {
                screen.resetRuntimeSession()
            }
        }
        @MainActor final class CommitGroups { var byScreen: [CGDirectDisplayID: WallpaperSwitchGroup?] = [:] }
        let commits = CommitGroups()
        let notificationScope = UUID()
        // Queue nil: the commit's save posts from a task it spawned, which inherits the commit's task-locals.
        let observer = NotificationCenter.default.addObserver(
            forName: .wallpaperConfigurationDidChange, object: nil, queue: nil
        ) { notification in
            guard CoordinationNotificationScope.current == notificationScope,
                  let id = notification.userInfo?["screenID"] as? CGDirectDisplayID else { return }
            MainActor.assumeIsolated { commits.byScreen[id] = WallpaperSwitchGroup.current }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        CoordinationNotificationScope.$current.withValue(notificationScope) {
            manager.applyConfigurationToAllDisplays(from: source)
        }
        try await Self.waitUntil(timeout: .seconds(20)) { targets.allSatisfy { commits.byScreen[$0.id] != nil } }

        let group = try #require(commits.byScreen[targets[0].id] ?? nil, "the targets committed outside any switch group")
        let start = try #require(group.barrier.start(for: targets[0].id), "the first target was released alone")
        #expect(group.barrier.start(for: targets[1].id) == start)
    }

    @Test("An automatic switch is marked before its commit announces the new configuration", .timeLimit(.minutes(1)))
    func automaticSwitchIsMarkedBeforeCommitNotification() async throws {
        try await Self.runWithHTMLConfiguration { manager, screen in
            defer { manager.tearDownForTermination() }
            var queued = try #require(manager.getConfiguration(for: screen))
            queued.wallpaperQueue = ["a", "b"].map {
                WallpaperQueueEntry(id: $0, title: $0, content: .html(source: .inline("<p>\($0)</p>"), config: .default))
            }
            queued.playlistCursorIndex = 0
            manager.saveConfiguration(queued)
            await Self.drainMainQueue()
            @MainActor final class Serials { var seen: [Int?] = [] }
            let serials = Serials()
            let fingerprint = screen.displayFingerprint
            let screenID = screen.id
            let notificationScope = CoordinationNotificationScope.current
            let observer = NotificationCenter.default.addObserver(
                forName: .wallpaperConfigurationDidChange, object: nil, queue: nil
            ) { notification in
                guard CoordinationNotificationScope.current == notificationScope,
                      notification.userInfo?["screenID"] as? CGDirectDisplayID == screenID else { return }
                MainActor.assumeIsolated {
                    serials.seen.append(manager.automaticSwitchMark(for: fingerprint)?.serial)
                }
            }
            defer { NotificationCenter.default.removeObserver(observer) }

            manager.advancePlaylist(for: screen)
            try await Self.waitUntil(timeout: .seconds(20)) { manager.automaticSwitchMark(for: fingerprint) != nil }
            await Self.drainMainQueue()

            #expect(serials.seen == [1], "the panel read the switch serial before the switch was marked, so an open trial survives it")
        }
    }

    private static func makeSuspendedTask() -> Task<Void, Never> {
        Task.detached {
            try? await Task.sleep(for: .seconds(60))
        }
    }

    private static func makeWork(task: Task<Void, Never>) -> AssetReadinessWork {
        let work = AssetReadinessWork()
        work.fallbackTask = task
        return work
    }

    private static func runWithSeededConfiguration(
        videoVolume: Double? = nil,
        _ body: (ScreenManager, Screen) async throws -> Void
    ) async throws {
        guard let screen = NSScreen.screens.first.map(Screen.init(nsScreen:)) else {
            Issue.record("No NSScreen available for ScreenManager coordination test")
            return
        }
        let state = videoVolume.map { _ in ScreenManagerFixtureState() }
        let originalConfigurations = state == nil ? SettingsManager.shared.loadConfigurations() : []
        defer {
            if state == nil {
                SettingsManager.shared.replaceAllConfigurations(originalConfigurations)
            }
        }

        if let state, let videoVolume {
            var seeded = ScreenConfiguration(screenID: screen.id, wallpaper: .html(source: .inline("<p>x</p>"), config: .default))
            seeded.videoVolume = videoVolume
            state.saveConfiguration(seeded)
        } else if !originalConfigurations.contains(where: { $0.screenID == screen.id }) {
            SettingsManager.shared.saveConfiguration(
                ScreenConfiguration(screenID: screen.id, wallpaper: .html(source: .inline("<p>x</p>"), config: .default))
            )
        }

        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            powerMonitor: FakePowerMonitor(),
            fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(),
            displayRegistry: FakeDisplayRegistry(screens: [screen]),
            configurationStore: state.map { WallpaperConfigurationStore(persistence: $0) }, userPauseState: state,
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))

        guard manager.getConfiguration(for: screen) != nil else {
            Issue.record("Could not seed a ScreenConfiguration for the host screen")
            return
        }

        defer { manager.tearDownForTermination() }
        try await CoordinationNotificationScope.$current.withValue(UUID()) {
            try await body(manager, screen)
        }
    }

    private static func runWithHTMLConfiguration(
        source: HTMLSource = .inline("<html><body></body></html>"),
        config: HTMLConfig = .default,
        _ body: (ScreenManager, Screen) async throws -> Void
    ) async throws {
        guard let screen = NSScreen.screens.first.map(Screen.init(nsScreen:)) else {
            Issue.record("No NSScreen available for ScreenManager coordination test")
            return
        }
        let originalConfigurations = SettingsManager.shared.loadConfigurations()
        defer { SettingsManager.shared.replaceAllConfigurations(originalConfigurations) }

        SettingsManager.shared.replaceAllConfigurations([
            ScreenConfiguration(
                screenID: screen.id,
                wallpaper: .html(source: source, config: config),
                savedVideoBookmarkData: nil
            )
        ])

        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            powerMonitor: FakePowerMonitor(),
            fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(),
            displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))

        defer { screen.resetRuntimeSession() }
        defer { manager.tearDownForTermination() }
        try await CoordinationNotificationScope.$current.withValue(UUID()) {
            try await body(manager, screen)
        }
    }

    private static func runWithSceneConfiguration(
        descriptor: SceneDescriptor,
        _ body: (ScreenManager, Screen) async throws -> Void
    ) async throws {
        guard let screen = NSScreen.screens.first.map(Screen.init(nsScreen:)) else {
            Issue.record("No NSScreen available for ScreenManager coordination test")
            return
        }
        let originalConfigurations = SettingsManager.shared.loadConfigurations()
        defer { SettingsManager.shared.replaceAllConfigurations(originalConfigurations) }

        SettingsManager.shared.replaceAllConfigurations([
            ScreenConfiguration(screenID: screen.id, wallpaper: .scene(descriptor))
        ])

        let manager = ScreenManager(startupOptions: ScreenManagerStartupOptions(
            restoreSavedWallpapers: false,
            startAutomation: false,
            powerMonitor: FakePowerMonitor(),
            fullScreenDetector: FakeFullScreenDetector(),
            playableVideoLoader: FakePlayableVideoLoader(),
            displayRegistry: FakeDisplayRegistry(screens: [screen]),
            featureCatalog: FeatureCatalog(capabilities: .pro)
        ))

        defer { screen.resetRuntimeSession() }
        defer { manager.tearDownForTermination() }
        try await CoordinationNotificationScope.$current.withValue(UUID()) {
            try await body(manager, screen)
        }
    }

    private static func makeTemporaryVideoBookmark(prefix: String) throws -> (url: URL, bookmark: Data) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveWallpaper-\(prefix)-\(UUID().uuidString).mp4")
        try Data([0x00, 0x01]).write(to: url)
        let bookmark = try url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        return (url, bookmark)
    }

    private static func makeSceneDescriptor() -> SceneDescriptor {
        SceneDescriptor(
            workshopID: "scene-refresh-\(UUID().uuidString)",
            cacheRelativePath: "wpe-cache/scene-refresh",
            entryFile: "scene.json",
            capabilityTier: .imageOnly
        )
    }

    private static func isSameSession(
        _ lhs: (any WallpaperRuntimeSession)?,
        _ rhs: TestRuntimeSession
    ) -> Bool {
        guard let lhs else { return false }
        return ObjectIdentifier(lhs as AnyObject) == ObjectIdentifier(rhs)
    }

    private static func expectChange(
        notificationFor screen: Screen,
        _ mutation: () -> Void
    ) async throws {
        let capture = attachConfigurationObserver()
        defer { capture.detach() }

        mutation()
        try await capture.waitForNotifications(count: 1, timeout: .seconds(3))

        #expect(capture.notifications.count == 1)
        #expect(capture.notifications.first?.screenID == screen.id)
    }

    private static func attachConfigurationObserver() -> ConfigurationNotificationCapture {
        guard let scope = CoordinationNotificationScope.current else {
            preconditionFailure("Configuration observers must run inside their fixture's notification scope")
        }
        return ConfigurationNotificationCapture(name: .wallpaperConfigurationDidChange, scope: scope)
    }

    private static func drainMainQueue() async {
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(100))
        await Task.yield()
    }

    private static func waitUntil(
        timeout: Duration,
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("Timed out waiting for deferred asset configuration")
    }
}

@MainActor
private final class AssetReadinessConfigurationPersistence: ScreenConfigurationPersisting {
    private var configurations: [CGDirectDisplayID: ScreenConfiguration] = [:]

    func getConfiguration(for screenID: CGDirectDisplayID) -> ScreenConfiguration? {
        configurations[screenID]
    }

    func saveConfiguration(_ configuration: ScreenConfiguration) {
        configurations[configuration.screenID] = configuration
    }

    func cleanSettingsForScreen(_ screenID: CGDirectDisplayID) {
        configurations[screenID] = nil
    }

    func loadConfigurations() -> [ScreenConfiguration] {
        Array(configurations.values)
    }

    func replaceAllConfigurations(_ configurations: [ScreenConfiguration]) {
        self.configurations = Dictionary(
            uniqueKeysWithValues: configurations.map { ($0.screenID, $0) }
        )
    }
}

/// The product posts on an unstructured main-actor Task, which inherits this
/// test-only token. queue:nil keeps that token visible to the synchronous observer;
/// a dispatch-queued observer would lose it. No product controller is substituted.
private enum CoordinationNotificationScope {
    @TaskLocal static var current: UUID?
}

private final class ConfigurationNotificationCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [ScreenChangeRecord] = []
    private var observer: NSObjectProtocol?

    init(name: Notification.Name, scope: UUID) {
        observer = NotificationCenter.default.addObserver(
            forName: name,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard CoordinationNotificationScope.current == scope else { return }
            let record = ScreenChangeRecord(
                screenID: ConfigurationNotificationCapture.screenID(from: notification)
            )
            self?.append(record)
        }
    }

    deinit {
        detach()
    }

    var notifications: [ScreenChangeRecord] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func detach() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
    }

    func waitForNotifications(count: Int, timeout: Duration) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if notifications.count >= count { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func append(_ record: ScreenChangeRecord) {
        lock.lock()
        defer { lock.unlock() }
        storage.append(record)
    }

    private static func screenID(from notification: Notification) -> CGDirectDisplayID? {
        let raw = notification.userInfo?["screenID"]
        if let direct = raw as? CGDirectDisplayID { return direct }
        if let number = raw as? NSNumber { return CGDirectDisplayID(number.uint32Value) }
        return nil
    }
}

private struct ScreenChangeRecord: Sendable {
    let screenID: CGDirectDisplayID?
}

@MainActor
private final class TestRuntimeSession: WallpaperRuntimeSession, HTMLWallpaperConfigApplying {
    let wallpaperType: WallpaperType
    private(set) var appliedProfiles: [WallpaperPerformanceProfile] = []
    private(set) var cleanupCount = 0
    private(set) var appliedHTMLConfigs: [HTMLConfig] = []
    var prepareAction: (@MainActor () async -> WallpaperPreparationResult)?

    init(wallpaperType: WallpaperType) {
        self.wallpaperType = wallpaperType
    }

    var summary: WallpaperSessionSummary {
        WallpaperSessionSummary(
            wallpaperType: wallpaperType,
            activity: .active,
            supportsPlaybackControl: false,
            subtitle: nil
        )
    }

    var videoPlayer: WallpaperVideoPlayer? { nil }
    var wallpaperWindow: NSWindow? { nil }

    func show() {}

    func applyPerformanceProfile(_ profile: WallpaperPerformanceProfile) {
        appliedProfiles.append(profile)
    }

    func updateFrame(to frame: CGRect) {}
    func prepareForDisplay(timeout _: Duration) async -> WallpaperPreparationResult {
        await prepareAction?() ?? .ready
    }

    func cleanup() { cleanupCount += 1 }

    func applyHTMLConfig(_ config: HTMLConfig) -> Bool {
        appliedHTMLConfigs.append(config)
        return true
    }
}

@MainActor
private final class AppWindowPauseTestScreen: NSScreen {
    nonisolated let displayID: UInt32

    init(displayID: UInt32) {
        self.displayID = displayID
        super.init()
    }

    override var frame: NSRect {
        NSRect(x: 0, y: 0, width: 1000, height: 1000)
    }

    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [NSDeviceDescriptionKey("NSScreenNumber"): displayID]
    }

    override var localizedName: String {
        "App-window pause fixture"
    }
}
