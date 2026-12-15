#if !LITE_BUILD
import Foundation
import LiveWallpaperCore
import Observation

@MainActor
@Observable
final class WPEEngineAssetsInstaller {
    enum Phase: Equatable, Sendable {
        case idle
        case downloading
        case pruning
        case checking
        case failed(String)
    }

    struct ProgressBytes: Equatable, Sendable {
        let downloaded: UInt64?
        let total: UInt64?
    }

    enum UpdateCheckOutcome: Equatable, Sendable {
        case notChecked
        case checking
        case available(latestBuildID: String)
        case upToDate(buildID: String?)
        case unableToCompare
        case checkFailed(CheckFailure)

        enum CheckFailure: Equatable, Sendable {
            /// The connector gave no usable reply, so nothing ran. `reason` is that call's own failure.
            case notRun(reason: String)
            case timedOut
            case steamCMDUnavailable
            /// Steam answered with something the build parser could not use.
            case unparsedOutput
            case steamUnreachable

            var reason: String {
                switch self {
                case let .notRun(reason):
                    reason
                case .timedOut:
                    String(
                        localized: "The update check timed out.",
                        bundle: .appLanguage, comment: "Engine-assets update check failure cause when SteamCMD ran out of time."
                    )
                case .steamCMDUnavailable:
                    String(
                        localized: "SteamCMD could not be launched. Open Settings › Workshop › Steam connection to install it or locate an existing copy.",
                        bundle: .appLanguage, comment: "Steam sign-in diagnostic when the bound SteamCMD binary could not run."
                    )
                case .unparsedOutput:
                    String(
                        localized: "Steam responded, but the Wallpaper Engine build number couldn't be read from its reply.",
                        bundle: .appLanguage, comment: "Engine-assets update check failure cause when SteamCMD ran but its reply had no readable build number."
                    )
                case .steamUnreachable:
                    String(
                        localized: "Couldn't reach Steam to check for updates.",
                        bundle: .appLanguage, comment: "Engine-assets update check failure cause when Steam could not be reached."
                    )
                }
            }
        }

        static func resolve(
            installedBuildID: String?,
            lookup reply: Result<SteamEngineBuildLookup, SteamConnectorFailure>
        ) -> UpdateCheckOutcome {
            let lookup: SteamEngineBuildLookup
            switch reply {
            case let .success(answer): lookup = answer
            case let .failure(failure): return .checkFailed(.notRun(reason: failure.userFacingReason))
            }
            switch lookup.outcome {
            case .timedOut: return .checkFailed(.timedOut)
            case .steamCMDUnavailable: return .checkFailed(.steamCMDUnavailable)
            case .unrecognized: return .checkFailed(.unparsedOutput)
            case .steamUnreachable: return .checkFailed(.steamUnreachable)
            case .found: break
            }
            // Steam answered, but with no build id to compare against.
            guard let latestBuildID = lookup.buildID else { return .checkFailed(.unparsedOutput) }
            guard let installedBuildID else { return .unableToCompare }
            return latestBuildID == installedBuildID
                ? .upToDate(buildID: installedBuildID)
                : .available(latestBuildID: latestBuildID)
        }
    }

    static let shared = WPEEngineAssetsInstaller()

    private(set) var phase: Phase = .idle
    private(set) var progress: Double?
    private(set) var progressBytes: ProgressBytes?
    /// nil when no managed install (or its build couldn't be read).
    private(set) var installedBuildID: String?
    private(set) var latestBuildID: String?
    private(set) var updateAvailable = false
    private(set) var updateCheckOutcome: UpdateCheckOutcome = .notChecked

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var currentAttempt: UUID?
    @ObservationIgnored private let operationCoordinator: SteamCMDDoctorOperationCoordinator

    private(set) var hasManagedInstall: Bool

    init(
        operationCoordinator: SteamCMDDoctorOperationCoordinator = .shared,
        managedStateForTesting: (hasManagedInstall: Bool, installedBuildID: String?)? = nil
    ) {
        self.operationCoordinator = operationCoordinator
        let state = managedStateForTesting ?? Self.managedStateFromDefaults()
        hasManagedInstall = state.hasManagedInstall
        installedBuildID = state.installedBuildID
    }

