import CoreGraphics
import Foundation
import LiveWallpaperCore

@MainActor
extension PlaybackCoordinator {
    // MARK: - Configuration setters

    func updatePlaybackSpeed(_ speed: Double, for screen: Screen) {
        guard var configuration = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint),
              speed != configuration.playbackSpeed else { return }

        let previous = configuration.playbackSpeed
        configuration.playbackSpeed = speed
        save(configuration)
        screen.videoPlayer?.setPlaybackSpeed(speed)
        Logger.info("Playback speed updated for screen \(screen.id): \(previous) -> \(speed)", category: .settings)
    }

    func updateMuted(_ muted: Bool, for screen: Screen) {
        guard var configuration = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint),
              muted != configuration.muted else { return }

        configuration.muted = muted
        save(configuration)
        syncVideoAudioLeadership()
        applySceneAudioState(configuration: configuration, screen: screen)
        synchronizeSceneSpanAudio(configuration: configuration, screen: screen)
    }

    func updateVideoVolume(_ volume: Double, for screen: Screen) {
        guard var configuration = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint) else { return }
        let clampedVolume = DisplayPlaybackDefaults.clampedVolume(volume)
        guard abs(configuration.videoVolume - clampedVolume) > 0.001 else { return }

        configuration.videoVolume = clampedVolume
        save(configuration)
        syncVideoAudioLeadership()
        applySceneAudioState(configuration: configuration, screen: screen)
        synchronizeSceneSpanAudio(configuration: configuration, screen: screen)
    }

    private func applySceneAudioState(configuration: ScreenConfiguration, screen: Screen) {
        #if !LITE_BUILD
        guard let session = screen.runtimeSession as? any SceneWallpaperRuntime else { return }
        applySceneAudioState(configuration: configuration, session: session)
        #endif
    }

    #if !LITE_BUILD
    func applySceneAudioState(configuration: ScreenConfiguration, session: any SceneWallpaperRuntime) {
        guard let audio = session.audioController else { return }
        audio.setAudioMuted(configuration.muted || audioMutedByApplicationRule)
        audio.setAudioVolume(configuration.videoVolume)
    }
    #endif

    func setAudioMutedByApplicationRule(_ muted: Bool) {
        guard audioMutedByApplicationRule != muted else { return }
        audioMutedByApplicationRule = muted
        syncVideoAudioLeadership()
        for screen in screensProvider() {
            guard let configuration = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint) else { continue }
            applySceneAudioState(configuration: configuration, screen: screen)
        }
    }

    /// A spanning scene owns one audio graph. Any member edits the same track.
    private func synchronizeSceneSpanAudio(configuration: ScreenConfiguration, screen: Screen) {
        #if !LITE_BUILD
        guard configuration.activeWallpaper.wallpaperType == .scene else { return }
        let connected = screensProvider()
        for var peer in storedSceneSpanPeers(of: configuration, excluding: screen.id) {
            peer.muted = configuration.muted
            peer.videoVolume = configuration.videoVolume
            save(peer)
            if let member = connected.first(where: { $0.id == peer.screenID }) {
                applySceneAudioState(configuration: peer, screen: member)
            }
        }
        #endif
    }

    #if !LITE_BUILD
    /// Includes disconnected members: a reconnecting member commits its stored row, and an
    /// unmuted stale row would take back the group's audio.
    private func storedSceneSpanPeers(of configuration: ScreenConfiguration, excluding screenID: CGDirectDisplayID) -> [ScreenConfiguration] {
        guard let groupID = configuration.sceneSpanGroupID else { return [] }
        return configurationStore.loadAll().filter {
            $0.screenID != screenID && $0.sceneSpanGroupID == groupID && $0.activeWallpaper.wallpaperType == .scene
        }
    }
    #endif

    func updateSceneMouseInteraction(_ enabled: Bool, for screen: Screen) {
        guard var configuration = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint),
              enabled != configuration.sceneMouseInteractionEnabled else { return }
        configuration.sceneMouseInteractionEnabled = enabled
        save(configuration)
        #if !LITE_BUILD
        (screen.runtimeSession as? any SceneWallpaperRuntime)?.setMouseInteractionEnabled(enabled)
        #endif
    }

    /// Scene-only click capture; enabling steals desktop clicks.
    func updateSceneClickCapture(_ enabled: Bool, for screen: Screen) {
        guard var configuration = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint),
              enabled != configuration.sceneClickCaptureEnabled else { return }
        configuration.sceneClickCaptureEnabled = enabled
        save(configuration)
        #if !LITE_BUILD
        (screen.runtimeSession as? any SceneWallpaperRuntime)?.setClickCaptureEnabled(enabled)
        #endif
    }

    func updateSceneFitMode(_ fitMode: VideoFitMode, for screen: Screen) {
        guard var configuration = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint),
              fitMode != configuration.fitMode else { return }
        configuration.fitMode = fitMode
        save(configuration)
        #if !LITE_BUILD
        (screen.runtimeSession as? any SceneWallpaperRuntime)?.setSceneFitMode(fitMode)
        for var peer in storedSceneSpanPeers(of: configuration, excluding: screen.id) {
            peer.fitMode = fitMode
            save(peer)
        }
        #endif
    }

    func updateVideoColorSpace(_ colorSpace: VideoColorSpace, for screen: Screen) {
        guard var configuration = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint),
              configuration.videoColorSpace != colorSpace else { return }
        let previousColorSpace = configuration.videoColorSpace
        configuration.videoColorSpace = colorSpace
        save(configuration)
        guard let player = screen.videoPlayer else { return }
        player.setVideoColorSpace(colorSpace)

        // Force SDR and CIFilter share videoComposition; entering cancels in-flight effects.
        if configuration.effectConfig.hasActiveEffect,
           previousColorSpace == .forceSDR || colorSpace == .forceSDR {
            applyVideoEffects(screen, configuration)
        }
    }

    func refreshVideoAudioLeadership() {
        syncVideoAudioLeadership()
        applyVideoSpanLayout()
    }

    func updateVideoDisplayMode(_ mode: VideoDisplayMode, for screen: Screen) {
        guard var configuration = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint),
              configuration.videoDisplayMode != mode else { return }

        configuration.videoDisplayMode = mode
        save(configuration)
        applyVideoSpanLayout()
    }

    func updateFitMode(_ fitMode: VideoFitMode, for screen: Screen) {
        guard var configuration = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint),
              fitMode != configuration.fitMode else { return }

        let previous = configuration.fitMode
        configuration.fitMode = fitMode
        save(configuration)
        screen.videoPlayer?.setVideoFitMode(fitMode)
        Logger.info("Fit mode updated for screen \(screen.id): \(previous.rawValue) -> \(fitMode.rawValue)", category: .settings)
    }

    func updateFrameRateLimit(_ frameRateLimit: FrameRateLimit, for screen: Screen) {
        guard var configuration = configurationStore.get(for: screen.id, fingerprint: screen.displayFingerprint) else {
            Logger.warning("Cannot update frame rate limit: No configuration found for screen \(screen.id)", category: .videoPlayer)
            return
        }
        guard frameRateLimit != configuration.frameRateLimit else { return }

        configuration.frameRateLimit = frameRateLimit
        save(configuration)
        // Effects are an AVVideoComposition pass, so they can only carry the limit for a screen that owns a player. A scene or HTML screen holding a stale effect config would route its limit into that path and lose it.
        if configuration.effectConfig.hasActiveEffect, screen.videoPlayer != nil {
            applyVideoEffects(screen, configuration)
        } else {
            applyFrameRateLimit(frameRateLimit, to: screen)
        }
    }

    func applyFrameRateLimit(_ frameRateLimit: FrameRateLimit, to screen: Screen) {
        let screenRefreshRate = refreshRateLookup(screen.id)
        // Resolve Max and the panel ceiling here; preserve custom targets without
        // snapping them to refresh-rate divisors.
        let ceiling = frameRateLimit.frameRate(forRefreshRate: Double(screenRefreshRate))

        #if !LITE_BUILD
        if let session = screen.runtimeSession as? any SceneWallpaperRuntime,
           let frameRateController = session.frameRateController {
            Logger.info(
                "Applying scene frame rate ceiling \(ceiling) FPS to screen \(screen.id)",
                category: .videoPlayer
            )
            frameRateController.setFrameRateCeiling(ceiling)
            return
        }
        #endif

        // HTML paces itself with a JS rAF gate rather than a display link, so it has no videoPlayer for the path below to reach. Without this branch the limit would be silently dropped for every HTML wallpaper.
        if let ambient = screen.runtimeSession as? AmbientWallpaperSession {
            Logger.info(
                "Applying HTML frame rate ceiling \(ceiling) FPS to screen \(screen.id)",
                category: .videoPlayer
            )
            ambient.setFrameRateCeiling(ceiling)
            return
        }

        guard let player = screen.videoPlayer else { return }

        let limit = PlainVideoFrameRateCompositionPolicy.compositionLimit(
            frameRateLimit: frameRateLimit,
            screenRefreshRate: Double(screenRefreshRate)
        )

        if let limit {
            Logger.info("Applying frame rate limit of \(Int(limit)) FPS to screen \(screen.id)", category: .videoPlayer)
            player.setFrameRateLimit(limit)
        } else {
            Logger.info("Using native playback path (\(Int(player.videoFrameRate)) FPS) for screen \(screen.id)", category: .videoPlayer)
            player.setFrameRateLimit(0)
        }
    }
}
