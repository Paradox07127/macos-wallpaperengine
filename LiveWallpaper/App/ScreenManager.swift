import Combine
import LiveWallpaperCore
import Observation
import SwiftUI

@MainActor @Observable
final class ScreenManager {
    var screens: [Screen] = []
    /// Master render gate: whether ALL wallpaper pipelines may display.
    var wallpapersGloballyEnabled: Bool =
        UserDefaults.appScoped().object(forKey: ScreenManager.globallyEnabledDefaultsKey) as? Bool ?? true

    static let globallyEnabledDefaultsKey = "loomscreen.wallpapers.globallyEnabled.v1"

    var wallpaperSessionState = WallpaperSessionState()
    var wallpaperSessionStateVersion: UInt64 { wallpaperSessionState.version }
    var wallpaperSessionSummaryCache: WallpaperSessionSummaryCache { wallpaperSessionState.summaryCache }
    #if !LITE_BUILD
    let wpeImportTracker = WPEImportTracker()
    #endif
    let bookmarkDisplayNameCache = BookmarkDisplayNameCache()
    let displaySettings: DisplaySettingsCoordinator
    /// Monitor overlay per display, keyed by `displayFingerprint`; write-through
    /// to global settings. Observed so the sidebar page and menu bar track edits.
    var monitorOverlays: [String: MonitorOverlayConfiguration] = SettingsManager.shared.loadMonitorOverlays()
    /// Weather layer per display, keyed by `displayFingerprint`; write-through to global settings.
    var weatherOverlays: [String: WeatherOverlayConfiguration] = SettingsManager.shared.loadWeatherOverlays()
    /// User-assigned display names keyed by `displayFingerprint`; write-through
    /// to global settings, re-applied to every rebuilt `Screen` on refresh.
    var screenNames: [String: String] = SettingsManager.shared.loadScreenNames()
    @ObservationIgnored var lastSeenPreservePlaybackOnLock: Bool

    @ObservationIgnored var cleanupTasks: Set<AnyCancellable> = []
    /// One-way application-termination latch.
    @ObservationIgnored var isTerminating = false
    @ObservationIgnored var onWallpaperSelectionChange: (@MainActor (ScreenConfiguration, String) -> Void)?
    @ObservationIgnored let displayRegistry: any DisplayRegistering
    @ObservationIgnored let featureCatalog: FeatureCatalog
    @ObservationIgnored let originReconciler: any OriginReconciler
    @ObservationIgnored let configurationStore: WallpaperConfigurationStore
    @ObservationIgnored let globalSettings: any GlobalSettingsPersisting
    @ObservationIgnored let ambientSessionBuilder = AmbientWallpaperSessionBuilder()
    #if !LITE_BUILD
    @ObservationIgnored var sceneSpanGroups: [UUID: SceneSpanWallpaperGroup] = [:]
    @ObservationIgnored var sceneSpanProposals: [UUID: [CGDirectDisplayID: ScreenConfiguration]] = [:]
    @ObservationIgnored var sceneMirrorGroups: [UUID: SceneMirrorEntry] = [:]
    @ObservationIgnored var desktopClickObserver: DesktopClickObserver?
    #endif
    @ObservationIgnored let automationCoordinator = WallpaperAutomationCoordinator()
    @ObservationIgnored let powerMonitor: any PowerMonitoring
    @ObservationIgnored let playbackStateSubject = CurrentValueSubject<Bool, Never>(false)
    @ObservationIgnored let fullScreenDetector: any FullScreenDetecting
    @ObservationIgnored private let playableVideoLoader: any PlayableVideoLoading
    @ObservationIgnored let memoryPressureWatcher: any MemoryPressureWatching
    @ObservationIgnored private(set) var restoresSavedWallpapersOnScreenRefresh: Bool
    @ObservationIgnored private(set) var isInCrashRecovery: Bool
    @ObservationIgnored var openingBatch: WallpaperOpeningBatch?
    @ObservationIgnored var lastScreenSignatures: [CGDirectDisplayID: ScreenConfigurationSignature] = [:]
    let wallpaperLoads = WallpaperLoadState()
    @ObservationIgnored var transientRuntimeErrors: [CGDirectDisplayID: WallpaperRuntimeError] = [:]
    /// Non-nil: that screen's transient error belongs to this candidate, which never committed.
    @ObservationIgnored var failedProposals: [CGDirectDisplayID: ScreenConfiguration] = [:]
    @ObservationIgnored var renderingActivityToken: (any NSObjectProtocol)?
    /// The latest preset-library update queued for each display and the descriptor its patch diffs from; each one waits for the one before it.
    @ObservationIgnored var scenePresetUpdateTasks: [CGDirectDisplayID: (task: Task<Void, Never>, baseline: SceneDescriptor)] = [:]
    enum UserAbsenceReason: Hashable {
        case screenLocked
        case displaySleep
        case systemSleep
        case sessionInactive
    }

