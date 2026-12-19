import Combine
import LiveWallpaperCore
import Observation
import SwiftUI

extension ScreenManager {
    #if !LITE_BUILD
    typealias WPEProjectApplyOutcome = WPEImportCoordinator.ApplyOutcome

    @discardableResult
    func importWallpaperEngineProject(at folderURL: URL, for screen: Screen) async -> WPEProjectApplyOutcome {
        await importWallpaperEngineProject(at: folderURL, for: screen, preservingUserPause: false)
    }

    @discardableResult
    func importWallpaperEngineProject(at folderURL: URL, for screen: Screen, preservingUserPause: Bool) async -> WPEProjectApplyOutcome {
        guard !isTerminating else {
            return .rejected(reason: "Application terminating")
        }
        beginExplicitWallpaperSelection(for: screen)
        let id = wallpaperLoads.begin(for: screen, title: folderURL.lastPathComponent, sourceURL: folderURL)
        let outcome = await wpeImportCoordinator.importProject(at: folderURL, for: screen) { [weak self] in
            if !preservingUserPause { self?.persistUserPause(false, for: screen) }
        }
        if wallpaperLoads.attempt(for: screen)?.id == id, wallpaperLoads.attempt(for: screen)?.phase == .importing {
            if case let .rejected(reason) = outcome {
                failWallpaperAttempt(id, for: screen, cause: WallpaperFailureCause(code: "import.rejected", reason: reason, canRetry: false), stage: .importing)
            } else { wallpaperLoads.clear(for: screen, matching: id) }
        }
        return outcome
    }

    @discardableResult
    func activateWPEHistoryEntry(_ entry: WPEHistoryEntry, for screen: Screen) async -> WallpaperFailureSnapshot? {
        await activateWPEHistoryEntry(entry, for: screen, preservingUserPause: false)
    }

    @discardableResult
    func activateWPEHistoryEntry(_ entry: WPEHistoryEntry, for screen: Screen, preservingUserPause: Bool) async -> WallpaperFailureSnapshot? {
        guard !isTerminating else { return nil }
        beginExplicitWallpaperSelection(for: screen)
        let id = wallpaperLoads.begin(for: screen, title: entry.origin.title, origin: entry.origin)
        await wpeImportCoordinator.activateHistoryEntry(entry, for: screen) { [weak self] in
            if !preservingUserPause { self?.persistUserPause(false, for: screen) }
        }
        if wallpaperLoads.attempt(for: screen)?.id == id, wallpaperLoads.attempt(for: screen)?.phase == .importing {
            if let error = wpeImportTracker.error(for: screen.id) {
                let code = if case .fileAccessDenied = error { "runtime.fileAccessDenied" } else { "import.source" }
                failWallpaperAttempt(id, for: screen, cause: WallpaperFailureCause(code: code, reason: error.localizedDescription, canRetry: false), stage: .importing)
            } else { wallpaperLoads.clear(for: screen, matching: id) }
        }
        let attempt = wallpaperLoads.attempt(for: screen)
        return attempt?.id == id ? attempt?.failure : nil
    }

    /// Installed-page CAS delete: only an exact persisted identity match may
    /// disturb live sessions or scrub configuration references.
    @discardableResult
    func removeWPEImport(
        workshopID: String,
        matchingImportedAt importedAt: Date,
        recordingDeleteTombstone: Bool = true
    ) -> Bool {
        let removed = globalSettings.loadGlobalSettings().recentWPEImports.first {
            $0.origin.workshopID == workshopID && $0.importedAt == importedAt
        }?.origin
        guard !isTerminating,
              let removed,
              globalSettings.removeWPEImport(
                  workshopID: workshopID,
                  matchingImportedAt: importedAt,
                  recordingDeleteTombstone: recordingDeleteTombstone
              ) else { return false }
        Logger.notice("Removed library item (workshop \(workshopID))", category: .screenManager)
        // A local copy keeps its manifest's Workshop id, so the id alone would also match the Steam item it was copied from.
        let matchesRemoved = { (origin: WPEOrigin) in SettingsManager.isSameWPEItem(origin, removed) }
        clearActiveWPEWallpaper(
            matchingOrigin: matchesRemoved,
            matchingScene: { $0.cacheRelativePath == removed.cacheRelativePath }
        )
        for var config in configurationStore.loadAll() where config.wpeOrigin.map(matchesRemoved) == true {
            config.wpeOrigin = nil
            saveConfiguration(config)
        }
        return true
    }

