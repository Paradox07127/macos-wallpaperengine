#if !MAS_BUILD
import CoreGraphics
import Foundation
import LiveWallpaperCore
import Sparkle

@MainActor
protocol SparkleUpdateStarting {
    var automaticallyChecksForUpdates: Bool { get }
    func start() throws
    func checkForUpdatesInBackground()
}

extension SPUUpdater: SparkleUpdateStarting {}

/// `beta` also sees appcast items tagged `<sparkle:channel>beta</sparkle:channel>`; `stable` sees only untagged ones.
enum UpdateChannel: String, CaseIterable {
    case stable, beta
}

/// Keep the launch check in the same runloop turn as Sparkle startup, before
/// its scheduler takes over. Repeated startup calls must not trigger more checks.
@MainActor
struct SparkleUpdateStartup {
    private(set) var hasStarted = false

    mutating func start(updater: any SparkleUpdateStarting) throws {
        guard !hasStarted else { return }
        try updater.start()
        hasStarted = true
        if updater.automaticallyChecksForUpdates {
            updater.checkForUpdatesInBackground()
        }
    }
}

@MainActor
@Observable
final class SparkleUpdaterController {
    static let shared = SparkleUpdaterController()

    /// Version string of an update Sparkle has found and is holding back, or `nil` when there is nothing to show.
    private(set) var availableVersion: String?

    /// Sparkle reads the channel from defaults on each check, so the stored choice must be written before checking again.
    var updateChannel: UpdateChannel {
        didSet {
            UserDefaults.appScoped().set(updateChannel.rawValue, forKey: Self.updateChannelKey)
            availableVersion = nil
            if startup.hasStarted {
                controller.updater.checkForUpdatesInBackground()
            }
        }
    }

    @ObservationIgnored private var controller: SPUStandardUpdaterController!
    @ObservationIgnored private var driverDelegate: GentleReminderDelegate!
    @ObservationIgnored private var updaterDelegate: UpdateAvailabilityDelegate!
    @ObservationIgnored private var startup = SparkleUpdateStartup()

    private init() {
        updateChannel = Self.currentChannel()
        driverDelegate = GentleReminderDelegate()
        updaterDelegate = UpdateAvailabilityDelegate()
        controller = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: updaterDelegate,
            userDriverDelegate: driverDelegate
        )
        updaterDelegate.onUpdateFound = { [weak self] version in
            self?.noteUpdateFound(version: version)
        }
        updaterDelegate.onNoUpdateFound = { [weak self] in
            self?.noteNoUpdateFound()
        }
        // Also from the user driver, not just `didFindValidUpdate`: an already-downloaded update is shown on next launch by resuming the session, so the updater-side callback never fires.
        driverDelegate.onUpdateFound = { [weak self] version in
            self?.noteUpdateFound(version: version)
        }
        driverDelegate.onSessionFinished = { [weak self] in
            self?.noteUpdateSessionFinished()
        }
    }

    func noteUpdateFound(version: String) {
        availableVersion = version
    }

    /// A completed check that turned up nothing withdraws a pending update.
    func noteNoUpdateFound() {
        availableVersion = nil
    }

    /// Remind Me Later and Skip This Version both end here; only a skip, recorded in Sparkle's defaults, withdraws the version.
    func noteUpdateSessionFinished(defaults: UserDefaults = .standard) {
        if let skipped = defaults.string(forKey: Self.sparkleSkippedVersionKey), skipped == availableVersion {
            availableVersion = nil
        }
    }

    /// Kept out of `init` so construction never reaches the network.
    func start() {
        guard !startup.hasStarted else { return }
        if let carried = Self.legacyOptOutToCarryOver(
            defaults: .appScoped(),
            sparkleChoiceIsStored: UserDefaults.standard.object(forKey: Self.sparkleAutomaticChecksKey) != nil
        ) {
            controller.updater.automaticallyChecksForUpdates = carried
        }
        do {
            try startup.start(updater: controller.updater)
        } catch {
            Logger.error("Sparkle updater failed to start: \(String(describing: error))", category: .updates)
        }
    }

    nonisolated static let legacyCheckAtLaunchKey = "loomscreen.update.checkAtLaunch.v1"
    /// Read from the user-defaults layer alone. `SUEnableAutomaticChecks` is also in both Info.plists, so Sparkle's merged value is never unset.
    nonisolated static let sparkleAutomaticChecksKey = "SUEnableAutomaticChecks"

    nonisolated static func legacyOptOutToCarryOver(
        defaults: UserDefaults,
        sparkleChoiceIsStored: Bool
    ) -> Bool? {
        guard let legacy = defaults.object(forKey: legacyCheckAtLaunchKey) as? Bool else { return nil }
        defaults.removeObject(forKey: legacyCheckAtLaunchKey)
        return sparkleChoiceIsStored ? nil : legacy
    }

    /// Holds the skipped item's `sparkle:version`; `generate-appcast.sh` keeps that equal to the display version compared against it.
    nonisolated static let sparkleSkippedVersionKey = "SUSkippedVersion"

    /// Stores `UpdateChannel.rawValue`.
    nonisolated static let updateChannelKey = "loomscreen.update.channel.v1"

    /// With no stored choice a copy follows the channel its own build shipped on.
    nonisolated static func currentChannel(
        defaults: UserDefaults = .appScoped(),
        runningVersion: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    ) -> UpdateChannel {
        if let stored = defaults.string(forKey: updateChannelKey).flatMap(UpdateChannel.init(rawValue:)) {
            return stored
        }
        // Sparkle's standard comparator ignores a `-beta.N` suffix; `bN` orders correctly.
        return runningVersion?.range(of: #"b[0-9]+$"#, options: .regularExpression) == nil ? .stable : .beta
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }

    var canCheckForUpdates: Bool {
        controller.updater.canCheckForUpdates
    }

    var automaticallyChecksForUpdates: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    var sendsSystemProfile: Bool {
        get { controller.updater.sendsSystemProfile }
        set { controller.updater.sendsSystemProfile = newValue }
    }

    var lastUpdateCheckDate: Date? {
        controller.updater.lastUpdateCheckDate
    }
}

