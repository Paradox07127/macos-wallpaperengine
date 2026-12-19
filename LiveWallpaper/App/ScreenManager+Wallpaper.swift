import Combine
import LiveWallpaperCore
import Observation
import SwiftUI

#if !LITE_BUILD
import LiveWallpaperProWPE
#endif

extension ScreenManager {
    func setVideo(url: URL, bookmarkData: Data, packageEntryName: String? = nil, for screen: Screen) {
        guard !isTerminating else { return }
        beginExplicitWallpaperSelection(for: screen)
        automationCoordinator.resetRotationClock(for: screen.id)
        recordBookmarkDisplayName(bookmarkData, name: url.lastPathComponent)
        // A candidate that fails leaves the old wallpaper running, so its manual pause must survive until the pick commits.
        let keptSession = playbackCoordinator.setVideo(
            url: url,
            bookmarkData: bookmarkData,
            packageEntryName: packageEntryName,
            for: screen,
            onCommit: { [weak self] in self?.persistUserPause(false, for: screen) }
        )
        if keptSession {
            persistUserPause(false, for: screen)
            playReusedSession(on: screen)
        }
    }

    @discardableResult
    func setSceneWallpaper(
        descriptor: SceneDescriptor, origin: WPEOrigin?, for screen: Screen,
        completion: WallpaperPreparationCompletion? = nil
    ) -> RuntimePreparationWork? {
        guard !isTerminating, screens.contains(where: { $0 === screen }) else {
            completion?(.cancelled, nil)
            return nil
        }
        beginExplicitWallpaperSelection(for: screen)
        automationCoordinator.resetRotationClock(for: screen.id)
        var configuration = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint) ?? ScreenConfiguration(
            screenID: screen.id,
            wallpaper: .scene(descriptor)
        ).applyingDisplayDefaults(SettingsManager.shared.loadDisplayDefaults())
            .adoptingClearedSceneCustomizations(SettingsManager.shared.clearedSceneCustomizations(for: screen.displayFingerprint))
        if configuration.activeWallpaper == .scene(descriptor),
           configuration.wpeOrigin == origin,
           screen.runtimeSession?.wallpaperType == .scene,
           configuration.sceneSpanGroupID == nil {
            Logger.info("Scene wallpaper already active for screen \(screen.id); keeping existing scene session", category: .screenManager)
            persistUserPause(false, for: screen)
            playReusedSession(on: screen)
            completion?(.ready, nil)
            return nil
        }