    var isBusy: Bool {
        switch phase {
        case .downloading, .pruning, .checking: true
        default: false
        }
    }

    func refreshManagedInstallState() {
        let state = Self.managedStateFromDefaults()
        hasManagedInstall = state.hasManagedInstall
        installedBuildID = state.installedBuildID
        if !hasManagedInstall {
            latestBuildID = nil
            updateAvailable = false
            updateCheckOutcome = .notChecked
        }
    }

    // MARK: - Download / update

    func download(
        using doctor: SteamCMDDoctorService,
        install: @escaping @Sendable (String, String, String, @escaping @Sendable (SteamOperationProgress) -> Void) async -> Result<SteamEngineAssetsResult, SteamConnectorFailure> = {
            await SteamConnectorClient.installWallpaperEngineAssets(
                accountName: $0, libraryPath: $1, operationID: $2, onProgress: $3
            )
        }
    ) {
        guard !isBusy else { return }
        let attempt = UUID()
        currentAttempt = attempt
        phase = .downloading
        progress = nil
        progressBytes = nil
        updateCheckOutcome = .notChecked
        task = Task { [weak self] in await self?.run(using: doctor, attempt: attempt, install: install) }
    }

    func cancel() {
        task?.cancel()
        task = nil
        // Task.cancel only stops the app-side wait; the SteamCMD child keeps running and holds its serial queue. Scoped to this attempt's id so a late cancel cannot kill the retry.
        if isBusy, let cancelled = currentAttempt {
            let cancellation = UUID()
            currentAttempt = cancellation
            Task {
                let result = await SteamConnectorClient.cancelActiveSteamCMD(operationID: cancelled.uuidString)
                guard currentAttempt == cancellation else { return }
                currentAttempt = nil
                if case let .failure(failure) = result {
                    fail(failure.userFacingReason, headline: String(localized: "Steam connection", bundle: .appLanguage))
                }
            }
        }
        progress = nil
        progressBytes = nil
        if isBusy {
            phase = .idle
        }
        // A cancelled check would otherwise keep the "Checking Steam…" status
        // line on screen forever.
        if updateCheckOutcome == .checking {
            updateCheckOutcome = .notChecked
        }
    }

    func clearTransientStatus() {
        if case .failed = phase {
            phase = .idle
        }
        if !hasManagedInstall {
            latestBuildID = nil
            updateAvailable = false
            updateCheckOutcome = .notChecked
        }
    }

