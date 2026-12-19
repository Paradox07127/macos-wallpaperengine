import AVFoundation
import Foundation
import LiveWallpaperCore

@MainActor
extension PlaybackCoordinator {
    // MARK: - Video session lifecycle

    /// Returns true when the screen's existing player was kept; its play state is left untouched.
    /// `onCommit` runs only when a new video's configuration is committed, never for a kept player.
    @discardableResult
    func setVideo(
        url: URL,
        bookmarkData: Data,
        packageEntryName: String? = nil,
        for screen: Screen,
        onCommit: @MainActor @escaping () -> Void = {}
    ) -> Bool {
        guard isRuntimeInstallationAllowed() else { return false }
        Logger.notice("Setting video for screen \(screen.id): \(LogPrivacyRedactor.sanitizedTitle(url.lastPathComponent))", category: .screenManager)

        let existing = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint)
        // In-flight config writes are newer intent; candidate fails closed at commit.
        let expectedConfigurationRevision = configurationStore.revision(for: screen.id)
        // Identity is (URL, package entry) — same pkg path can host distinct media.
        let isSameURL = bookmarkResolves(to: url, bookmark: existing?.videoBookmarkData)
            && existing?.activeWallpaper.packageVideoEntryName == packageEntryName

        let previousContent = existing?.activeWallpaper
        var configuration: ScreenConfiguration
        if var prior = existing {
            prior.replacePrimaryVideo(bookmarkData: bookmarkData, packageEntryName: packageEntryName)
            configuration = prior
        } else {
            configuration = ScreenConfiguration(screenID: screen.id, videoBookmarkData: bookmarkData)
            // Preserve package entry on active+saved so type-swap restore doesn't downgrade.
            configuration.activeWallpaper = .video(bookmarkData: bookmarkData, packageEntryName: packageEntryName)
            configuration.savedVideoPackageEntryName = packageEntryName
            configuration.resetPlayback(to: SettingsManager.shared.loadDisplayDefaults())
            configuration = configuration.adoptingClearedSceneCustomizations(
                SettingsManager.shared.clearedSceneCustomizations(for: screen.displayFingerprint)
            )
        }
        originReconciler.reconcile(
            &configuration,
            event: .userReplacedActiveWallpaper(previous: previousContent)
        )

        if isSameURL, screen.videoPlayer != nil, isGloballyEnabled() {
            applyConfiguration(
                configuration,
                to: screen,
                preservingState: true,
                intent: .proposal,
                beforeCommit: { [weak self] in
                    guard let self else { return false }
                    self.save(configuration)
                    return true
                }
            )
            reportRuntimeError(screen.id, nil)
            return true
        }