    /// Reasons the user is not watching the desktop.
    @ObservationIgnored var userAbsenceReasons: Set<UserAbsenceReason> = []
    @ObservationIgnored let userPresenceProbe: any UserPresenceProbing
    @ObservationIgnored let absenceRevalidationGrace: Duration
    @ObservationIgnored let absenceRevalidationPollInterval: Duration
    /// When each reason was recorded, for the revalidation grace period.
    @ObservationIgnored var absenceMarkedAt: [UserAbsenceReason: ContinuousClock.Instant] = [:]
    @ObservationIgnored var absenceRevalidationTimer: Task<Void, Never>?
    var isUserAbsent: Bool { !userAbsenceReasons.isEmpty }
    /// Feeds memory pressure into the performance policy without changing user playback intent.
    @ObservationIgnored var memoryPressureLevel = SystemMemoryPressureLevel.normal
    @ObservationIgnored var systemPrefersReducedResourceUsage = false {
        didSet {
            guard systemPrefersReducedResourceUsage != oldValue else { return }
            Logger.info(
                "System reduced-resource preference changed to \(systemPrefersReducedResourceUsage); refreshing wallpaper performance policy",
                category: .powerMonitor
            )
            refreshPerformancePolicyForAllScreens()
        }
    }

    /// Why each screen is suspended, for the UI to explain itself.
    var suspendReasonsByScreen: [CGDirectDisplayID: Set<WallpaperSuspendReason>] = [:]
    @ObservationIgnored private var playbackStateMachines: [CGDirectDisplayID: WallpaperPlaybackStateMachine] = [:]

    func playbackStateMachine(for screenID: CGDirectDisplayID) -> WallpaperPlaybackStateMachine {
        if let machine = playbackStateMachines[screenID] { return machine }
        let fingerprint = screens.first { $0.id == screenID }?.displayFingerprint
        let machine = WallpaperPlaybackStateMachine(
            userIntendsToPlay: !isUserPaused(screenID, fingerprint: fingerprint)
        )
        playbackStateMachines[screenID] = machine
        return machine
    }

    /// Session install/replace/release must not leak the previous session's intent into the machine: drop the entry; the rebuild starts from the persisted manual pause.
    func resetPlaybackStateMachine(for screen: Screen) {
        playbackStateMachines.removeValue(forKey: screen.id)
        guard let playback = screen.playbackController else { return }
        let paused = isUserPaused(screen.id, fingerprint: screen.displayFingerprint)
        let machine = WallpaperPlaybackStateMachine(userIntendsToPlay: !paused)
        playbackStateMachines[screen.id] = machine
        if let adopting = playback as? any WallpaperIntentMachineAdopting {
            adopting.adoptPlaybackStateMachine(machine)
        }
        // Adoption copies the fresh session's play intent over the machine, and only pause() stops the renderer.
        if paused, playback.userIntendsToPlay {
            playback.pause()
        }
    }

    static func userPauseKey(screenID: CGDirectDisplayID, fingerprint: String?) -> String {
        if let fingerprint, !fingerprint.isEmpty, !fingerprint.isUnknownDisplayFingerprint {
            return fingerprint
        }
        return "id:\(screenID)"
    }

    func isUserPaused(_ screenID: CGDirectDisplayID, fingerprint: String?) -> Bool {
        globalSettings.loadGlobalSettings().pausedDisplayKeys
            .contains(Self.userPauseKey(screenID: screenID, fingerprint: fingerprint))
    }