        configuration.setSceneWallpaper(descriptor, origin: origin)
        return restoreWallpaperSession(
            for: screen,
            configuration: configuration,
            preservingState: false,
            intent: .proposal,
            beforeCommit: { [weak self] in
                guard let self else { return false }
                saveConfiguration(configuration)
                persistUserPause(false, for: screen)
                return true
            },
            sceneCompletion: completion
        )
    }

    @discardableResult
    func bumpTransition(for screenID: CGDirectDisplayID) -> Int {
        advanceScenePropertyMutationIntent(for: screenID)
        return transitionRegistry.bumpTransition(for: screenID)
    }

    func isCurrentTransition(_ generation: Int, for screenID: CGDirectDisplayID) -> Bool {
        transitionRegistry.isCurrentTransition(generation, for: screenID)
    }

    /// Bump latest-intent even for no-op selects (cancel older prepared candidates).
    @discardableResult
    func beginExplicitWallpaperSelection(for screen: Screen) -> Int {
        Logger.notice("Explicit wallpaper intent on screen \(screen.id)", category: .screenManager)
        wallpaperLoads.clear(for: screen)
        setTransientRuntimeError(nil, for: screen.id)
        #if !LITE_BUILD
        // Retire any older WPE import so a late proposal cannot re-win latest.
        _ = wpeImportTracker.bumpGeneration(for: screen.id)
        #endif
        automationOrchestrator.cancelAutomaticSelection(for: screen.id)
        return bumpTransition(for: screen.id)
    }

    func applyConfiguration(
        _ configuration: ScreenConfiguration,
        to screen: Screen,
        preservingState: Bool = false,
        forceReplacement: Bool = false,
        intent: WallpaperSessionRestoreIntent = .persistedConfiguration,
        beforeCommit: @MainActor @escaping () -> Bool = { true }
    ) {
        guard !isTerminating else { return }
        playbackCoordinator.applyConfiguration(
            configuration,
            to: screen,
            preservingState: preservingState,
            forceReplacement: forceReplacement,
            intent: intent,
            beforeCommit: beforeCommit
        )
    }

    var wallpaperSessionSummaries: [WallpaperSessionSummary] {
        screens.map { wallpaperSummary(for: $0) }
    }

    var wallpaperOverviewStatus: WallpaperOverviewStatus {
        WallpaperStatusAggregator.overview(for: wallpaperSessionSummaries)
    }

    var hasControllableWallpaperSessions: Bool {
        wallpaperSessionSummaries.contains { $0.isConfigured && $0.supportsPlaybackControl }
    }

    func wallpaperSummary(for screen: Screen) -> WallpaperSessionSummary {
        wallpaperSessionSummaryCache.summary(for: screen.id, fallback: effectiveSummary(for: screen))
    }

    private func effectiveSummary(for screen: Screen) -> WallpaperSessionSummary {
        if screen.runtimeSession != nil {
            return screen.wallpaperSessionSummary
        }
        if !wallpapersGloballyEnabled, let type = persistedWallpaperType(for: screen) {
            return WallpaperSessionSummary(
                wallpaperType: type,
                activity: .off,
                supportsPlaybackControl: false,
                subtitle: nil
            )
        }
        return screen.wallpaperSessionSummary
    }

    private func persistedWallpaperType(for screen: Screen) -> WallpaperType? {
        guard let config = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint),
              WallpaperSessionDefinition(configuration: config) != nil else { return nil }
        return config.activeWallpaper.wallpaperType
    }

    func runtimeError(for screen: Screen) -> WallpaperRuntimeError? {
        _ = wallpaperSessionStateVersion
        return transientRuntimeErrors[screen.id] ?? screen.runtimeSession?.runtimeError
    }

    func setTransientRuntimeError(_ error: WallpaperRuntimeError?, for screenID: CGDirectDisplayID, failedProposal: ScreenConfiguration? = nil) {
        failedProposals[screenID] = error == nil ? nil : failedProposal
        let didChange: Bool
        if let error {
            didChange = transientRuntimeErrors[screenID] != error
            transientRuntimeErrors[screenID] = error
        } else {
            didChange = transientRuntimeErrors.removeValue(forKey: screenID) != nil
        }
        guard didChange else { return }

        var next = wallpaperSessionState
        next.version &+= 1
        wallpaperSessionState = next
    }

    func retryRuntimeSession(for screen: Screen) {
        if wallpaperLoads.attempt(for: screen)?.phase == .failed {
            retryWallpaperAttempt(for: screen)
            return
        }
        if let proposal = failedProposals[screen.id] {
            beginExplicitWallpaperSelection(for: screen)
            restoreProposedWallpaperSession(for: screen, configuration: proposal)
            return
        }
        Task { @MainActor [weak self, weak screen] in
            guard let self, let screen, !self.isTerminating else { return }
            // Transactional scene rebuild so a failed reload keeps the last frame.
            if screen.runtimeSession?.wallpaperType == .scene,
               let configuration = configurationStore.get(
                   for: screen.id,
                   fingerprint: screen.displayFingerprint
               ) {
                restoreWallpaperSession(
                    for: screen,
                    configuration: configuration,
                    preservingState: false
                )
                return
            }
            await screen.runtimeSession?.retry()
            guard !isTerminating else { return }
            commitWallpaperSessionState()
        }
    }

    func observeRuntimeErrors(for session: any WallpaperRuntimeSession) {
        let notify: @MainActor () -> Void = { [weak self] in
            self?.commitWallpaperSessionState()
        }
        if let session = session as? VideoWallpaperSession {
            session.onRuntimeErrorChange = notify
        } else if let session = session as? AmbientWallpaperSession {
            session.onRuntimeErrorChange = notify
        }
        #if !LITE_BUILD
        if let session = session as? any SceneWallpaperRuntime {
            session.onRuntimeErrorChange = { [weak self, weak session] in
                notify()
                guard let self, let session else { return }
                captureActiveSceneFailure(session)
            }
            // A static scene reports idle after load: re-fold the App Nap
            // assertion on the renderer's own transitions, not only on policy events.
            session.onRuntimeActivityChange = { [weak self] in
                self?.refreshAppNapAssertion()
            }
        }
        #endif
    }

    func wallpaperDisplayName(for screen: Screen) -> String? {
        guard let configuration = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint),
              let definition = WallpaperSessionDefinition(configuration: configuration) else { return nil }

        return definition.displayName(using: { bookmarkDisplayName(for: $0) })
    }

    /// Author-supplied Workshop title for this screen's scene, sanitized for a log line or a bug report. Separate from wallpaperDisplayName, whose scene case only ever yields "Scene <id>".
    func wallpaperOriginTitle(for screen: Screen) -> String? {
        guard let configuration = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint),
              let title = configuration.wpeOrigin?.title, !title.isEmpty else { return nil }
        let sanitized = LogPrivacyRedactor.sanitizedTitle(title)
        return sanitized.isEmpty ? nil : sanitized
    }

    func bookmarkDisplayName(for bookmarkData: Data) -> String? {
        bookmarkDisplayNameCache.name(for: bookmarkData)
    }

    func currentVideoDisplayName(for screen: Screen) -> String? {
        guard let config = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint) else { return nil }
        let cursor = config.playlistCursorIndex ?? 0
        let combined = [config.savedVideoBookmarkData].compactMap(\.self) + (config.playlistBookmarks ?? [])
        guard combined.indices.contains(cursor) else {
            return config.savedVideoBookmarkData.flatMap { bookmarkDisplayName(for: $0) }
        }
        return bookmarkDisplayName(for: combined[cursor])
    }

    func recordBookmarkDisplayName(_ bookmarkData: Data, name: String?) {
        bookmarkDisplayNameCache.record(bookmarkData, name: name)
    }

    func primeBookmarkDisplayNames(from configuration: ScreenConfiguration) {
        configurationController.primeDisplayNames(from: configuration)
    }

    func commitWallpaperSessionState(includePollingRefresh: Bool = false) {
        var next = wallpaperSessionState
        next.summaryCache = WallpaperSessionSummaryCache(
            entries: screens.map { ($0.id, effectiveSummary(for: $0)) }
        )
        next.isAnyPlaying = screens.contains { $0.playbackController?.isPlaying ?? false }

        let derivedChanged = next.summaryCache != wallpaperSessionState.summaryCache
            || next.isAnyPlaying != wallpaperSessionState.isAnyPlaying
        if derivedChanged {
            next.version &+= 1
            wallpaperSessionState = next
            if playbackStateSubject.value != next.isAnyPlaying {
                playbackStateSubject.send(next.isAnyPlaying)
            }
        }

        if includePollingRefresh {
            updateFullScreenFallbackPolling()
        }
    }

    func notifyWallpaperSessionChanged() {
        commitWallpaperSessionState(includePollingRefresh: true)
        syncSystemWallpaperSelection()
        if effectsCoordinatorWasInitialized {
            effectsCoordinator.reconcileEnvironmentOverlays()
        }
    }

    func syncSystemWallpaperSelection() {
        if let onWallpaperSelectionChange {
            for screen in screens where screen.runtimeSession != nil {
                guard let configuration = getConfiguration(for: screen) else { continue }
                onWallpaperSelectionChange(configuration, Self.systemWallpaperTitle(
                    for: configuration, libraryBookmarks: BookmarkStore.shared.bookmarks,
                    bookmarkName: { bookmarkDisplayName(for: $0) }
                ))
            }
        }
    }

    static func systemWallpaperTitle(for configuration: ScreenConfiguration,
                                     libraryBookmarks: [WallpaperBookmark], bookmarkName: (Data) -> String?) -> String {
        let content = configuration.activeWallpaper
        if let title = configuration.wpeOrigin?.title, !title.isEmpty {
            return title
        }
        if let label = libraryBookmarks.first(where: { $0.content == content })?.label, !label.isEmpty {
            return label
        }
        if case let .video(bookmarkData, _) = content, let name = bookmarkName(bookmarkData) {
            return (name as NSString).deletingPathExtension
        }
        return BookmarkStore.defaultLabel(for: content)
    }

    /// Intent alone is the wrong test: during a safety suspend intent stays true while playback is stopped, so an intent-only toggle would run pause(), clearing intent and leaving the wallpaper dead after the suspend lifts.
    static func shouldPauseOnToggle(_ playback: any WallpaperPlaybackControllable) -> Bool {
        playback.userIntendsToPlay && playback.isPlaying
    }

    static func globalToggleWantsPause(_ controllers: [any WallpaperPlaybackControllable]) -> Bool {
        controllers.contains(where: shouldPauseOnToggle)
    }

    @discardableResult
    func togglePlayback() -> Bool {
        let restoring = screens.filter { $0.playbackController == nil && configurationStore.get(for: $0.id) != nil }
        guard hasControllableWallpaperSessions || !restoring.isEmpty else { return false }

        let controllers = screens.compactMap(\.playbackController)
        let wantsPause = controllers.isEmpty
            ? restoring.contains { !isUserPaused($0.id, fingerprint: $0.displayFingerprint) }
            : Self.globalToggleWantsPause(controllers)

        Logger.notice("Toggling global playback: \(wantsPause ? "pausing" : "playing") all videos", category: .videoPlayer)

        for screen in screens {
            guard let playback = screen.playbackController else { continue }
            if wantsPause {
                // Skip the ones policy is already holding down: pausing them would clear an intent nothing restores, so they would stay dead after the suspend lifted.
                if Self.shouldPauseOnToggle(playback) {
                    playback.pause()
                    persistUserPause(true, for: screen)
                }
            } else {
                playback.play()
                persistUserPause(false, for: screen)
            }
        }
        for screen in restoring {
            persistUserPause(wantsPause, for: screen)
        }

        commitWallpaperSessionState()
        return true
    }

    @discardableResult
    func togglePlayback(for screen: Screen) -> Bool {
        guard let playback = screen.playbackController else {
            guard configurationStore.get(for: screen.id) != nil else { return false }
            persistUserPause(!isUserPaused(screen.id, fingerprint: screen.displayFingerprint), for: screen)
            return true
        }
        // Per-screen buttons draw intent, so a policy-suspended screen shows Pause and must really pause; unlike `shouldPauseOnToggle` on purpose.
        Logger.notice("User \(playback.userIntendsToPlay ? "paused" : "resumed") screen \(screen.id)", category: .videoPlayer)
        if playback.userIntendsToPlay {
            playback.pause()
            persistUserPause(true, for: screen)
        } else {
            playback.play()
            persistUserPause(false, for: screen)
        }
        commitWallpaperSessionState()
        refreshAppNapAssertion()
        return true
    }

    /// Explicit intent for automation clients; retries do not reverse playback.
    func setPlayback(playing: Bool, for screen: Screen) {
        guard !isTerminating, screens.contains(where: { $0 === screen }),
              let playback = screen.playbackController else { return }
        if playback.userIntendsToPlay != playing {
            Logger.notice("Automation client \(playing ? "resumed" : "paused") screen \(screen.id)", category: .videoPlayer)
            if playing { playback.play() } else { playback.pause() }
        }
        persistUserPause(!playing, for: screen)
        commitWallpaperSessionState()
        refreshAppNapAssertion()
    }

    func persistUserPause(_ paused: Bool, for screen: Screen) {
        // A display with no saved wallpaper has no session to restore paused. The fingerprint lookup is avoided because it can stamp the row and advance its revision.
        if paused, configurationStore.get(for: screen.id) == nil { return }
        let key = Self.userPauseKey(screenID: screen.id, fingerprint: screen.displayFingerprint)
        var settings = globalSettings.loadGlobalSettings()
        guard settings.pausedDisplayKeys.contains(key) != paused else { return }
        if paused {
            settings.pausedDisplayKeys.append(key)
        } else {
            settings.pausedDisplayKeys.removeAll { $0 == key }
        }
        globalSettings.saveGlobalSettings(settings)
    }

    /// Re-picking the active wallpaper keeps its session, which would otherwise stay paused until its next rebuild.
    private func playReusedSession(on screen: Screen) {
        guard let playback = screen.playbackController, !playback.userIntendsToPlay else { return }
        playback.play()
        commitWallpaperSessionState()
        refreshAppNapAssertion()
    }

    func setWallpapersEnabled(_ enabled: Bool) {
        guard !isTerminating else { return }
        wallpapersGloballyEnabled = enabled
        UserDefaults.appScoped().set(enabled, forKey: Self.globallyEnabledDefaultsKey)
        Logger.notice("\(enabled ? "Enabling" : "Disabling") all wallpaper rendering (master gate)", category: .screenManager)

        applyGlobalRenderGate()
        if !enabled {
            for screen in screens {
                restoreOriginalDesktopPicture(for: screen)
            }
        }
        commitWallpaperSessionState()
    }

    func applyGlobalRenderGate() {
        guard !isTerminating else { return }
        for screen in screens {
            if wallpapersGloballyEnabled {
                if screen.runtimeSession == nil {
                    loadConfigurationForScreen(screen)
                } else {
                    // Idempotent re-enable: just show the live window.
                    screen.runtimeSession?.show()
                }
            } else if screen.runtimeSession != nil {
                releaseRuntimeSession(screen)
            }
        }

        if wallpapersGloballyEnabled {
            refreshPerformancePolicyForAllScreens()
        }
        automationOrchestrator.refreshMonitoringIfActive()
        // Both directions: particles outlive the wallpaper session, so the gate going
        // off is the only thing that takes them down.
        if effectsCoordinatorWasInitialized {
            effectsCoordinator.globalRenderGateDidChange()
        }
        // Both directions: the reconcile reads the gate itself and tears the
        // panels down when it is off.
        reconcileMonitorOverlays()
    }

    // MARK: - On-lock Desktop Picture Capture

    func updateSetAsDesktopPicture(_ enabled: Bool, for screen: Screen) {
        guard !isTerminating,
              var config = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint),
              config.setAsLockScreen != enabled else { return }
        config.setAsLockScreen = enabled
        saveConfiguration(config)
        if enabled {
            captureDesktopSnapshotsForLockIfNeeded()
        } else {
            restoreOriginalDesktopPicture(for: screen)
        }
    }

    func restoreOriginalDesktopPicture(for screen: Screen) {
        guard let nsScreen = displayRegistry.findNSScreen(for: screen.id) else { return }
        DesktopPictureRestorer().restoreOriginal(for: nsScreen)
    }

    /// What the capture actually did, awaited rather than guessed: the caller
    /// shows a confirmation and needs it to be true.
    @discardableResult
    func extractLockScreenFrame(for screen: Screen) async -> DesktopPictureFrameExtractor.Outcome {
        guard !isTerminating, let player = screen.videoPlayer?.player else { return .noFrameAvailable }

        let outcome = await DesktopPictureFrameExtractor.applyCurrentFrame(
            from: player,
            screenID: screen.id,
            nsScreen: displayRegistry.findNSScreen(for: screen.id)
        )
        if outcome != .captured {
            Logger.error(
                "Lock-screen capture failed for screen \(screen.id): \(outcome)",
                category: .screenManager
            )
        }
        return outcome
    }

    // MARK: - Wallpaper Type Switching

    func switchToVideoWallpaper(for screen: Screen) {
        guard !isTerminating else { return }
        beginExplicitWallpaperSelection(for: screen)
        automationCoordinator.resetRotationClock(for: screen.id)
        guard var config = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint) else { return }
        let previousWallpaper = config.activeWallpaper
        guard config.activateSavedVideoWallpaper() else { return }

        if previousWallpaper == config.activeWallpaper,
           screen.runtimeSession?.wallpaperType == .video {
            Logger.info("Video wallpaper already active for screen \(screen.id); keeping existing player session", category: .screenManager)
            persistUserPause(false, for: screen)
            playReusedSession(on: screen)
            return
        }

        restoreProposedWallpaperSession(for: screen, configuration: config) { [weak self] in
            self?.persistUserPause(false, for: screen)
        }
    }

    func switchToHTMLWallpaper(for screen: Screen) {
        guard !isTerminating else { return }
        beginExplicitWallpaperSelection(for: screen)
        automationCoordinator.resetRotationClock(for: screen.id)
        guard var config = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint) else { return }
        let previousWallpaper = config.activeWallpaper
        guard config.activateSavedHTMLWallpaper() else { return }

        if previousWallpaper == config.activeWallpaper,
           screen.runtimeSession?.wallpaperType == .html {
            Logger.info("HTML wallpaper already active for screen \(screen.id); keeping existing WKWebView session", category: .screenManager)
            persistUserPause(false, for: screen)
            playReusedSession(on: screen)
            return
        }

        restoreProposedWallpaperSession(for: screen, configuration: config) { [weak self] in
            self?.persistUserPause(false, for: screen)
        }
    }

    // MARK: - HTML Wallpaper (delegates to HTMLWallpaperCoordinator)

    func setHTMLWallpaper(
        source: HTMLSource,
        config: HTMLConfig = .default,
        forceReload: Bool = false,
        bookmarkID: UUID? = nil,
        wpeOrigin: WPEOrigin? = nil,
        for screen: Screen
    ) {
        guard !isTerminating else { return }
        beginExplicitWallpaperSelection(for: screen)
        automationCoordinator.resetRotationClock(for: screen.id)
        let keptSession = htmlCoordinator.setWallpaper(
            source: source,
            config: config,
            forceReload: forceReload,
            bookmarkID: bookmarkID,
            wpeOrigin: wpeOrigin,
            for: screen,
            onCommit: { [weak self] in self?.persistUserPause(false, for: screen) }
        )
        if keptSession {
            persistUserPause(false, for: screen)
            playReusedSession(on: screen)
        }
    }

    /// A policy rebuild, not a pick: manual pause, the rotation clock and pending imports or automatic picks are left alone.
    func reloadHTMLWallpapers(servedFrom origin: TrustedHTMLOrigin) {
        for screen in screens {
            guard let configuration = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint),
                  case let .html(source, config) = configuration.activeWallpaper,
                  case let .url(url) = source,
                  TrustedHTMLOrigin(url: url) == origin else { continue }
            // A replacement that fails to load keeps the live page, so scripts that just lost trust stop here.
            if config.allowJavaScript,
               screen.runtimeSession?.wallpaperType == .html,
               case .untrustedRemote = HTMLTrust.evaluate(source: source, trustedOrigins: TrustedHostStore.shared.originSet) {
                releaseRuntimeSession(screen)
            }
            // A pick of other content still preparing here is left to commit: its commit re-checks trust, and a rebuild would cancel it.
            // Checked after the teardown, which has already cancelled any preparation on this display.
            if let preparing = transitionRegistry.runtimePreparation(for: screen.id) {
                let preparesOrigin = if case let .html(.url(preparingURL), _) = preparing.proposedConfiguration?.activeWallpaper {
                    TrustedHTMLOrigin(url: preparingURL) == origin
                } else {
                    false
                }
                if !preparesOrigin { continue }
            }
            restoreWallpaperSession(for: screen, configuration: configuration, preservingState: false)
        }
    }

    func setHTMLWallpaperPreservingConfig(source: HTMLSource, for screen: Screen) {
        guard !isTerminating else { return }
        beginExplicitWallpaperSelection(for: screen)
        automationCoordinator.resetRotationClock(for: screen.id)
        let keptSession = htmlCoordinator.setWallpaperPreservingConfig(
            source: source,
            for: screen,
            onCommit: { [weak self] in self?.persistUserPause(false, for: screen) }
        )
        if keptSession {
            persistUserPause(false, for: screen)
            playReusedSession(on: screen)
        }
    }

    func updateHTMLConfig(_ config: HTMLConfig, for screen: Screen) {
        guard !isTerminating else { return }
        htmlCoordinator.updateConfig(config, for: screen)
    }
}