        let screenID = screen.id
        let generation = transition.bumpTransition(for: screenID)
        let videoLoader = playableVideoLoader
        reportRuntimeError(screenID, nil)
        let transition = transition
        let work = RuntimePreparationWork()
        let task = Task { [weak work] in
            defer {
                if let work {
                    transition.clearRuntimePreparationIfMatch(work, for: screenID)
                }
            }
            do {
                try Task.checkCancellation()
                if let packageEntryName {
                    try await WallpaperVideoPlayer.validatePackagedVideo(
                        packageURL: url,
                        entryName: packageEntryName
                    )
                } else {
                    try await videoLoader.validatePlayableVideo(at: url)
                }
                try Task.checkCancellation()
                await MainActor.run { [weak self] in
                    guard let self,
                          self.isRuntimeInstallationAllowed(),
                          self.transition.isCurrentTransition(generation, for: screenID),
                          self.configurationStore.revision(for: screenID)
                              == expectedConfigurationRevision,
                          let liveScreen = self.screensProvider().first(where: { $0.id == screenID }) else { return }
                    self.reportRuntimeError(screenID, nil)
                    let commitConfiguration: @MainActor () -> Bool = {
                        self.save(configuration)
                        guard self.validateSavedVideoConfiguration(screenID) else {
                            Logger.error("Failed to save video configuration for screen \(screenID)", category: .screenManager)
                            if let existing {
                                self.save(existing)
                            } else {
                                self.removeConfiguration(for: screenID)
                            }
                            return false
                        }
                        onCommit()
                        return true
                    }
                    // A disabled renderer still accepts the user's saved selection, but must not allocate a player or first-frame candidate.
                    guard isGloballyEnabled() else {
                        guard commitConfiguration() else { return }
                        releaseRuntimeSession(liveScreen)
                        notifyWallpaperSessionChanged()
                        return
                    }
                    self.beginPreparedVideoSession(
                        url: url,
                        screen: liveScreen,
                        configuration: configuration,
                        transitionGeneration: generation,
                        expectedConfigurationRevision: expectedConfigurationRevision,
                        beforeCommit: commitConfiguration
                    )
                }
            } catch is CancellationError {
                // Superseded before validate returned — not an error.
                return
            } catch {
                let runtimeError = WallpaperVideoPlayer.makeRuntimeError(from: error, url: url)
                let message = error.localizedDescription
                await MainActor.run { [weak self] in
                    guard let self,
                          self.isRuntimeInstallationAllowed(),
                          self.transition.isCurrentTransition(generation, for: screenID),
                          self.configurationStore.revision(for: screenID)
                              == expectedConfigurationRevision else { return }
                    reportPreparationFailure(screenID, runtimeError, configuration)
                    WallpaperPreparationFailure.announce(runtimeError.userMessage, on: screenID, generation: generation)
                    Logger.error("Failed to setup video: \(message)", category: .screenManager)
                }
            }
        }
        work.task = task
        transition.setRuntimePreparation(work, for: screenID)
        return false
    }

    func applyConfiguration(
        _ configuration: ScreenConfiguration,
        to screen: Screen,
        preservingState: Bool = false,
        forceReplacement: Bool = false,
        intent: WallpaperSessionRestoreIntent = .persistedConfiguration,
        beforeCommit: @MainActor @escaping () -> Bool = { true },
        bookmarkVolumeIsUnavailable: (Data) -> Bool = SettingsManager.isBookmarkVolumeUnavailable
    ) {
        guard isRuntimeInstallationAllowed() else { return }
        let expectedConfigurationRevision = configurationStore.revision(for: screen.id)
        guard let bookmarkData = configuration.videoBookmarkData else {
            Logger.error("Failed to apply configuration: No saved video bookmark is available for this screen. [domain=ScreenManager code=400]", category: .screenManager)
            reportPreparationFailure(screen.id, .wallpaperPreparationFailed(
                type: configuration.wallpaperType, timedOut: false
            ), configuration)
            return
        }

        let resolved: SecurityScopedBookmarkResolver.Resolved
        switch bookmarkResolver.resolve(bookmarkData, target: .transient) {
        case let .success(value):
            resolved = value
        case let .failure(failure):
            Logger.error(
                "Failed to apply configuration: \(failure.localizedDescription)",
                category: .screenManager
            )
            if intent == .persistedConfiguration {
                if bookmarkVolumeIsUnavailable(bookmarkData) {
                    // The volume-mount reload can only restore a row that still exists.
                    Logger.warning(
                        "Keeping persisted bookmark for screen \(screen.id): its volume is not mounted",
                        category: .screenManager
                    )
                } else {
                    Logger.warning(
                        "Clearing unresolvable persisted bookmark for screen \(screen.id); user must re-pick the source.",
                        category: .screenManager
                    )
                    removeConfiguration(for: screen.id)
                }
                releaseRuntimeSession(screen)
                // After the release, not before: releaseRuntimeSession calls setTransientRuntimeError(nil), so a report made above it is wiped before anything can render it.
                switch failure {
                case .missing:
                    reportRuntimeError(screen.id, .wallpaperPreparationFailed(
                        type: configuration.wallpaperType, timedOut: false
                    ))
                case .resolutionFailed:
                    reportRuntimeError(screen.id, .sandboxRevoked)
                }
                notifyWallpaperSessionChanged()
            }
            return
        }

        let url = resolved.url
        let effectiveConfiguration: ScreenConfiguration
        if resolved.didRefresh {
            effectiveConfiguration = configuration.withUpdatedActiveBookmark(resolved.bookmarkData)
            SchemeStore.shared.replaceVideoBookmark(matching: bookmarkData, with: resolved.bookmarkData)
        } else {
            effectiveConfiguration = configuration
        }

        let didStartAccess = url.startAccessingSecurityScopedResource()
        defer { if didStartAccess { url.stopAccessingSecurityScopedResource() } }
        guard didStartAccess || FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            Logger.error("Failed to apply configuration: Cannot access the video file. Permission denied. [domain=ScreenManager code=403]", category: .screenManager)
            reportPreparationFailure(screen.id, .wallpaperPreparationFailed(
                type: configuration.wallpaperType, timedOut: false
            ), configuration)
            return
        }
        applyConfigurationForAccessibleURL(
            url,
            configuration: effectiveConfiguration,
            screen: screen,
            preservingState: preservingState,
            forceReplacement: forceReplacement,
            expectedConfigurationRevision: expectedConfigurationRevision,
            restoresStoredConfiguration: intent == .persistedConfiguration,
            beforeCommit: {
                guard beforeCommit() else { return false }
                if resolved.didRefresh {
                    self.save(effectiveConfiguration)
                }
                return true
            }
        )
    }

    private func applyConfigurationForAccessibleURL(
        _ url: URL,
        configuration: ScreenConfiguration,
        screen: Screen,
        preservingState: Bool,
        forceReplacement: Bool,
        expectedConfigurationRevision: UInt64,
        restoresStoredConfiguration: Bool,
        beforeCommit: @MainActor @escaping () -> Bool
    ) {
        let existingPlayer = screen.videoPlayer
        let needsNewPlayer = forceReplacement || existingPlayer == nil ||
            Self.videoAudioURLKey(for: existingPlayer?.videoURL) != Self.videoAudioURLKey(for: url) ||
            existingPlayer?.packageEntryName != configuration.activeWallpaper.packageVideoEntryName

        if !needsNewPlayer, let player = existingPlayer {
            guard beforeCommit() else { return }
            let currentTime = preservingState ? player.player?.currentTime() : .zero

            player.setVideoFitMode(configuration.fitMode)

            let currentSpeed = player.player?.defaultRate ?? 1.0
            if abs(Float(configuration.playbackSpeed) - currentSpeed) > 0.01 {
                player.setPlaybackSpeed(configuration.playbackSpeed)
            }

            if player.videoFrameRate > 0 {
                if configuration.effectConfig.hasActiveEffect {
                    applyVideoEffects(screen, configuration)
                } else {
                    applyFrameRateLimit(configuration.frameRateLimit, to: screen)
                }
            }

            if let currentTime {
                player.player?.seek(to: currentTime)
            }
            // Trailing applyPolicy owns play/pause so re-apply never unpauses the user.
        } else {
            Logger.notice("Preparing video wallpaper for screen \(screen.id): \(LogPrivacyRedactor.sanitizedTitle(url.lastPathComponent))", category: .screenManager)
            let generation = transition.bumpTransition(for: screen.id)
            beginPreparedVideoSession(
                url: url,
                screen: screen,
                configuration: configuration,
                transitionGeneration: generation,
                expectedConfigurationRevision: expectedConfigurationRevision,
                restoresStoredConfiguration: restoresStoredConfiguration,
                beforeCommit: beforeCommit
            )
            return
        }

        reportRuntimeError(screen.id, nil)
        syncVideoAudioLeadership()
        applyVideoSpanLayout()
        // Fresh session defaults intent=true; profile decides actual play.
        applyPolicy(screen)
    }

    /// Automation-validated URL; keep proposed cursor/schedule private until CAS wins.
    func setupVideoPlayback(
        url: URL,
        screen: Screen,
        proposedConfiguration: ScreenConfiguration,
        beforeCommit: @MainActor @escaping () -> Bool = { true },
        completion: (@MainActor (WallpaperPreparationResult) -> Void)? = nil
    ) {
        let generation = transition.bumpTransition(for: screen.id)
        let expectedConfigurationRevision = configurationStore.revision(for: screen.id)
        guard isRuntimeInstallationAllowed() else { completion?(.cancelled); return }
        guard isGloballyEnabled() else {
            guard beforeCommit() else { completion?(.cancelled); return }
            save(proposedConfiguration)
            releaseRuntimeSession(screen)
            notifyWallpaperSessionChanged()
            completion?(.ready)
            return
        }
        beginPreparedVideoSession(
            url: url,
            screen: screen,
            configuration: proposedConfiguration,
            transitionGeneration: generation,
            expectedConfigurationRevision: expectedConfigurationRevision,
            beforeCommit: { [weak self] in
                guard let self else { return false }
                guard beforeCommit() else { return false }
                self.save(proposedConfiguration)
                return true
            },
            completion: completion
        )
    }

    private func beginPreparedVideoSession(
        url: URL,
        screen: Screen,
        configuration: ScreenConfiguration,
        transitionGeneration: Int,
        expectedConfigurationRevision: UInt64,
        restoresStoredConfiguration: Bool = false,
        beforeCommit: @MainActor @escaping () -> Bool = { true },
        completion: (@MainActor (WallpaperPreparationResult) -> Void)? = nil
    ) {
        guard let liveScreen = screensProvider().first(where: { $0.id == screen.id }) else {
            completion?(.cancelled)
            Logger.warning("Screen with ID \(screen.id) not found in screens array", category: .screenManager)
            return
        }
        if let deferred = deferDuringWorkshopMutation(liveScreen, configuration, beforeCommit) {
            completion?(deferred)
            return
        }

        let player = makeVideoPlayer(
            url, liveScreen.frame, configuration.fitMode,
            configuration.activeWallpaper.packageVideoEntryName
        )

        player.setVolume(configuration.videoVolume)
        player.setVideoColorSpace(configuration.videoColorSpace)
        player.setPlaybackSpeed(configuration.playbackSpeed)
        // Candidate stays silent; leadership restores mute only after commit.
        player.setMuted(true)

        let expected = liveScreen.runtimeSession
        let screenID = liveScreen.id
        let fingerprint = liveScreen.displayFingerprint
        let currentScreen: @MainActor () -> Screen? = { [weak self] in
            self?.screensProvider().first { $0.id == screenID && $0.displayFingerprint == fingerprint }
        }
        var outgoingVideoPlayerAtCommit: WallpaperVideoPlayer?
        var parkedForWorkshopMutation: WallpaperPreparationResult?
        let session = VideoWallpaperSession(
            player: player,
            effectsWorkRevisionProvider: { [weak self] player in
                self?.effectsWorkRevision(screenID, player)
            },
            effectsWorkIsActiveProvider: { [weak self] player in
                self?.effectsWorkIsActive(screenID, player) ?? false
            },
            retireEffectsWork: { [weak self] player in
                self?.retireVideoEffectsWork(screenID, player)
            }
        )
        let work = RuntimePreparationWork()
        let task = Task { @MainActor [weak self, weak work] in
            guard let self else {
                session.cleanup()
                completion?(.cancelled)
                return
            }
            // Evaluated conjunct-by-conjunct only so a dropped candidate names the reason: success and every failure mode would look identical here.
            let isCandidateStillCurrent: @MainActor () -> Bool = { [weak self] in
                guard let self else {
                    Logger.notice(
                        "Video candidate for screen \(screenID) dropped: PlaybackCoordinator was deallocated",
                        category: .screenManager
                    )
                    return false
                }
                if !isRuntimeInstallationAllowed() {
                    Logger.notice(
                        "Video candidate for screen \(screenID) dropped: runtime installation is closed (the app is terminating)",
                        category: .screenManager
                    )
                    return false
                }
                if !isGloballyEnabled() {
                    Logger.notice(
                        "Video candidate for screen \(screenID) dropped: wallpapers are globally disabled",
                        category: .screenManager
                    )
                    return false
                }
                if currentScreen() == nil {
                    Logger.notice(
                        "Video candidate for screen \(screenID) dropped: the physical display was removed or replaced",
                        category: .screenManager
                    )
                    return false
                }
                if !transition.isCurrentTransition(transitionGeneration, for: screenID) {
                    Logger.notice(
                        "Video candidate for screen \(screenID) dropped: a newer transition superseded generation \(transitionGeneration)",
                        category: .screenManager
                    )
                    return false
                }
                let revision = configurationStore.revision(for: screenID)
                if revision != expectedConfigurationRevision {
                    let stored = restoresStoredConfiguration
                        ? configurationStore.get(for: screenID, fingerprint: fingerprint) : nil
                    if let stored, stored.activeWallpaper == configuration.activeWallpaper,
                       stored.fitMode == configuration.fitMode, stored.playbackSpeed == configuration.playbackSpeed,
                       stored.videoColorSpace == configuration.videoColorSpace,
                       stored.effectConfig == configuration.effectConfig,
                       stored.frameRateLimit == configuration.frameRateLimit {
                        return true
                    }
                    Logger.notice(
                        "Video candidate for screen \(screenID) dropped: configuration revision advanced \(expectedConfigurationRevision) → \(revision)",
                        category: .screenManager
                    )
                    return false
                }
                return true
            }
            let result = await WallpaperSessionTransaction.prepareAndCommit(
                session,
                to: liveScreen,
                replacing: expected,
                timeout: .seconds(5),
                isStillCurrent: isCandidateStillCurrent,
                currentScreen: currentScreen,
                prepare: { [weak self] session, timeout in
                    let base = await session.prepareForDisplay(timeout: timeout)
                    guard base == .ready,
                          let self,
                          let liveScreen = currentScreen() else { return base }
                    if configuration.effectConfig.hasActiveEffect {
                        let effectsPrepared = await self.prepareVideoEffects(
                            player,
                            liveScreen,
                            configuration
                        )
                        guard effectsPrepared else { return .failed }
                        return await player.prepareForCurrentComposition(
                            after: .ready,
                            timeout: timeout
                        )
                    }

                    let compositionLimit = PlainVideoFrameRateCompositionPolicy.compositionLimit(
                        frameRateLimit: configuration.frameRateLimit,
                        screenRefreshRate: Double(self.refreshRateLookup(screenID))
                    )
                    guard let compositionLimit else {
                        // Force SDR composition may already be live post-load — consult it now.
                        return await player.prepareForCurrentComposition(
                            after: .ready,
                            timeout: timeout
                        )
                    }
                    let compositionPrepared = await player.prepareFrameRateLimit(
                        compositionLimit,
                        timeout: timeout
                    )
                    guard compositionPrepared == .ready else {
                        return compositionPrepared
                    }
                    return await player.prepareForCurrentComposition(
                        after: .ready,
                        timeout: timeout
                    )
                },
                claimOpening: { [weak self] in
                    self?.claimOpening(screenID)
                },
                beforeCommit: {
                    guard let liveScreen = currentScreen() else { return false }
                    // A rewrite that began after this candidate opened its file: park instead of installing; the bump keeps the veto from surfacing as a load error.
                    if let deferred = self.deferDuringWorkshopMutation(liveScreen, configuration, beforeCommit) {
                        parkedForWorkshopMutation = deferred
                        self.transition.bumpTransition(for: screenID)
                        return false
                    }
                    guard beforeCommit() else { return false }
                    // Capture inside install CAS: in-session retry can replace the player mid-warm.
                    outgoingVideoPlayerAtCommit = expected?.videoPlayer
                    return true
                },
                afterCommit: { [weak self] in
                    guard let self, let liveScreen = currentScreen() else { return }
                    if let outgoingVideoPlayerAtCommit {
                        self.retireVideoEffectsWork(
                            screenID,
                            outgoingVideoPlayerAtCommit
                        )
                    }
                    session.onRuntimeErrorChange = {
                        [markSessionStateChanged = self.markSessionStateChanged] in
                        markSessionStateChanged()
                    }
                    player.setMuted(configuration.muted || audioMutedByApplicationRule)
                    applyConfigurationWhenAssetReady(
                        player: player,
                        screen: liveScreen
                    )
                    self.reportRuntimeError(screenID, nil)
                    self.resetPlaybackStateMachine(liveScreen)
                    self.applyPolicy(liveScreen)
                    self.syncVideoAudioLeadership()
                    self.refreshOtherAudioLeadership()
                    self.applyVideoSpanLayout()
                    Logger.info(
                        "Video player committed after first-frame readiness for screen \(screenID)",
                        category: .screenManager
                    )
                    self.notifyWallpaperSessionChanged()
                }
            )

            if WallpaperCandidateErrorPolicy.shouldPublish(
                result,
                isStillCurrent: isCandidateStillCurrent()
            ) {
                let error = session.runtimeError ?? .mediaNotPlayable(url, code: nil)
                let proposal = restoresStoredConfiguration
                    ? configurationStore.get(for: screenID, fingerprint: fingerprint) ?? configuration : configuration
                reportPreparationFailure(screenID, error, proposal)
                WallpaperPreparationFailure.announce(error.userMessage, on: screenID, generation: transitionGeneration)
                Logger.warning(
                    "Video candidate was not committed (\(String(describing: result))) for screen \(screenID); keeping prior session",
                    category: .screenManager
                )
            }
            if let work {
                self.transition.clearRuntimePreparationIfMatch(work, for: screenID)
            }
            completion?(parkedForWorkshopMutation ?? result)
        }
        work.task = task
        transition.setRuntimePreparation(work, for: screenID)
    }
}