    @ObservationIgnored lazy var playbackCoordinator = PlaybackCoordinator(
        configurationStore: configurationStore,
        configurationCommands: configurationController,
        playableVideoLoader: playableVideoLoader,
        applyPolicy: { [weak self] screen in
            self?.applyPerformancePolicy(to: screen)
        },
        applyVideoEffects: { [weak self] screen, config in
            self?.effectsCoordinator.applyVideoEffects(for: screen, config: config)
        },
        prepareVideoEffects: { [weak self] player, screen, config in
            guard let self else { return false }
            return await effectsCoordinator.prepareVideoEffects(
                for: player,
                screen: screen,
                config: config
            )
        },
        effectsWorkRevision: { [weak self] screenID, player in
            guard let self, effectsCoordinatorWasInitialized else {
                return nil
            }
            return effectsCoordinator.workRevision(
                for: screenID,
                player: player
            )
        },
        effectsWorkIsActive: { [weak self] screenID, player in
            guard let self, effectsCoordinatorWasInitialized else {
                return false
            }
            return effectsCoordinator.hasActiveWork(
                for: screenID,
                player: player
            )
        },
        retireVideoEffectsWork: { [weak self] screenID, player in
            guard let self, effectsCoordinatorWasInitialized else { return }
            effectsCoordinator.retireWork(
                for: screenID,
                player: player
            )
        },
        refreshRateLookup: { [weak self] screenID in
            self?.getScreenRefreshRate(for: screenID) ?? 60
        },
        screensProvider: { [weak self] in
            self?.screens ?? []
        },
        markSessionStateChanged: { [weak self] in
            self?.commitWallpaperSessionState()
        },
        releaseRuntimeSession: { [weak self] screen in
            self?.releaseRuntimeSession(screen)
        },
        resetPlaybackStateMachine: { [weak self] screen in
            self?.resetPlaybackStateMachine(for: screen)
        },
        notifyWallpaperSessionChanged: { [weak self] in
            self?.notifyWallpaperSessionChanged()
        },
        refreshOtherAudioLeadership: { [weak self] in
            self?.htmlCoordinator.refreshAudioLeadership()
        },
        reportRuntimeError: { [weak self] screenID, error in
            self?.setTransientRuntimeError(error, for: screenID)
        },
        reportPreparationFailure: { [weak self] screenID, error, proposal in
            self?.setTransientRuntimeError(error, for: screenID, failedProposal: proposal)
        },
        originReconciler: originReconciler,
        isGloballyEnabled: { [weak self] in
            self?.wallpapersGloballyEnabled ?? true
        },
        isRuntimeInstallationAllowed: { [weak self] in
            guard let self else { return false }
            return !isTerminating
        },
        claimOpening: { [weak self] id in
            self?.openingBatch?.claim(id)
        },
        deferDuringWorkshopMutation: { [weak self] screen, configuration, beforeCommit in
            #if LITE_BUILD
            nil
            #else
            self?.deferSessionDuringWorkshopMutation(for: screen, configuration: configuration, beforeCommit: beforeCommit)
            #endif
        }
    )
    #if !LITE_BUILD
    @ObservationIgnored lazy var wpeImportCoordinator = WPEImportCoordinator(
        tracker: wpeImportTracker,
        configurationStore: configurationStore,
        saveConfiguration: { [weak self] config in
            self?.saveConfiguration(config)
        },
        restoreWallpaperSession: { [weak self] screen, config, preservingState, beforeCommit in
            self?.restoreWallpaperSession(
                for: screen,
                configuration: config,
                preservingState: preservingState,
                intent: .proposal,
                beforeCommit: beforeCommit
            )
        },
        reportFailure: { [weak self] screen, cause, origin, descriptor in
            self?.recordSceneImportFailure(cause, origin: origin, descriptor: descriptor, for: screen)
        },
        persistOriginBookmarkRefresh: { [weak self] origin, refreshed in
            self?.persistRuntimeWPEBookmarkRefresh(origin: origin, with: refreshed)
        },
        isLifecycleActive: { [weak self] in
            guard let self else { return false }
            return !isTerminating
        }
    )
    #endif
    @ObservationIgnored lazy var configurationController = DisplayConfigurationController(
        store: configurationStore,
        bookmarkDisplayNameCache: bookmarkDisplayNameCache,
        releaseRuntimeSession: { [weak self] screenID in
            guard let self,
                  let screen = screens.first(where: { $0.id == screenID }) else { return }
            Logger.warning("Removing invalid resource configuration for screen \(screenID)", category: .settings)
            releaseRuntimeSession(screen)
        },
        notifyWallpaperSessionChanged: { [weak self] in
            self?.notifyWallpaperSessionChanged()
        },
        advanceSceneMutationIntent: { [weak self] screenID in
            self?.advanceScenePropertyMutationIntent(for: screenID)
        },
        configurationDidCommit: { [weak self] screenID in
            guard let screen = self?.screens.first(where: { $0.id == screenID }) else { return }
            screen.configurationRevision &+= 1
        }
    )
    @ObservationIgnored var transitionRegistry: PlaybackTransitionRegistry {
        playbackCoordinator.transition
    }

