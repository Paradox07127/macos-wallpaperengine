import Combine
import LiveWallpaperCore
import Observation
import SwiftUI

enum WallpaperSessionRestoreIntent: Equatable {
    /// Restore persisted config; tear down live session if it cannot describe a runtime.
    case persistedConfiguration
    /// Applies a not-yet-committed user/automation proposal. Invalid proposals
    /// must not disturb the runtime or configuration that is still authoritative.
    case proposal
}

struct LegacyFingerprintMapping: Equatable {
    let legacy: String
    let current: String
}

extension ScreenManager {
    /// `reloading`: displays whose sessions are rebuilt even while the rest are preserved.
    func refreshScreens(preserveRuntimeSessions: Bool = true, reloading: Set<CGDirectDisplayID> = []) {
        guard !isTerminating else { return }
        let newScreens = displayRegistry.currentScreens()
        migrateLegacyDisplayIdentities(of: newScreens)
        // Screens are rebuilt from NSScreen on every refresh, so the user's names
        // have to be re-attached here or they vanish on the next display change.
        for screen in newScreens {
            screen.customName = screenNames[screen.displayFingerprint]
        }
        Logger.screensDetected(newScreens.count)

        let oldScreens = screens
        let oldScreensByID = Dictionary(
            oldScreens.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let oldScreenIDs = Set(oldScreensByID.keys)
        let newScreenIDs = Set(newScreens.map(\.id))

        for screenID in oldScreenIDs.subtracting(newScreenIDs) {
            if let screen = oldScreensByID[screenID] {
                Logger.info("Cleaning up removed screen \(screenID)", category: .screenManager)
                releaseRuntimeSession(screen)
            }
        }

        // A recycled/repurposed CGDirectDisplayID (same ID, different physical panel) reports a new displayFingerprint.
        let identityChangedIDs = Set(newScreens.compactMap { newScreen -> CGDirectDisplayID? in
            guard let oldScreen = oldScreensByID[newScreen.id],
                  oldScreen.displayFingerprint != newScreen.displayFingerprint else { return nil }
            return newScreen.id
        })
        for screen in oldScreens where identityChangedIDs.contains(screen.id) {
            Logger.info("Display \(screen.id) fingerprint changed — releasing prior panel's session", category: .screenManager)
            releaseRuntimeSession(screen)
        }

        let forcedReloadIDs = oldScreenIDs.intersection(newScreenIDs).subtracting(identityChangedIDs)
            .intersection(preserveRuntimeSessions ? reloading : newScreenIDs)
        for screen in oldScreens where forcedReloadIDs.contains(screen.id) {
            releaseRuntimeSession(screen)
        }

        if preserveRuntimeSessions {
            for newScreen in newScreens where !identityChangedIDs.contains(newScreen.id) && !forcedReloadIDs.contains(newScreen.id) {
                guard let existingScreen = oldScreensByID[newScreen.id] else { continue }
                newScreen.adoptRuntimeSession(from: existingScreen)
            }
        }

        screens = newScreens

        let reloadIDs = newScreenIDs.subtracting(oldScreenIDs).union(identityChangedIDs).union(forcedReloadIDs)
        for screen in newScreens where reloadIDs.contains(screen.id) {
            Logger.info("Configuring new screen \(screen.id)", category: .screenManager)
            if restoresSavedWallpapersOnScreenRefresh {
                loadConfigurationForScreen(screen)
            }
        }

        updateAllWindowFrames()

        commitWallpaperSessionState()
        updateFullScreenFallbackPolling()

        if !wallpapersGloballyEnabled {
            applyGlobalRenderGate()
        }

        automationOrchestrator.refreshMonitoringIfActive()
        if effectsCoordinatorWasInitialized {
            effectsCoordinator.screensDidChange(arrivedScreenIDs: reloadIDs)
        }
        #if !MAS_BUILD
        displaySettings.forgetDisplaysBackOnline(in: newScreens)
        #endif
        NotificationCenter.default.post(name: .screensRefreshed, object: nil)
    }

    func clearWallpaperForScreen(_ screen: Screen) {
        Logger.notice("Clearing wallpaper for screen \(screen.id)", category: .screenManager)
        if var configuration = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint) {
            configuration.rememberCurrentSceneCustomization()
            if !configuration.savedSceneCustomizations.isEmpty {
                var settings = globalSettings.loadGlobalSettings()
                var archived = settings.clearedSceneCustomizations[screen.displayFingerprint] ?? []
                for descriptor in configuration.savedSceneCustomizations {
                    archived.removeAll { $0.isSameScene(as: descriptor) }
                    archived.append(descriptor)
                }
                settings.clearedSceneCustomizations[screen.displayFingerprint] = archived
                globalSettings.saveGlobalSettings(settings)
                let generation = beginExplicitWallpaperSelection(for: screen)
                let revision = configurationStore.revision(for: screen.id)
                Task { @MainActor [weak self] in
                    await SettingsManager.shared.flushPendingWrites()
                    guard SettingsManager.shared.persistenceStatus.phases[.globalSettings] == .saved else {
                        Logger.error("Wallpaper clear kept its source configuration because scene settings could not be saved", category: .screenManager)
                        return
                    }
                    guard let self, !isTerminating, isCurrentTransition(generation, for: screen.id),
                          configurationStore.revision(for: screen.id) == revision,
                          let current = screens.first(where: { $0.id == screen.id && $0.displayFingerprint == screen.displayFingerprint }) else { return }
                    finishClearingWallpaper(for: current)
                }
                return
            }
        }
        finishClearingWallpaper(for: screen)
    }