    private func clearActiveWPEWallpaper(
        matchingOrigin: (WPEOrigin) -> Bool,
        matchingScene: (SceneDescriptor) -> Bool
    ) {
        // If a screen is currently rendering the scene being deleted, switch it away FIRST — otherwise its live renderer keeps reading the cache files that the delete is about to move to the Trash.
        WallpaperSwitchGroup.$current.withValue(WallpaperSwitchGroup.forManualAction()) {
            for screen in screens {
                if let origin = wallpaperLoads.attempt(for: screen)?.origin, matchingOrigin(origin) {
                    beginExplicitWallpaperSelection(for: screen)
                }
                guard let config = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint) else { continue }
                let matchesScene: Bool = if case let .scene(descriptor) = config.activeWallpaper {
                    matchingScene(descriptor)
                } else {
                    false
                }
                guard matchesScene || config.wpeOrigin.map(matchingOrigin) == true else { continue }
                clearWallpaperOfType(config.activeWallpaper.wallpaperType, for: screen) { entry in
                    if entry.origin.map(matchingOrigin) == true { return true }
                    guard case let .scene(descriptor) = entry.content else { return false }
                    return matchingScene(descriptor)
                }
            }
        }
    }
    #endif

    func updateEffectConfig(_ effectConfig: VideoEffectConfig, for screen: Screen) {
        guard !isTerminating else { return }
        effectsCoordinator.updateEffectConfig(effectConfig, for: screen)
    }

    func updateParticleEffect(_ effect: ParticleEffect, for screen: Screen) {
        guard !isTerminating else { return }
        effectsCoordinator.updateParticleEffect(effect, for: screen)
    }

    func updateParticleDensity(_ density: Double, for screen: Screen) {
        guard !isTerminating else { return }
        effectsCoordinator.updateParticleDensity(density, for: screen)
    }

    func setWeatherReactive(_ enabled: Bool, for screen: Screen) {
        guard !isTerminating else { return }
        effectsCoordinator.setWeatherReactive(enabled, for: screen)
    }

    func setWeatherWind(_ enabled: Bool, for screen: Screen) {
        guard !isTerminating else { return }
        effectsCoordinator.setWeatherWind(enabled, for: screen)
    }

    func setWeatherIntensity(_ enabled: Bool, for screen: Screen) {
        guard !isTerminating else { return }
        effectsCoordinator.setWeatherIntensity(enabled, for: screen)
    }

    func startWeatherMonitoring() {
        guard !isTerminating else { return }
        effectsCoordinator.startWeatherMonitoring()
    }

    @discardableResult
    func updateWallpaperAutomation(
        queue: [WallpaperQueueEntry], slots: [ScheduleSlot], fallback: WallpaperQueueEntry? = nil, mode: WallpaperMode,
        rotationMinutes: Int?, autoAdvance: Bool, loops: Bool, alignsToClock: Bool = false,
        shuffle: Bool, libraryShuffleRotationMinutes: Int? = nil, libraryShuffleExcludedIDs: [String]? = nil,
        previewedEntryID: WallpaperQueueEntry.ID? = nil, for screen: Screen
    ) -> Bool {
        guard !isTerminating else { return false }
        return automationOrchestrator.updateAutomation(
            queue: queue, slots: slots, fallback: fallback, mode: mode, rotationMinutes: rotationMinutes,
            autoAdvance: autoAdvance, loops: loops, alignsToClock: alignsToClock,
            shuffle: shuffle, libraryShuffleRotationMinutes: libraryShuffleRotationMinutes,
            libraryShuffleExcludedIDs: libraryShuffleExcludedIDs, previewedEntryID: previewedEntryID, for: screen
        )
    }

    func replaceWallpaperQueue(_ entries: [WallpaperQueueEntry], for screen: Screen) {
        guard !isTerminating else { return }
        automationOrchestrator.replaceWallpaperQueue(entries, for: screen)
    }

    func previewWallpaperQueueEntry(_ entry: WallpaperQueueEntry, for screen: Screen) {
        guard !isTerminating else { return }
        beginExplicitWallpaperSelection(for: screen)
        automationOrchestrator.previewEntry(entry, for: screen)
    }

    func advancePlaylist(for screen: Screen) {
        guard !isTerminating else { return }
        automationOrchestrator.advancePlaylist(for: screen)
    }

    func resetRotationClock(for screen: Screen) {
        automationCoordinator.resetRotationClock(for: screen.id)
    }

    func clearAutomationFailure(_ entryID: String, for screen: Screen) {
        guard !isTerminating, var config = getConfiguration(for: screen) else { return }
        config.automationFailures[entryID] = nil
        saveConfiguration(config)
    }

    /// Awaits the actual first-frame/commit result; no polling timer or detached retry loop.
    func prepareAutomationWallpaper(
        _ configuration: ScreenConfiguration, for screen: Screen, source: AutomaticSwitchMark.Source?,
        isStillIntended: @MainActor @escaping () -> Bool
    ) async -> WallpaperPreparationResult {
        guard !isTerminating, !isUserAbsent, wallpapersGloballyEnabled,
              screens.contains(where: { $0 === screen }) else { return .cancelled }
        wallpaperLoads.clear(for: screen)
        let commit: @MainActor (_ saves: Bool) -> Bool = { [weak self, weak screen] saves in
            guard let self, let screen, !isTerminating, !isUserAbsent, isStillIntended() else { return false }
            // Marked before the save: the automation panel reads the serial when the configuration revision changes.
            if let source {
                noteAutomaticSwitch(on: screen, source: source)
            }
            if saves {
                saveConfiguration(configuration)
            }
            return true
        }
        return await withCheckedContinuation { continuation in
            if case let .video(bookmark, _) = configuration.activeWallpaper {
                guard case let .success(resolved) = SecurityScopedBookmarkResolver.shared.resolve(bookmark, target: .transient) else {
                    continuation.resume(returning: .failed)
                    return
                }
                var effective = configuration
                if resolved.didRefresh { effective = effective.withUpdatedActiveBookmark(resolved.bookmarkData) }
                // setupVideoPlayback saves `effective` itself once the commit passes, so this commit must not save too.
                playbackCoordinator.setupVideoPlayback(
                    url: resolved.url, screen: screen, proposedConfiguration: effective, beforeCommit: { commit(false) },
                    completion: { continuation.resume(returning: $0) }
                )
            } else {
                restoreWallpaperSession(
                    for: screen, configuration: configuration, preservingState: false, intent: .proposal,
                    inspectPreparation: false,
                    beforeCommit: { commit(true) }, sceneCompletion: { result, _ in continuation.resume(returning: result) }
                )
            }
        }
    }

    func advanceLibraryShuffle(for screen: Screen) {
        guard !isTerminating else { return }
        automationOrchestrator.advanceLibraryShuffle(for: screen)
    }

    func regressLibraryShuffle(for screen: Screen) {
        guard !isTerminating else { return }
        automationOrchestrator.regressLibraryShuffle(for: screen)
    }

    func reshuffleLibrary(for screen: Screen) {
        guard !isTerminating else { return }
        automationOrchestrator.reshuffleLibrary(for: screen)
    }

    func libraryShuffleDeck(for screen: Screen) -> LibraryShuffleDeck {
        automationOrchestrator.shuffleDecks[screen.id]
    }

    func regressPlaylist(for screen: Screen) {
        guard !isTerminating else { return }
        automationOrchestrator.regressPlaylist(for: screen)
    }

    func resumeSchedule(for screen: Screen) {
        guard !isTerminating else { return }
        beginExplicitWallpaperSelection(for: screen)
        automationOrchestrator.checkAndApplySchedule(for: screen, force: true)
    }
}

@MainActor
extension UndoRestoring {
    @discardableResult
    func appendToWallpaperQueue(_ entries: [WallpaperQueueEntry], for screen: Screen) -> Bool {
        guard let configuration = getConfiguration(for: screen) else { return false }
        var queue = configuration.effectiveWallpaperQueue
        let count = queue.count
        for entry in entries where !queue.contains(where: { SchedulePolicy.isSameContent($0.content, entry.content) }) {
            queue.append(entry)
        }
        guard queue.count > count else { return false }
        return updateWallpaperAutomation(
            queue: queue, slots: configuration.scheduleSlots ?? [], fallback: configuration.scheduleFallback,
            mode: configuration.wallpaperMode, rotationMinutes: configuration.playlistRotationMinutes,
            autoAdvance: configuration.playlistAutoAdvance, loops: configuration.playlistLoops,
            alignsToClock: configuration.playlistAlignsToClock, shuffle: configuration.shufflePlaylist,
            libraryShuffleRotationMinutes: configuration.libraryShuffleRotationMinutes,
            libraryShuffleExcludedIDs: configuration.libraryShuffleExcludedIDs, previewedEntryID: nil, for: screen
        )
    }
}