@MainActor
final class UpdateAvailabilityDelegate: NSObject, SPUUpdaterDelegate {
    var onUpdateFound: ((String) -> Void)?
    var onNoUpdateFound: (() -> Void)?

    /// Same reasoning as `GentleReminderDelegate.onMain`: the protocol header
    /// does not promise a thread, so hop rather than assume.
    private nonisolated func onMain(_ body: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(body)
        } else {
            Task { @MainActor in body() }
        }
    }

    nonisolated func updater(_: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        onMain { [weak self] in self?.onUpdateFound?(version) }
    }

    /// The plain variant, not `updaterDidNotFindUpdate(_:error:)`: the reason a
    /// check came back empty does not change what these surfaces show.
    nonisolated func updaterDidNotFindUpdate(_: SPUUpdater) {
        onMain { [weak self] in self?.onNoUpdateFound?() }
    }

    nonisolated func allowedChannels(for _: SPUUpdater) -> Set<String> {
        Self.allowedChannels(for: SparkleUpdaterController.currentChannel())
    }

    /// An empty set means Sparkle's default channel only.
    nonisolated static func allowedChannels(for channel: UpdateChannel) -> Set<String> {
        switch channel {
        case .stable: []
        case .beta: ["beta"]
        }
    }

    nonisolated func feedParameters(for _: SPUUpdater, sendingSystemProfile: Bool) -> [[String: String]] {
        var parameters: [[String: String]] = []
        if Self.consumeDailyFlag(defaults: .appScoped(), now: Date(), calendar: .current) {
            parameters.append(["key": "daily", "value": "1"])
        }
        guard sendingSystemProfile else { return parameters }
        let displays = Self.activeDisplayIDs()
        parameters.append(["key": "displays", "value": String(displays.count)])
        let pixelCounts = displays.compactMap { id in
            CGDisplayCopyDisplayMode(id).map { $0.pixelWidth * $0.pixelHeight }
        }
        if let largest = pixelCounts.max() {
            parameters.append(["key": "maxRes", "value": Self.resolutionBucket(pixelCount: largest)])
        }
        return parameters
    }

    /// Stores the local calendar day (`startOfDay`) of the last check that carried `daily=1`.
    nonisolated static let dailyFlagDayKey = "loomscreen.update.dailyFlagDay.v1"

    nonisolated static func consumeDailyFlag(defaults: UserDefaults, now: Date, calendar: Calendar) -> Bool {
        if let stored = defaults.object(forKey: dailyFlagDayKey) as? Date, calendar.isDate(stored, inSameDayAs: now) {
            return false
        }
        defaults.set(calendar.startOfDay(for: now), forKey: dailyFlagDayKey)
        return true
    }

    nonisolated static func resolutionBucket(pixelCount: Int) -> String {
        // 2.5M ≈ 1920×1200, 6.0M covers 3024×1964, 9.5M covers 3840×2400.
        switch pixelCount {
        case ...2_500_000: "fhd"
        case ...6_000_000: "qhd"
        case ...9_500_000: "4k"
        default: "5k+"
        }
    }

    private nonisolated static func activeDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }
}

@MainActor
final class GentleReminderDelegate: NSObject, SPUStandardUserDriverDelegate {
    var onUpdateFound: ((String) -> Void)?
    var onSessionFinished: (() -> Void)?

    /// Sparkle 2.9.6 calls the delegate on the main thread, but that assert is compiled out of release builds and absent from the protocol header, so a version bump could move a callback off-thread, where `assumeIsolated` traps.
    private nonisolated func onMain(_ body: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(body)
        } else {
            Task { @MainActor in body() }
        }
    }

    /// Still true — the menu bar badge is a gentle reminder layered on Sparkle's alert, not replacing it. Returning false would log a false 'background app with no gentle reminder' warning.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    /// `true` = Sparkle's default: it puts the update alert on screen for a scheduled check.
    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        true
    }

    /// Fires on both paths — Sparkle calls it before showing the alert itself as well as when the delegate would have shown it.
    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        let version = update.displayVersionString
        onMain { [weak self] in self?.onUpdateFound?(version) }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        onMain { [weak self] in self?.onSessionFinished?() }
    }
}
#endif