    private func run(
        using doctor: SteamCMDDoctorService,
        attempt: UUID,
        install: @Sendable (String, String, String, @escaping @Sendable (SteamOperationProgress) -> Void) async -> Result<SteamEngineAssetsResult, SteamConnectorFailure>
    ) async {
        guard currentAttempt == attempt else { return }
        // A first download adopts an install already on disk; an Update must run SteamCMD.
        if !hasManagedInstall, adoptExistingInstallIfPresent(doctor: doctor, attempt: attempt) {
            return
        }
        guard let account = doctor.username, (try? doctor.resolveBinaryURL()) != nil else {
            fail(String(
                localized: "Choose your Steam account and SteamCMD in Settings › Workshop › Steam connection first.",
                bundle: .appLanguage, comment: "Engine-assets install blocked because the Steam connection is not configured."
            ))
            return
        }
        guard let steamRoot = try? doctor.resolveWorkdirURL() else {
            fail(String(localized: "No Steam Library is authorized.", bundle: .appLanguage, comment: "Workshop diagnostics error."))
            return
        }
        let generation = doctor.accountGeneration
        let reply = await install(
            account,
            steamRoot.path(percentEncoded: false),
            attempt.uuidString,
            { [weak self] update in
                Task { @MainActor [weak self] in
                    guard let self, currentAttempt == attempt else { return }
                    switch update.phase {
                    case .pruning:
                        phase = .pruning
                        progress = nil
                        progressBytes = nil
                    case .connecting, .restarting, .downloading, .verifying:
                        guard case .downloading = phase else { return }
                        progress = update.fraction
                        progressBytes = ProgressBytes(
                            downloaded: update.downloadedBytes,
                            total: (update.totalBytes ?? 0) > 0 ? update.totalBytes : nil
                        )
                    }
                }
            }
        )
        guard currentAttempt == attempt else { return }
        task = nil
        guard !Task.isCancelled else { phase = .idle; progress = nil; currentAttempt = nil; return }

        let result: SteamEngineAssetsResult
        switch reply {
        case let .success(answer):
            result = answer
        case let .failure(failure):
            fail(failure.userFacingReason)
            return
        }
        doctor.noteExecutionReceipt(result.executedBinaryPath)
        if result.outcome != .installed {
            let tail = doctor.redacted(result.diagnosticTail).replacing(#/\r\n|\r|\n/#, with: " ⏎ ")
            let line = "Engine assets install ended \(result.outcome.rawValue): \(tail)"
            if result.outcome == .cancelled {
                Logger.notice(line, category: .workshop)
            } else {
                Logger.warning(line, category: .workshop)
            }
        }
        switch result.outcome {
        case .installed:
            doctor.noteSuccessfulSteamOperation(generation: generation)
            await adoptInstall(result, doctor: doctor, attempt: attempt)
        case .loginRequired:
            doctor.noteOperationReportedLoginRequired(generation: generation)
            fail(String(localized: "Loomscreen's Steam download session isn't connected. Connect your account in Settings › Workshop, then try again.", bundle: .appLanguage, comment: "Steam download blocked because Loomscreen's own Steam session is not signed in; shared by engine-assets and Workshop item downloads."))
        case .notEntitled:
            fail(String(localized: "This Steam account doesn't own Wallpaper Engine, so its assets can't be downloaded.", bundle: .appLanguage, comment: "Engine-assets download blocked: account doesn't own Wallpaper Engine."))
        case .pruneRefused:
            fail(String(localized: "Downloaded Wallpaper Engine, but trimming it to the assets folder failed.", bundle: .appLanguage, comment: "Engine-assets download succeeded but pruning failed."))
        case .timedOut:
            fail(String(localized: "The download timed out. Try again.", bundle: .appLanguage, comment: "Engine-assets download timed out."))
        case .steamCMDUnavailable:
            fail(String(localized: "SteamCMD could not be launched. Open Settings › Workshop › Steam connection to install it or locate an existing copy.", bundle: .appLanguage, comment: "Steam sign-in diagnostic when the bound SteamCMD binary could not run."))
        case .steamUnreachable:
            fail(String(localized: "Couldn't reach Steam while installing Wallpaper Engine.", bundle: .appLanguage, comment: "Engine-assets install failed because Steam could not be reached."))
        case .unrecognized:
            fail(String(localized: "Steam returned an unrecognized response while installing Wallpaper Engine.", bundle: .appLanguage, comment: "Engine-assets install failed with unparsed SteamCMD output."))
        case .refused:
            fail(SteamCMDDoctorService.connectorRefusedMessage)
        case .cancelled:
            fail(String(localized: "Download cancelled.", bundle: .appLanguage, comment: "SteamCMD diagnostic (Doctor) probe label or result message."))
        }
    }

    /// Links an install that is already on disk instead of downloading one.
    /// Returns true when it took over the run.
    private func adoptExistingInstallIfPresent(
        doctor: SteamCMDDoctorService,
        attempt: UUID
    ) -> Bool {
        guard let access = try? doctor.beginWorkdirAccess() else { return false }
        defer { access.end() }
        let installRoot = WPEEngineAssetsLibrary.sharedLibraryInstallRoot(steamRoot: access.url)
        let assets = installRoot.appendingPathComponent("assets", isDirectory: true)
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: assets.path(percentEncoded: false), isDirectory: &isDirectory),
              isDirectory.boolValue,
              let contents = try? FileManager.default.contentsOfDirectory(atPath: assets.path(percentEncoded: false)),
              !contents.isEmpty,
              // Reusing files gives us no installed-build receipt. Looking up
              // Steam's current build cannot identify the version on disk.
              WPEEngineAssetsLibrary.adoptManagedInstall(at: installRoot, buildID: nil)
        else { return false }
        hasManagedInstall = true
        installedBuildID = nil
        updateAvailable = false
        updateCheckOutcome = .notChecked
        WPEEngineAssetsLibrary.shared.refresh()
        guard currentAttempt == attempt else { return true }
        task = nil
        currentAttempt = nil
        phase = .idle
        WorkshopToastCenter.shared.post(
            headline: String(localized: "Wallpaper Engine assets ready", bundle: .appLanguage, comment: "Engine-assets download success toast headline."),
            title: "",
            message: String(localized: "Linked the install already in your Steam library.", bundle: .appLanguage, comment: "Toast when an existing Wallpaper Engine install was linked instead of downloaded."),
            isSuccess: true
        )
        return true
    }

