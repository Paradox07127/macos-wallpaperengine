import CoreGraphics
import Foundation
import LiveWallpaperCore

@MainActor
final class PlaybackCoordinator {
    let transition = PlaybackTransitionRegistry()

    let configurationStore: WallpaperConfigurationStore
    let configurationCommands: any DisplayConfigurationCommitting
    let playableVideoLoader: any PlayableVideoLoading
    let bookmarkResolver: SecurityScopedBookmarkResolver
    let makeVideoPlayer: VideoWallpaperSession.RetryPlayerFactory
    let validateSavedVideoConfiguration: @MainActor (CGDirectDisplayID) -> Bool
    let applyPolicy: @MainActor (Screen) -> Void
    let applyVideoEffects: @MainActor (Screen, ScreenConfiguration) -> Void
    let prepareVideoEffects: @MainActor (
        WallpaperVideoPlayer,
        Screen,
        ScreenConfiguration
    ) async -> Bool
    /// Per-player effects generation for in-session retry CAS.
    let effectsWorkRevision: @MainActor (
        CGDirectDisplayID,
        WallpaperVideoPlayer
    ) -> UInt64?
    let effectsWorkIsActive: @MainActor (
        CGDirectDisplayID,
        WallpaperVideoPlayer
    ) -> Bool
    let retireVideoEffectsWork: @MainActor (
        CGDirectDisplayID,
        WallpaperVideoPlayer
    ) -> Void
    let refreshRateLookup: @MainActor (CGDirectDisplayID) -> Int
    let screensProvider: @MainActor () -> [Screen]
    let markSessionStateChanged: @MainActor () -> Void
    let releaseRuntimeSession: @MainActor (Screen) -> Void
    /// A committed session replacement must reset the per-screen playback
    /// state machine, or the outgoing session's intent would leak into it.
    let resetPlaybackStateMachine: @MainActor (Screen) -> Void
    let notifyWallpaperSessionChanged: @MainActor () -> Void
    let refreshOtherAudioLeadership: @MainActor () -> Void
    let reportRuntimeError: @MainActor (CGDirectDisplayID, WallpaperRuntimeError?) -> Void
    /// A candidate that never committed; the configuration is the one it was preparing (nil only when it had none).
    let reportPreparationFailure: @MainActor (CGDirectDisplayID, WallpaperRuntimeError, ScreenConfiguration?) -> Void
    let originReconciler: any OriginReconciler
    let isGloballyEnabled: @MainActor () -> Bool
    let isRuntimeInstallationAllowed: @MainActor () -> Bool
    let claimOpening: @MainActor (CGDirectDisplayID) -> WallpaperOpeningClaim?
    /// Commits the configuration and parks the screen when it reads a Workshop item being rewritten; nil = not gated, open the file.
    let deferDuringWorkshopMutation: @MainActor (Screen, ScreenConfiguration, @MainActor () -> Bool) -> WallpaperPreparationResult?
    /// Runtime-only override OR'ed onto each screen's saved `muted`; never persisted. Change it through `setAudioMutedByApplicationRule`.
    var audioMutedByApplicationRule = false

    init(
        configurationStore: WallpaperConfigurationStore,
        configurationCommands: any DisplayConfigurationCommitting,
        playableVideoLoader: any PlayableVideoLoading,
        bookmarkResolver: SecurityScopedBookmarkResolver = .shared,
        makeVideoPlayer: @escaping VideoWallpaperSession.RetryPlayerFactory = { url, frame, fitMode, entryName in
            WallpaperVideoPlayer(
                url: url, frame: frame, fitMode: fitMode,
                packageEntryName: entryName, startsHidden: true
            )
        },
        validateSavedVideoConfiguration: @MainActor @escaping (CGDirectDisplayID) -> Bool = {
            SettingsManager.shared.validateConfiguration(for: $0)
        },
        applyPolicy: @MainActor @escaping (Screen) -> Void,
        applyVideoEffects: @MainActor @escaping (Screen, ScreenConfiguration) -> Void,
        prepareVideoEffects: @MainActor @escaping (
            WallpaperVideoPlayer,
            Screen,
            ScreenConfiguration
        ) async -> Bool = { _, _, _ in true },
        effectsWorkRevision: @MainActor @escaping (
            CGDirectDisplayID,
            WallpaperVideoPlayer
        ) -> UInt64? = { _, _ in nil },
        effectsWorkIsActive: @MainActor @escaping (
            CGDirectDisplayID,
            WallpaperVideoPlayer
        ) -> Bool = { _, _ in false },
        retireVideoEffectsWork: @MainActor @escaping (
            CGDirectDisplayID,
            WallpaperVideoPlayer
        ) -> Void = { _, _ in },
        refreshRateLookup: @MainActor @escaping (CGDirectDisplayID) -> Int,
        screensProvider: @MainActor @escaping () -> [Screen],
        markSessionStateChanged: @MainActor @escaping () -> Void,
        releaseRuntimeSession: @MainActor @escaping (Screen) -> Void,
        resetPlaybackStateMachine: @MainActor @escaping (Screen) -> Void = { _ in },
        notifyWallpaperSessionChanged: @MainActor @escaping () -> Void,
        refreshOtherAudioLeadership: @MainActor @escaping () -> Void = {},
        reportRuntimeError: @MainActor @escaping (CGDirectDisplayID, WallpaperRuntimeError?) -> Void = { _, _ in },
        reportPreparationFailure: @MainActor @escaping (CGDirectDisplayID, WallpaperRuntimeError, ScreenConfiguration?) -> Void = { _, _, _ in },
        originReconciler: any OriginReconciler,
        isGloballyEnabled: @MainActor @escaping () -> Bool = { true },
        isRuntimeInstallationAllowed: @MainActor @escaping () -> Bool = { true },
        claimOpening: @MainActor @escaping (CGDirectDisplayID) -> WallpaperOpeningClaim? = { _ in nil },
        deferDuringWorkshopMutation: @MainActor @escaping (Screen, ScreenConfiguration, @MainActor () -> Bool) -> WallpaperPreparationResult? = { _, _, _ in nil }
    ) {
        self.configurationStore = configurationStore
        self.configurationCommands = configurationCommands
        self.playableVideoLoader = playableVideoLoader
        self.bookmarkResolver = bookmarkResolver
        self.makeVideoPlayer = makeVideoPlayer
        self.validateSavedVideoConfiguration = validateSavedVideoConfiguration
        self.applyPolicy = applyPolicy
        self.applyVideoEffects = applyVideoEffects
        self.prepareVideoEffects = prepareVideoEffects
        self.effectsWorkRevision = effectsWorkRevision
        self.effectsWorkIsActive = effectsWorkIsActive
        self.retireVideoEffectsWork = retireVideoEffectsWork
        self.refreshRateLookup = refreshRateLookup
        self.screensProvider = screensProvider
        self.markSessionStateChanged = markSessionStateChanged
        self.releaseRuntimeSession = releaseRuntimeSession
        self.resetPlaybackStateMachine = resetPlaybackStateMachine
        self.notifyWallpaperSessionChanged = notifyWallpaperSessionChanged
        self.refreshOtherAudioLeadership = refreshOtherAudioLeadership
        self.reportRuntimeError = reportRuntimeError
        self.reportPreparationFailure = reportPreparationFailure
        self.originReconciler = originReconciler
        self.isGloballyEnabled = isGloballyEnabled
        self.isRuntimeInstallationAllowed = isRuntimeInstallationAllowed
        self.claimOpening = claimOpening
        self.deferDuringWorkshopMutation = deferDuringWorkshopMutation
    }
}