    @ObservationIgnored lazy var automationOrchestrator = WallpaperAutomationOrchestrator(
        configurationStore: configurationStore,
        automationCoordinator: automationCoordinator,
        screensProvider: { [weak self] in
            self?.screens ?? []
        },
        saveConfiguration: { [weak self] config in
            self?.saveConfiguration(config)
        },
        restoreProposedConfiguration: { [weak self] screen, configuration in
            self?.restoreProposedWallpaperSession(
                for: screen,
                configuration: configuration
            )
        },
        bumpTransition: { [weak self] screenID in
            self?.bumpTransition(for: screenID) ?? 0
        },
        isCurrentTransition: { [weak self] generation, screenID in
            self?.isCurrentTransition(generation, for: screenID) ?? false
        },
        prepareAutomation: { [weak self] screen, config, source, intended in
            guard let self else { return .cancelled }
            return await prepareAutomationWallpaper(config, for: screen, source: source, isStillIntended: intended)
        },
        automationAllowed: { [weak self] in
            self?.wallpapersGloballyEnabled == true && self?.isTerminating == false
        },
        libraryEntries: { [weak self] in
            guard let self else { return [] }
            let capabilities = featureCatalog.capabilities
            return LibraryShufflePolicy.liveEntries(canRender: { capabilities.canRender($0) })
        }
    )
    /// Keyed by `displayFingerprint`; read by the Edit Desk's undo and the playlist sheet's preview to spot a switch they did not make.
    @ObservationIgnored var automaticSwitchMarks: [String: AutomaticSwitchMark] = [:]
    @ObservationIgnored lazy var htmlCoordinator: HTMLWallpaperCoordinator = .init(
        configurationStore: configurationStore,
        screensProvider: { [weak self] in
            self?.screens ?? []
        },
        saveConfiguration: { [weak self] config in
            self?.saveConfiguration(config)
        },
        restoreWallpaperSession: { [weak self] screen, config, preservingState, beforeCommit in
            self?.restoreWallpaperSession(
                for: screen,
                configuration: config,
                preservingState: preservingState,
                intent: .proposal,
                beforeCommit: beforeCommit
            )
        },
        notifyWallpaperSessionChanged: { [weak self] in
            self?.notifyWallpaperSessionChanged()
        },
        originReconciler: originReconciler,
        audioMutedByApplicationRule: { [weak self] in
            self?.playbackCoordinator.audioMutedByApplicationRule ?? false
        },
        prepareSource: { [weak self] source, bookmarkID, wpeOrigin in
            guard let self else { return source }
            return ambientSessionBuilder.refreshingHTMLSource(
                source,
                onBookmarkRefresh: { [weak self] original, refreshed in
                    self?.persistRuntimeHTMLBookmarkRefresh(
                        matching: original,
                        with: refreshed,
                        bookmarkID: bookmarkID,
                        ownerOrigin: wpeOrigin
                    )
                }
            )
        }
    )
    @ObservationIgnored var effectsCoordinatorWasInitialized = false
    @ObservationIgnored lazy var effectsCoordinator: WallpaperEffectsCoordinator = {
        self.effectsCoordinatorWasInitialized = true
        return WallpaperEffectsCoordinator(
            configurationStore: self.configurationStore,
            screensProvider: { [weak self] in
                self?.screens ?? []
            },
            saveConfiguration: { [weak self] config in
                self?.saveConfiguration(config)
            },
            weatherOverlay: { [weak self] screen in
                self?.weatherOverlay(for: screen) ?? .default
            },
            saveWeatherOverlay: { [weak self] overlay, screen in
                self?.storeWeatherOverlay(overlay, for: [screen])
            },
            applyFrameRateLimit: { [weak self] limit, screen in
                self?.applyFrameRateLimit(limit, to: screen)
            },
            screenRefreshRate: { [weak self] screenID in
                self?.getScreenRefreshRate(for: screenID) ?? 60
            },
            isScreenSuspended: { [weak self] screenID in
                guard let self else { return true }
                return !(suspendReasonsByScreen[screenID] ?? []).isEmpty
            },
            weatherWidgetPlaced: { [weak self] in
                self?.hasEnabledWeatherWidget ?? false
            },
            isGloballyEnabled: { [weak self] in
                self?.wallpapersGloballyEnabled ?? true
            }
        )
    }()