    private func adoptInstall(
        _ result: SteamEngineAssetsResult,
        doctor: SteamCMDDoctorService,
        attempt: UUID
    ) async {
        guard let assetsPath = result.assetsPath else {
            fail(String(localized: "Downloaded Wallpaper Engine, but trimming it to the assets folder failed.", bundle: .appLanguage, comment: "Engine-assets download succeeded but pruning failed."))
            return
        }
        // Bookmark the install root (parent of `assets/`), matching what a
        // manual link stores.
        let installRoot = URL(fileURLWithPath: assetsPath, isDirectory: true).deletingLastPathComponent()
        // Bookmarking the install root below needs the library scope held open.
        guard let access = try? doctor.beginWorkdirAccess() else {
            fail(String(localized: "No Steam Library is authorized.", bundle: .appLanguage, comment: "Workshop diagnostics error."))
            return
        }
        defer { access.end() }
        // A completed download can still lack a version receipt. Never label it
        // up to date just because the content was published successfully.
        let buildID = result.buildID.flatMap {
            $0.isEmpty || $0 == WPEEngineAssetsLibrary.unknownManagedBuildMarker ? nil : $0
        }
        guard WPEEngineAssetsLibrary.adoptManagedInstall(at: installRoot, buildID: buildID) else {
            fail(String(localized: "Installed Wallpaper Engine, but Loomscreen could not keep access to it.", bundle: .appLanguage, comment: "Engine-assets install succeeded but the bookmark could not be created."))
            return
        }
        hasManagedInstall = true
        installedBuildID = buildID
        latestBuildID = buildID
        updateAvailable = buildID == nil
        updateCheckOutcome = buildID.map { .upToDate(buildID: $0) } ?? .unableToCompare
        WPEEngineAssetsLibrary.shared.refresh()
        guard currentAttempt == attempt else { return }
        currentAttempt = nil
        phase = .idle
        WorkshopToastCenter.shared.post(
            headline: String(localized: "Wallpaper Engine assets ready", bundle: .appLanguage, comment: "Engine-assets download success toast headline."),
            title: "",
            message: String(localized: "Wallpaper Engine shared assets are linked and ready for scene wallpapers.", bundle: .appLanguage, comment: "Engine-assets download success toast subtitle."),
            isSuccess: true
        )
    }

    // MARK: - Update check

    func checkForUpdate(using doctor: SteamCMDDoctorService) {
        checkForUpdate(binaryResolvable: (try? doctor.resolveBinaryURL()) != nil)
    }

    func checkForUpdate(
        binaryResolvable: Bool,
        fetchLatestBuildID: @escaping @Sendable (String) async -> Result<SteamEngineBuildLookup, SteamConnectorFailure> = {
            await SteamConnectorClient.latestWallpaperEngineBuildID(operationID: $0)
        }
    ) {
        guard !isBusy, hasManagedInstall else { return }
        // Checked before any state is set: an early exit after `.checking` would
        // leave `isBusy` true forever and dead-lock download/check/remove.
        guard binaryResolvable else { return }
        let attempt = UUID()
        currentAttempt = attempt
        phase = .checking
        updateCheckOutcome = .checking
        task = Task { [weak self] in
            let lookup = await fetchLatestBuildID(attempt.uuidString)
            guard let self, currentAttempt == attempt else { return }
            task = nil
            currentAttempt = nil
            phase = .idle
            latestBuildID = try? lookup.get().buildID
            let outcome = UpdateCheckOutcome.resolve(
                installedBuildID: installedBuildID,
                lookup: lookup
            )
            updateCheckOutcome = outcome
            updateAvailable = switch outcome {
            case .available, .unableToCompare: true
            default: false
            }
            postUpdateCheckToast(outcome)
        }
    }

