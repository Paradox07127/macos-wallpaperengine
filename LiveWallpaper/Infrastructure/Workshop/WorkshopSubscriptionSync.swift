#if !LITE_BUILD
import Foundation
import LiveWallpaperCore
import Observation

@MainActor
@Observable
final class WorkshopSubscriptionSync {
    enum Phase: Equatable {
        case idle
        case checking
        case ready(missing: [UInt64])
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    /// Workshop titles for the missing ids, where the keyless metadata lookup
    /// answered. Absent means the sheet shows the id.
    private(set) var titles: [UInt64: String] = [:]
    /// Missing ids whose metadata carries Steam's Application tag.
    private var applicationIDs: Set<UInt64> = []
    private var metadataSettledIDs: Set<UInt64> = []
    /// The failure is "sign in first", which the sheet can offer to fix rather
    /// than only describe.
    private(set) var requiresSignIn = false
    /// The failure is the Steam library grant, which the sheet can offer to choose again.
    private(set) var requiresLibraryAccess = false
    var selection: Set<UInt64> = []
    /// Ids this sync sent to download, kept so their rows and cancel survive a check that no longer lists them.
    private var submitted: [UInt64] = []
    private var checkRound = 0

    @ObservationIgnored private let fetchMetadata: @MainActor ([UInt64]) async -> [UInt64: Result<SteamWorkshopMetadata, SteamWorkshopMetadataError>]
    @ObservationIgnored private let downloads: WorkshopDownloadCoordinator
    @ObservationIgnored private let queue: WorkshopDownloadQueue
    @ObservationIgnored private let listSubscriptions: @MainActor (String) async -> Result<SteamSubscribedItemsResult, SteamConnectorFailure>

    private static let metadataFetchBatchSize = 50

    convenience init(metadataService: SteamWorkshopMetadataService = SteamWorkshopMetadataService()) {
        self.init(
            fetchMetadata: { await metadataService.fetch(publishedFileIDs: $0) },
            downloads: .shared,
            queue: .shared,
            listSubscriptions: { await SteamConnectorClient.listSubscribedWorkshopItems(accountName: $0) }
        )
    }

    init(
        fetchMetadata: @escaping @MainActor ([UInt64]) async -> [UInt64: Result<SteamWorkshopMetadata, SteamWorkshopMetadataError>],
        downloads: WorkshopDownloadCoordinator,
        queue: WorkshopDownloadQueue,
        listSubscriptions: @escaping @MainActor (String) async -> Result<SteamSubscribedItemsResult, SteamConnectorFailure>
    ) {
        self.fetchMetadata = fetchMetadata
        self.downloads = downloads
        self.queue = queue
        self.listSubscriptions = listSubscriptions
    }

    func refresh(using doctor: SteamCMDDoctorService) async {
        guard let account = doctor.username else {
            fail(String(
                localized: "Choose a Steam account before checking your subscriptions.",
                bundle: .appLanguage, comment: "Subscription sync error when no Steam account is selected."
            ), requiresSignIn: true)
            return
        }
        checkRound += 1
        let round = checkRound
        phase = .checking
        titles = [:]
        applicationIDs = []
        metadataSettledIDs = []
        requiresSignIn = false
        requiresLibraryAccess = false
        submitted.removeAll { !isActive($0) }

        // Without the library grant every subscription would read as missing.
        guard let access = try? doctor.beginWorkdirAccess() else {
            fail(String(
                localized: "Authorize your Steam library folder before checking your subscriptions.",
                bundle: .appLanguage, comment: "Subscription sync error when the Steam library folder is not authorized."
            ), requiresLibraryAccess: true)
            return
        }
        defer { access.end() }
        let result: SteamSubscribedItemsResult
        let listing = await listSubscriptions(account)
        guard round == checkRound else { return }
        switch listing {
        case let .success(listing):
            result = listing
        case let .failure(failure):
            fail(failure.userFacingReason)
            return
        }

        switch result.outcome {
        case .listed:
            // Read after the listing: the SteamCMD run behind it can install items.
            guard let installed = installedWorkshopIDs(in: access.url) else {
                fail(String(
                    localized: "The Workshop folder in your Steam library could not be read. Authorize your Steam library folder again, then check your subscriptions.",
                    bundle: .appLanguage, comment: "Subscription sync error when the Workshop content folder exists but cannot be read."
                ), requiresLibraryAccess: true)
                return
            }
            let missing = result.workshopIDs.compactMap(UInt64.init).filter { !installed.contains($0) }
            for itemID in missing where !isActive(itemID) {
                downloads.forgetSettledPhase(itemID)
            }
            phase = .ready(missing: missing)
            selection = Set(missing)
            await loadTitles(for: missing, round: round)
        case .loginRequired:
            fail(String(
                localized: "Sign in to Steam to read your subscriptions.",
                bundle: .appLanguage, comment: "Subscription sync error when SteamCMD has no cached credentials."
            ), requiresSignIn: true)
        case .steamUnreachable:
            fail(String(
                localized: "Steam could not be reached. Check your connection and try again.",
                bundle: .appLanguage, comment: "Subscription sync error when SteamCMD could not connect to Steam."
            ))
        case .steamCMDUnavailable:
            fail(String(
                localized: "SteamCMD could not be launched. Open Settings › Workshop › Steam connection to install it or locate an existing copy.",
                bundle: .appLanguage, comment: "Steam sign-in diagnostic when the bound SteamCMD binary could not run."
            ))
        case .timedOut:
            fail(String(
                localized: "Reading your subscriptions took too long and was stopped.",
                bundle: .appLanguage, comment: "Subscription sync error when the SteamCMD run timed out."
            ))
        case .refused:
            fail(SteamCMDDoctorService.connectorRefusedMessage)
        case .cancelled:
            fail(String(
                localized: "Reading your subscriptions was cancelled.",
                bundle: .appLanguage, comment: "Subscription sync error when the SteamCMD run was cancelled before it finished."
            ))
        case .unrecognized:
            fail(result.diagnosticTail)
        }
    }

