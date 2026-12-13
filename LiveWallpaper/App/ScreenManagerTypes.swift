import CoreGraphics
import Foundation
import LiveWallpaperCore
#if !LITE_BUILD
import LiveWallpaperProWPE
#endif

struct WallpaperSessionSummaryCache: Equatable {
    private var summariesByScreenID: [CGDirectDisplayID: WallpaperSessionSummary] = [:]

    init() {}

    init(entries: [(CGDirectDisplayID, WallpaperSessionSummary)]) {
        replace(with: entries)
    }

    mutating func replace(with entries: [(CGDirectDisplayID, WallpaperSessionSummary)]) {
        summariesByScreenID = Dictionary(uniqueKeysWithValues: entries)
    }

    func summary(
        for screenID: CGDirectDisplayID,
        fallback: @autoclosure () -> WallpaperSessionSummary
    ) -> WallpaperSessionSummary {
        summariesByScreenID[screenID] ?? fallback()
    }
}

struct WallpaperSessionState: Equatable {
    var version: UInt64 = 0
    var summaryCache: WallpaperSessionSummaryCache = .init()
    var isAnyPlaying: Bool = false
}

struct ScreenManagerStartupOptions: Equatable {
    var restoreSavedWallpapers: Bool = true
    var startAutomation: Bool = true
    var startsInCrashRecovery = false
    var playsOpening: Bool = false
    var powerMonitor: (any PowerMonitoring)?
    var fullScreenDetector: (any FullScreenDetecting)?
    var playableVideoLoader: (any PlayableVideoLoading)?
    var displayRegistry: (any DisplayRegistering)?
    /// Tests/previews remain inert unless they explicitly inject a watcher. The
    /// production app startup plan supplies the single app-lifetime authority.
    var memoryPressureWatcher: any MemoryPressureWatching = InactiveMemoryPressureWatcher.shared
    /// Second opinion used to clear a stale absence when an OS wake/unlock
    /// notification never arrives. Injectable so tests can drive lock state.
    var userPresenceProbe: any UserPresenceProbing = SystemUserPresenceProbe.shared
    /// Off by default so a test host started on a locked Mac does not begin with playback held.
    var seedsUserAbsenceAtLaunch = false
    /// How long a freshly recorded absence is left alone before the probe is allowed to second-guess it. OS notifications can beat the CoreGraphics state they describe, so revalidating immediately would clear the very absence the notification just established.
    var absenceRevalidationGrace: Duration = .seconds(10)
    /// Cadence of the slow poll that re-runs revalidation while absent. Injectable so tests do not have to wait out the production cadence.
    var absenceRevalidationPollInterval: Duration = .seconds(30)
    var configurationStore: WallpaperConfigurationStore?
    var userPauseState: (any GlobalSettingsPersisting)?
    /// SKU-driven feature toggles. Every production, test, and preview caller
    /// must explicitly choose Lite, Pro, or the fail-closed unconfigured state.
    var featureCatalog: FeatureCatalog
    #if LITE_BUILD
    var originReconciler: any OriginReconciler = PreservingOriginReconciler()
    #else
    var originReconciler: any OriginReconciler = WPEOriginReconciler()
    #endif

    static func == (lhs: ScreenManagerStartupOptions, rhs: ScreenManagerStartupOptions) -> Bool {
        lhs.restoreSavedWallpapers == rhs.restoreSavedWallpapers
            && lhs.startAutomation == rhs.startAutomation
            && lhs.startsInCrashRecovery == rhs.startsInCrashRecovery
            && lhs.playsOpening == rhs.playsOpening
            && lhs.featureCatalog == rhs.featureCatalog
    }
}

enum WallpaperRenderingActivityPolicy {
    static let options: ProcessInfo.ActivityOptions = .userInitiatedAllowingIdleSystemSleep
}