    var weatherService: WeatherReactiveService {
        let coordinator = effectsCoordinator
        // Ignore mutations while AppKit is terminating (SwiftUI may still reevaluate).
        if isTerminating {
            coordinator.shutdown()
        }
        return coordinator.weatherService
    }

    @ObservationIgnored lazy var lockScreenSnapshotCoordinator = LockScreenSnapshotCoordinator { [weak self] in
        self?.captureDesktopSnapshotsForLockIfNeeded()
    }

    /// Bumped each time `observeFullScreenChanges()` registers a new observer.
    @ObservationIgnored var fullScreenTrackingGeneration: UInt64 = 0
    /// Per-display latch for the *occlusion* arm of the adaptive frame-rate throttle so the policy can apply hysteresis (avoids flapping as window coverage hovers near the enter/exit thresholds).
    @ObservationIgnored var adaptiveFrameRateOcclusionThrottled: [CGDirectDisplayID: Bool] = [:]

    #if !LITE_BUILD
    /// Only sessions Loomscreen actually stopped for an in-place Steam update
    /// are eligible for the matching post-update reload.
    @ObservationIgnored var workshopMutationSuspendedScreenIDs: [String: Set<CGDirectDisplayID>] = [:]
    /// Candidates cancelled mid-preparation by a rewrite; `generation` is the cancelling transition, `revision` the saved configuration's at parking.
    @ObservationIgnored var workshopMutationParkedProposals: [CGDirectDisplayID: (generation: Int, revision: UInt64, configuration: ScreenConfiguration)] = [:]
    #endif

    // MARK: - Initialization