    private func finishClearingWallpaper(for screen: Screen) {
        releaseRuntimeSession(screen)
        configurationController.remove(for: screen.id)
        restoreOriginalDesktopPicture(for: screen)
        notifyWallpaperSessionChanged()
        NotificationCenter.default.post(name: .wallpaperSelectionCleared, object: self,
                                        userInfo: [Notification.clearedDisplayIDKey: screen.id])
    }

    /// `isDeleted` names the queue and library entries that point at the content being removed.
    func clearWallpaperOfType(_ type: WallpaperType, for screen: Screen, deleting isDeleted: (WallpaperQueueEntry) -> Bool) {
        guard var config = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint) else { return }
        let deletedContent = config.activeWallpaper

        let wasActive = (config.activeWallpaper.wallpaperType == type)
        // Clear wpeOrigin when leaving a scene so reloads cannot revive deleted content.
        if wasActive, type == .scene {
            config.wpeOrigin = nil
        }

        switch type {
        case .video:
            config.savedVideoBookmarkData = nil
            config.playlistBookmarks = nil
            config.playlistPrimaryIndex = nil
        case .html:
            config.savedHTMLSource = nil
            config.savedHTMLConfig = nil
        case .scene:
            config.savedSceneDescriptor = nil
        }

        // Saved before the switch starts, so the caller's later origin scrub finds nothing to save and cannot void the candidate.
        saveConfiguration(config)
        guard wasActive else { return }
        automationOrchestrator.replaceDeletedContent(
            matching: { isDeleted($0) || SchedulePolicy.isSameContent($0.content, deletedContent) }, for: screen,
            onExhausted: { [weak self, weak screen] in
                guard let self, let screen else { return }
                clearWallpaperForScreen(screen)
            }
        )
    }

    /// Tears down the live runtime session without changing saved configuration.
    func releaseRuntimeSession(_ screen: Screen) {
        adaptiveFrameRateOcclusionThrottled[screen.id] = nil
        suspendReasonsByScreen[screen.id] = nil
        bumpTransition(for: screen.id)
        if effectsCoordinatorWasInitialized {
            effectsCoordinator.retireAllWork(for: screen.id)
            // Not a teardown: particles are not part of the wallpaper session, and a
            // display set to draw them keeps doing so over the system wallpaper.
            effectsCoordinator.reconcileEnvironmentOverlays()
        }
        transitionRegistry.cancelAssetReadiness(for: screen.id)
        setTransientRuntimeError(nil, for: screen.id)
        screen.resetRuntimeSession()
        resetPlaybackStateMachine(for: screen)
        playbackCoordinator.refreshVideoAudioLeadership()
        htmlCoordinator.refreshAudioLeadership()
        // The reconcile above read the cleared reasons; re-deriving them keeps a standing policy suspend on the particle overlay.
        applyPerformancePolicy(to: screen)
    }

    func tearDownForTermination() {
        guard !isTerminating else { return }

        OverlayController.shared.teardownAll()
        isTerminating = true
        memoryPressureWatcher.stop()

        cleanupTasks.removeAll()
        fullScreenTrackingGeneration &+= 1
        fullScreenDetector.setFallbackPollingEnabled(false)
        fullScreenDetector.stop()
        automationOrchestrator.stopMonitoring()
        #if !LITE_BUILD
        wpeImportTracker.invalidateForTermination()
        desktopClickObserver?.stop()
        #endif
        if effectsCoordinatorWasInitialized {
            effectsCoordinator.shutdown()
        }
        if featureCatalog.isEnabled(.lockScreenSnapshots) {
            lockScreenSnapshotCoordinator.stop()
        }

        for screen in screens {
            releaseRuntimeSession(screen)
        }
    }

    func resetAllWallpaperSessions() {
        let snapshot = screens
        for screen in snapshot {
            releaseRuntimeSession(screen)
            screen.configurationRevision &+= 1
        }
        Task { @MainActor in
            for screen in snapshot {
                NotificationCenter.default.post(
                    name: .wallpaperConfigurationDidChange,
                    object: nil,
                    userInfo: ["screenID": screen.id]
                )
            }
        }
        notifyWallpaperSessionChanged()
    }

    func pruneInvalidConfigurationsIfNeeded() {
        guard !isTerminating else { return }
        configurationController.pruneInvalidConfigurations()
    }

    func loadConfigurationForScreen(_ screen: Screen) {
        guard !isTerminating, let config = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint) else { return }
        primeBookmarkDisplayNames(from: config)
        restoreWallpaperSession(for: screen, configuration: config, preservingState: false)
    }

    @discardableResult
    func restoreWallpaperSession(
        for screen: Screen,
        configuration: ScreenConfiguration,
        preservingState: Bool,
        intent: WallpaperSessionRestoreIntent = .persistedConfiguration,
        inspectPreparation: Bool = true,
        beforeCommit: @MainActor @escaping () -> Bool = { true },
        sceneCompletion: WallpaperPreparationCompletion? = nil
    ) -> RuntimePreparationWork? {
        guard !isTerminating else {
            sceneCompletion?(.cancelled, nil)
            return nil
        }
        guard let definition = WallpaperSessionDefinition(configuration: configuration) else {
            switch intent {
            case .persistedConfiguration:
                Logger.warning("Skipping malformed persisted wallpaper configuration for screen \(screen.id)", category: .screenManager)
                releaseRuntimeSession(screen)
            case .proposal:
                Logger.warning("Rejecting malformed wallpaper proposal for screen \(screen.id); keeping current runtime and configuration", category: .screenManager)
            }
            sceneCompletion?(.failed, nil)
            return nil
        }

        guard wallpapersGloballyEnabled else {
            guard beforeCommit() else {
                sceneCompletion?(.failed, nil)
                return nil
            }
            if screen.runtimeSession != nil { releaseRuntimeSession(screen) }
            notifyWallpaperSessionChanged()
            sceneCompletion?(.ready, nil)
            return nil
        }
        #if !LITE_BUILD
        if let deferred = deferSessionDuringWorkshopMutation(for: screen, configuration: configuration, beforeCommit: beforeCommit) {
            sceneCompletion?(deferred, nil)
            return nil
        }
        #endif

        switch definition {
        case .video:
            applyConfiguration(
                configuration,
                to: screen,
                preservingState: preservingState,
                forceReplacement: !preservingState,
                intent: intent,
                beforeCommit: beforeCommit
            )
            return nil
        case let .html(source, htmlConfig):
            return activateAmbientWallpaper(
                .html(source, htmlConfig),
                for: screen,
                configuration: configuration,
                beforeCommit: beforeCommit,
                completion: sceneCompletion
            )
        case let .scene(descriptor):
            return activateAmbientWallpaper(
                .scene(descriptor),
                for: screen,
                configuration: configuration,
                inspectPreparation: inspectPreparation,
                beforeCommit: beforeCommit,
                completion: sceneCompletion
            )
        }
    }

    func restoreProposedWallpaperSession(
        for screen: Screen,
        configuration: ScreenConfiguration,
        preservingState: Bool = false,
        onCommit: @MainActor @escaping () -> Void = {}
    ) {
        restoreWallpaperSession(
            for: screen,
            configuration: configuration,
            preservingState: preservingState,
            intent: .proposal,
            beforeCommit: { [weak self] in
                guard let self else { return false }
                saveConfiguration(configuration)
                onCommit()
                return true
            }
        )
    }

    func saveConfiguration(_ configuration: ScreenConfiguration) {
        guard !isTerminating else { return }
        let leavesVideo = configurationStore.get(for: configuration.screenID)?.wallpaperType == .video
            && configuration.wallpaperType != .video
        configurationController.save(configuration)
        if leavesVideo, let screen = screens.first(where: { $0.id == configuration.screenID }) {
            restoreOriginalDesktopPicture(for: screen)
        }
    }

    func updatePlaybackSpeed(_ speed: Double, for screen: Screen) {
        guard !isTerminating else { return }
        playbackCoordinator.updatePlaybackSpeed(speed, for: screen)
    }

    func updateMuted(_ muted: Bool, for screen: Screen) {
        guard !isTerminating else { return }
        playbackCoordinator.updateMuted(muted, for: screen)
    }

    func updateVideoVolume(_ volume: Double, for screen: Screen) {
        guard !isTerminating else { return }
        playbackCoordinator.updateVideoVolume(volume, for: screen)
    }

    func updateVideoColorSpace(_ colorSpace: VideoColorSpace, for screen: Screen) {
        guard !isTerminating else { return }
        playbackCoordinator.updateVideoColorSpace(colorSpace, for: screen)
    }

    func updateSceneMouseInteraction(_ enabled: Bool, for screen: Screen) {
        guard !isTerminating else { return }
        playbackCoordinator.updateSceneMouseInteraction(enabled, for: screen)
    }

    func updateSceneClickCapture(_ enabled: Bool, for screen: Screen) {
        guard !isTerminating else { return }
        playbackCoordinator.updateSceneClickCapture(enabled, for: screen)
    }

    func updateVideoDisplayMode(_ mode: VideoDisplayMode, for screen: Screen) {
        guard !isTerminating,
              var sourceConfiguration = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint),
              sourceConfiguration.wallpaperType == .video,
              sourceConfiguration.hasConfiguredVideoSource else { return }

        switch mode {
        case .perDisplay:
            let sourceBookmark = sourceConfiguration.videoBookmarkData
            var changed = false

            WallpaperSwitchGroup.$current.withValue(WallpaperSwitchGroup.forManualAction()) {
                for target in screens {
                    guard var targetConfiguration = configurationStore.get(for: target.id, fingerprint: target.displayFingerprint),
                          targetConfiguration.wallpaperType == .video,
                          targetConfiguration.videoDisplayMode == .spanAllDisplays else { continue }

                    if let sourceBookmark,
                       targetConfiguration.videoBookmarkData != sourceBookmark {
                        continue
                    }

                    targetConfiguration.videoDisplayMode = .perDisplay
                    restoreProposedWallpaperSession(
                        for: target,
                        configuration: targetConfiguration,
                        preservingState: true
                    )
                    changed = true
                }
            }

            if !changed {
                playbackCoordinator.updateVideoDisplayMode(mode, for: screen)
            }

        case .spanAllDisplays:
            guard screens.count > 1 else {
                playbackCoordinator.updateVideoDisplayMode(.perDisplay, for: screen)
                return
            }

            sourceConfiguration.videoDisplayMode = .spanAllDisplays
            WallpaperSwitchGroup.$current.withValue(WallpaperSwitchGroup.forManualAction()) {
                for target in screens {
                    let copy = sourceConfiguration.reboundToDisplay(
                        target.id,
                        fingerprint: target.displayFingerprint
                    )

                    restoreProposedWallpaperSession(
                        for: target,
                        configuration: copy,
                        preservingState: target.id == screen.id
                    )
                    Logger.info("Span Video: copied configuration from screen \(screen.id) → \(target.id)", category: .screenManager)
                }
            }
        }
    }

    func updateFitMode(_ fitMode: VideoFitMode, for screen: Screen) {
        guard !isTerminating else { return }
        playbackCoordinator.updateFitMode(fitMode, for: screen)
    }

    func updateSceneFitMode(_ fitMode: VideoFitMode, for screen: Screen) {
        guard !isTerminating else { return }
        playbackCoordinator.updateSceneFitMode(fitMode, for: screen)
    }

    func updateFrameRateLimit(_ frameRateLimit: FrameRateLimit, for screen: Screen) {
        guard !isTerminating else { return }
        playbackCoordinator.updateFrameRateLimit(frameRateLimit, for: screen)
    }

    func applyFrameRateLimit(_ frameRateLimit: FrameRateLimit, to screen: Screen) {
        guard !isTerminating else { return }
        playbackCoordinator.applyFrameRateLimit(frameRateLimit, to: screen)
    }

    func getConfiguration(for screen: Screen) -> ScreenConfiguration? {
        // The store is not observable; this read is what invalidates callers when the configuration commits.
        _ = screen.configurationRevision
        return configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint)
    }

    func displayPlaybackDiffersFromDefaults(for screen: Screen) -> Bool {
        guard let config = getConfiguration(for: screen) else { return false }
        return config.playbackDiffers(from: SettingsManager.shared.loadDisplayDefaults())
    }

    func displaySettingsDifferFromDefaults(for screen: Screen) -> Bool {
        guard var config = getConfiguration(for: screen) else { return false }
        let displayDefaults = SettingsManager.shared.loadDisplayDefaults()
        if config.storedPlaybackDiffers(from: displayDefaults) {
            return true
        }
        if config.playlistRotationMinutes == ScreenConfiguration.defaultPlaylistRotationMinutes {
            config.playlistRotationMinutes = nil
        }
        config.resetStoredPlayback(to: displayDefaults)
        var reset = Self.resettingDisplayControls(config)
        reset.savedHTMLConfig = config.savedHTMLConfig.map { Self.resetHTMLConfig(keepingOriginOf: $0) }
        if case let .html(source, current) = config.activeWallpaper {
            reset.activeWallpaper = .html(source: source, config: Self.resetHTMLConfig(keepingOriginOf: current))
        }
        reset.resetStoredPlayback(to: displayDefaults)
        return reset != config
    }

    func resetPlaybackSettings(for screen: Screen) {
        guard var config = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint) else { return }
        let storedColorSpace = config.videoColorSpace
        config.resetPlayback(to: SettingsManager.shared.loadDisplayDefaults())
        let colorSpace = config.videoColorSpace
        restoreProposedWallpaperSession(
            for: screen,
            configuration: config,
            preservingState: true
        ) { [weak screen] in
            // A reused player keeps its color space unless told; a fresh player was already built with the new one.
            guard colorSpace != storedColorSpace else { return }
            screen?.videoPlayer?.setVideoColorSpace(colorSpace)
        }
        Logger.info("Reset playback defaults for screen \(screen.id)", category: .screenManager)
    }

    /// Resets per-display controls while preserving wallpaper content and source metadata.
    func resetDisplaySettings(for screen: Screen) {
        guard var config = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint) else { return }

        let displayDefaults = SettingsManager.shared.loadDisplayDefaults()
        config.resetStoredPlayback(to: displayDefaults)
        config = Self.resettingDisplayControls(config)
        config.savedHTMLConfig = Self.resetHTMLConfig(keepingOriginOf: config.savedHTMLConfig)
        config.resetSavedHTMLPlayback(to: displayDefaults, createIfMissing: true)
        if case let .html(source, current) = config.activeWallpaper {
            config.activeWallpaper = .html(source: source, config: Self.resetHTMLConfig(keepingOriginOf: current))
            config.resetPlayback(to: displayDefaults)
        }

        restoreProposedWallpaperSession(for: screen, configuration: config)
        restoreOriginalDesktopPicture(for: screen)
        Logger.info("Reset display settings for screen \(screen.id)", category: .screenManager)
    }

    private static func resettingDisplayControls(_ config: ScreenConfiguration) -> ScreenConfiguration {
        var reset = config
        reset.effectConfig = .default
        reset.scheduleSlots = nil
        reset.scheduleFallback = nil
        reset.shufflePlaylist = false
        reset.playlistRotationMinutes = nil
        reset.playlistAutoAdvance = true
        reset.playlistLoops = true
        reset.playlistAlignsToClock = false
        reset.setAsLockScreen = false
        reset.wallpaperMode = .playlist
        return reset
    }

    /// `originKind` is provenance, not a setting: resetting a Workshop page to `.userLocal` drops its forced network isolation.
    private static func resetHTMLConfig(keepingOriginOf config: HTMLConfig?) -> HTMLConfig {
        var reset = HTMLConfig.default
        reset.originKind = config?.originKind ?? reset.originKind
        return reset
    }

    func applyConfigurationToAllDisplays(from source: Screen) {
        guard !isTerminating,
              screens.count > 1,
              let template = configurationStore.get(for: source.id, fingerprint: source.displayFingerprint) else { return }

        WallpaperSwitchGroup.$current.withValue(WallpaperSwitchGroup.forManualAction()) {
            for target in screens where target.id != source.id {
                copyConfiguration(template, from: source, to: target, logPrefix: "Apply to All")
            }
        }
    }

    func applyConfiguration(from source: Screen, to target: Screen) {
        guard !isTerminating,
              target.id != source.id,
              var template = configurationStore.get(for: source.id, fingerprint: source.displayFingerprint) else { return }

        template.videoDisplayMode = .perDisplay
        template.sceneSpanGroupID = nil
        WallpaperSwitchGroup.$current.withValue(WallpaperSwitchGroup.forManualAction()) {
            copyConfiguration(template, from: source, to: target, logPrefix: "Apply to")
        }
    }

    /// Runs inside the caller's switch group.
    private func copyConfiguration(_ template: ScreenConfiguration, from source: Screen, to target: Screen, logPrefix: String) {
        beginExplicitWallpaperSelection(for: target)
        automationCoordinator.resetRotationClock(for: target.id)
        // Shared with `applyScheme`: one rebind implementation, so the two
        // paths cannot drift on which identity fields have to move.
        let copy = template.reboundToDisplay(
            target.id,
            fingerprint: target.displayFingerprint
        )
        restoreProposedWallpaperSession(for: target, configuration: copy) { [weak self] in
            // Copying is an explicit wallpaper pick. Clear the target's
            // old intent only after this replacement has committed.
            self?.persistUserPause(false, for: target)
        }
        Logger.info("\(logPrefix): copied configuration from screen \(source.id) → \(target.id)", category: .screenManager)
    }

    func reloadAllScreens() {
        guard !isTerminating else { return }
        Logger.notice("Reloading all screens", category: .screenManager)

        _ = configurationController.pruneInvalidConfigurations()

        let configurations = configurationStore.loadAll()
        configurations.forEach { primeBookmarkDisplayNames(from: $0) }

        WallpaperSwitchGroup.$current.withValue(WallpaperSwitchGroup.forManualAction()) {
            for screen in screens {
                guard let configuration = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint) else {
                    releaseRuntimeSession(screen)
                    continue
                }

                restoreWallpaperSession(for: screen, configuration: configuration, preservingState: false)
            }
        }

        Logger.notice("All screens reloaded", category: .screenManager)
    }

    /// Only panels that report EDID serial 0 have a key change at all; this runs on every refresh so a display that was unplugged during the upgrade still gets migrated the first time it comes back.
    private func migrateLegacyDisplayIdentities(of newScreens: [Screen]) {
        let mappings: [LegacyFingerprintMapping] = newScreens.compactMap { screen in
            guard let legacy = screen.legacyDisplayFingerprint else { return nil }
            return LegacyFingerprintMapping(legacy: legacy, current: screen.displayFingerprint)
        }

        let migratedNames = Self.migrateLegacyFingerprintKeys(screenNames, mappings: mappings)
        let migratedOverlays = Self.migrateLegacyFingerprintKeys(monitorOverlays, mappings: mappings)
        let migratedWeather = Self.migrateLegacyFingerprintKeys(weatherOverlays, mappings: mappings)
        let namesChanged = migratedNames != screenNames
        let overlaysChanged = migratedOverlays != monitorOverlays
        let weatherChanged = migratedWeather != weatherOverlays
        screenNames = migratedNames
        monitorOverlays = migratedOverlays
        weatherOverlays = migratedWeather

        for screen in newScreens {
            guard let legacy = screen.legacyDisplayFingerprint else { continue }
            configurationStore.migrateFingerprint(from: legacy, to: screen.displayFingerprint, preferring: screen.id)
        }

        if namesChanged {
            SettingsManager.shared.saveScreenNames(screenNames)
        }
        if overlaysChanged {
            SettingsManager.shared.saveMonitorOverlays(monitorOverlays)
        }
        if weatherChanged {
            SettingsManager.shared.saveWeatherOverlays(weatherOverlays)
        }
    }

    /// Two-phase so a legacy key shared by multiple screens is cloned to every mapped current key instead of being consumed by the first screen — existing current-key values always win.
    nonisolated static func migrateLegacyFingerprintKeys<Value>(
        _ dict: [String: Value],
        mappings: [LegacyFingerprintMapping]
    ) -> [String: Value] {
        var result = dict
        var consumedLegacyKeys: Set<String> = []
        for mapping in mappings {
            guard dict[mapping.current] == nil, let value = dict[mapping.legacy] else { continue }
            result[mapping.current] = value
            consumedLegacyKeys.insert(mapping.legacy)
        }
        for legacy in consumedLegacyKeys {
            result.removeValue(forKey: legacy)
        }
        return result
    }

    /// Rename a display. Blank input, or the system's own name, clears the
    /// override rather than storing a redundant copy of it.
    func setCustomName(_ name: String?, for screen: Screen) {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let key = screen.displayFingerprint
        if trimmed.isEmpty || trimmed == screen.systemName {
            screenNames.removeValue(forKey: key)
        } else {
            screenNames[key] = trimmed
        }
        screen.customName = screenNames[key]
        SettingsManager.shared.saveScreenNames(screenNames)
    }
}