    // MARK: - Removal

    func remove() {
        guard !isBusy else { return }
        let attempt = UUID()
        currentAttempt = attempt
        phase = .pruning
        task = Task { [weak self] in await self?.performRemove(attempt: attempt) }
    }

    private func performRemove(attempt: UUID) async {
        do {
            try await operationCoordinator.withOperation(.assetsMutation) { [weak self] _ in
                guard let self else { return }
                await commitRemove(attempt: attempt)
            }
        } catch {
            guard currentAttempt == attempt else { return }
            task = nil
            currentAttempt = nil
            // A superseded attempt is not a failure and has nothing to report.
            phase = .idle
        }
    }

    private func commitRemove(attempt: UUID) async {
        guard currentAttempt == attempt else { return }
        // Unlink bookmark/marker only; Steam owns the install files.
        SettingsManager.shared.clearWPEEngineAssetsBookmark()
        SettingsManager.shared.wpeEngineAssetsManagedBuildID = nil
        hasManagedInstall = false
        installedBuildID = nil
        latestBuildID = nil
        updateAvailable = false
        updateCheckOutcome = .notChecked
        WPEEngineAssetsLibrary.shared.refresh()
        guard currentAttempt == attempt else { return }
        task = nil
        currentAttempt = nil
        phase = .idle
    }

    /// `headline` defaults to the download wording because every caller but
    /// the removal path is a download.
    private func fail(_ message: String, headline: String? = nil) {
        currentAttempt = nil
        progress = nil
        progressBytes = nil
        phase = .failed(message)
        WorkshopToastCenter.shared.post(
            headline: headline ?? String(localized: "Download failed", bundle: .appLanguage, comment: "Engine-assets download failure toast headline."),
            title: "",
            message: message,
            isSuccess: false
        )
    }

    private static func managedStateFromDefaults() -> (hasManagedInstall: Bool, installedBuildID: String?) {
        let hasManagedInstall = WPEEngineAssetsLibrary.hasManagedInstall
        guard hasManagedInstall else { return (false, nil) }
        let stored = SettingsManager.shared.wpeEngineAssetsManagedBuildID
        return (
            true,
            stored == WPEEngineAssetsLibrary.unknownManagedBuildMarker ? nil : stored
        )
    }

    private func postUpdateCheckToast(_ outcome: UpdateCheckOutcome) {
        switch outcome {
        case .available:
            WorkshopToastCenter.shared.post(
                headline: String(localized: "Wallpaper Engine update available", bundle: .appLanguage, comment: "Engine-assets update check found an update."),
                title: "",
                message: String(localized: "Click Update to download and relink the latest assets.", bundle: .appLanguage, comment: "Engine-assets update available toast subtitle."),
                isSuccess: true
            )
        case .upToDate:
            WorkshopToastCenter.shared.post(
                headline: String(localized: "Wallpaper Engine assets are up to date", bundle: .appLanguage, comment: "Engine-assets update check success headline."),
                title: "",
                message: String(localized: "No download is needed.", bundle: .appLanguage, comment: "Engine-assets update check up-to-date subtitle."),
                isSuccess: true
            )
        case .unableToCompare:
            WorkshopToastCenter.shared.post(
                headline: String(localized: "Wallpaper Engine assets version unavailable", bundle: .appLanguage, comment: "Engine-assets update check version-unknown headline."),
                title: "",
                message: String(localized: "Wallpaper Engine assets are linked, but their installed version could not be determined. You can keep using them, or choose Update to download the current version.", bundle: .appLanguage, comment: "Engine-assets update check version-unknown subtitle; the files remain usable."),
                isSuccess: true
            )
        case let .checkFailed(reason):
            WorkshopToastCenter.shared.post(
                headline: String(localized: "Couldn't check for updates", bundle: .appLanguage, comment: "Engine-assets update check failure headline."),
                title: "",
                message: reason.reason,
                isSuccess: false
            )
        case .notChecked, .checking:
            break
        }
    }
}

#endif