    init(startupOptions: ScreenManagerStartupOptions) {
        configurationStore = startupOptions.configurationStore ?? WallpaperConfigurationStore()
        let globalSettings = startupOptions.globalSettings ?? SettingsManager.shared
        self.globalSettings = globalSettings
        lastSeenPreservePlaybackOnLock = globalSettings.loadGlobalSettings().preservePlaybackOnLock
        displayRegistry = startupOptions.displayRegistry ?? DisplayRegistry()
        featureCatalog = startupOptions.featureCatalog
        originReconciler = startupOptions.originReconciler
        powerMonitor = startupOptions.powerMonitor ?? PowerMonitor.shared
        fullScreenDetector = startupOptions.fullScreenDetector ?? FullScreenDetector()
        playableVideoLoader = startupOptions.playableVideoLoader ?? PlayableVideoLoader()
        memoryPressureWatcher = startupOptions.memoryPressureWatcher
        userPresenceProbe = startupOptions.userPresenceProbe
        absenceRevalidationGrace = startupOptions.absenceRevalidationGrace
        absenceRevalidationPollInterval = startupOptions.absenceRevalidationPollInterval
        restoresSavedWallpapersOnScreenRefresh = startupOptions.restoreSavedWallpapers
        isInCrashRecovery = startupOptions.startsInCrashRecovery
        displaySettings = DisplaySettingsCoordinator()

        Logger.debug("ScreenManager initializing", category: .screenManager)
        setupPowerMonitoring()
        setupScreenObservers()
        if startupOptions.seedsUserAbsenceAtLaunch {
            seedUserAbsenceBaseline()
        }
        setupMemoryPressureMonitoring()
        setupFullScreenDetection()
        if featureCatalog.isEnabled(.lockScreenSnapshots) {
            _ = lockScreenSnapshotCoordinator
        }

        NotificationCenter.default.publisher(for: WallpaperVideoPlayer.didChangePlaybackStateNotification)
            .sink { [weak self] _ in
                self?.commitWallpaperSessionState()
            }
            .store(in: &cleanupTasks)

        NotificationCenter.default.publisher(for: .wallpaperConfigurationDidChange)
            .sink { [weak self] _ in
                // Saves can precede installation in the same transaction; observe after it commits.
                Task { @MainActor [weak self] in
                    await Task.yield()
                    self?.syncSystemWallpaperSelection()
                }
                self?.automationOrchestrator.refreshMonitoringIfActive()
                guard let self, effectsCoordinatorWasInitialized else { return }
                effectsCoordinator.reconcileEnvironmentOverlays()
            }
            .store(in: &cleanupTasks)

        NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                NSTimeZone.resetSystemTimeZone()
                self?.automationOrchestrator.handleTimeZoneChange()
            }
            .store(in: &cleanupTasks)

        observeVolumeMounts()
        #if !LITE_BUILD
        observeWorkshopRepositoryMutations()
        #endif

        var generator = SystemRandomNumberGenerator()
        if startupOptions.playsOpening, wallpapersGloballyEnabled,
           let effect = WallpaperOpeningEffect.resolve(WallpaperOpeningChoice.stored(), using: &generator) {
            openingBatch = WallpaperOpeningBatch(displayIDs: Set(displayRegistry.currentScreens().map(\.id)), effect: effect)
        }
        refreshScreens()
        if startupOptions.startAutomation {
            startAutomation()
        }
        Logger.debug("ScreenManager initialization complete", category: .screenManager)
    }

    func noteManualWallpaperApplied() {
        guard isInCrashRecovery else { return }
        isInCrashRecovery = false
        restoresSavedWallpapersOnScreenRefresh = true
        startAutomation()
    }

    private func startAutomation() {
        if featureCatalog.isEnabled(.playlists) || featureCatalog.isEnabled(.scheduleAutomation) {
            automationOrchestrator.startMonitoring()
        }
        if featureCatalog.isEnabled(.weatherReactive) {
            startWeatherMonitoring()
        }
    }

    // MARK: - Public Interface

    func reloadWallpaperForScreen(_ screen: Screen) {
        guard !isTerminating else { return }
        Logger.notice("Manually reloading wallpaper for screen \(screen.id)", category: .screenManager)

        guard let configuration = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint) else {
            releaseRuntimeSession(screen)
            return
        }

        primeBookmarkDisplayNames(from: configuration)
        // Keep live session until replacement reaches first-frame readiness.
        restoreWallpaperSession(for: screen, configuration: configuration, preservingState: false)
    }

    // MARK: - Helper Methods

    @ObservationIgnored var refreshRateCache: [CGDirectDisplayID: Int] = [:]

    /// Use the selected mode's nominal rate; variable-refresh modes fall back to AppKit's active ceiling.
    func getScreenRefreshRate(for screenID: CGDirectDisplayID) -> Int {
        if let cached = refreshRateCache[screenID] { return cached }

        let modeRate = CGDisplayCopyDisplayMode(screenID).map(\.refreshRate) ?? 0
        let rate = modeRate > 0
            ? max(1, Int(modeRate.rounded()))
            : (displayRegistry.findNSScreen(for: screenID)?.maximumFramesPerSecond ?? 60)
        refreshRateCache[screenID] = rate
        return rate
    }
}