    /// Selected missing items that a press of Download would still send.
    func downloadableSelection() -> [UInt64] {
        missing.filter { selection.contains($0) && metadataSettledIDs.contains($0) && !isActive($0) }
    }

    /// The latest check's missing items, then submitted ones still downloading that it did not list.
    var rows: [UInt64] {
        let listed = missing
        return listed + submitted.filter { !listed.contains($0) && isActive($0) }
    }

    var hasActiveDownloads: Bool {
        rows.contains(where: isActive)
    }

    func downloadSelected(using doctor: any WorkshopItemDownloading) {
        let itemIDs = downloadableSelection()
        submitted += itemIDs.filter { !submitted.contains($0) }
        // Fails at once without SteamCMD, so the row shows the reason as a failed download.
        for itemID in itemIDs where applicationIDs.contains(itemID) {
            downloads.download(itemID: itemID, title: title(for: itemID), using: doctor, isApplication: true)
        }
        // download() approves only a local copy, so a Steam holder passed as `replacing:` still refuses.
        queue.enqueue(itemIDs.filter { !applicationIDs.contains($0) }.map {
            WorkshopDownloadQueue.Request(itemID: $0, title: title(for: $0), replacesLocalCopy: true, doctor: doctor)
        })
    }

    func cancelDownloads() {
        for itemID in rows {
            queue.cancel(itemID)
        }
    }

    func title(for itemID: UInt64) -> String {
        titles[itemID] ?? String(itemID)
    }

    // MARK: - Helpers

    private var missing: [UInt64] {
        if case let .ready(missing) = phase {
            missing
        } else {
            []
        }
    }

    private func isActive(_ itemID: UInt64) -> Bool {
        queue.isQueued(itemID) || downloads.isBusy(itemID)
    }

    private func fail(_ reason: String, requiresSignIn: Bool = false, requiresLibraryAccess: Bool = false) {
        self.requiresSignIn = requiresSignIn
        self.requiresLibraryAccess = requiresLibraryAccess
        phase = .failed(reason)
    }

    /// nil = the content folder exists but could not be read, so nothing is known about what is installed.
    /// `steamRoot` must be read while its `WorkdirAccess` is held.
    private func installedWorkshopIDs(in steamRoot: URL) -> Set<UInt64>? {
        let content = SteamLibraryPaths.workshopContentRoot(steamRoot: steamRoot)
        do {
            let entries = try FileManager.default.contentsOfDirectory(atPath: content.path(percentEncoded: false))
            return Set(entries.compactMap(UInt64.init))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch {
            return nil
        }
    }

    /// Titles from the keyless batch endpoint in ≤50 chunks. Failures are silent: an id is a usable label.
    private func loadTitles(for ids: [UInt64], round: Int) async {
        var start = 0
        while start < ids.count, !Task.isCancelled {
            let end = min(start + Self.metadataFetchBatchSize, ids.count)
            let chunk = Array(ids[start ..< end])
            start = end
            let results = await fetchMetadata(chunk)
            guard round == checkRound else { return }
            metadataSettledIDs.formUnion(chunk)
            for (id, result) in results {
                guard case let .success(metadata) = result else { continue }
                if WorkshopQueryItem.isApplication(tags: metadata.tags) {
                    applicationIDs.insert(id)
                }
                if !metadata.title.isEmpty {
                    titles[id] = metadata.title
                }
            }
        }
    }
}
#endif
