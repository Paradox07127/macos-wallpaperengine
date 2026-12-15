#if !LITE_BUILD
import Foundation
import LiveWallpaperCore
import Observation

@MainActor
@Observable
final class WorkshopFolderImportCoordinator {
    static let shared = WorkshopFolderImportCoordinator()

    struct Progress: Equatable {
        /// The batch's folder names, joined for display.
        let title: String
        /// Projects tried so far, imported or not.
        var completed: Int
        let total: Int
    }

    private enum Importer { case folders, downloadScan }

    /// The acf ids the last completed prune read, and the identity of the library it read them from.
    struct SteamPruneBaseline: Codable, Equatable, Sendable {
        let libraryIdentity: String
        let listedIDs: [String]
    }

    /// One readable survey of the Steam library.
    struct SteamDeletedSurvey: Sendable {
        let deleted: [WPEHistoryEntry]
        /// nil when the library's identity can't be read; the baseline then stays as it was.
        let baseline: SteamPruneBaseline?
    }

    /// Runs off the main actor with `steamRoot`'s access open; `entriesSteamDeleted` unless a test injects one.
    typealias SteamDeletedSurveying = @Sendable (
        _ entries: [WPEHistoryEntry], _ steamRoot: URL, _ baseline: SteamPruneBaseline?, _ identity: String?
    ) async -> SteamDeletedSurvey?

    static let pruneBaselineKey = "loomscreen.workshop.prune.acfBaseline"

    /// Which entry is writing history, presets and tombstones; nil when idle. One slot for both entries.
    private var importer: Importer?
    #if DEBUG
    /// True from a folder request until the last queued batch ends, including while it waits for the download scan.
    var isImporting: Bool {
        importer == .folders || !pendingFolders.isEmpty
    }
    #endif

    /// The batch being imported, once its projects are counted; nil otherwise.
    private(set) var progress: Progress?
    @ObservationIgnored var onLocalLibraryImported: (@MainActor (Int) -> Void)?

    /// Requests made while an import runs, each imported as its own batch in arrival order.
    private var pendingFolders: [[URL]] = []
    @ObservationIgnored private var importTask: Task<Void, Never>?
    private var isTerminated = false
    @ObservationIgnored private let importService: WallpaperEngineImportService
    @ObservationIgnored private let settings: SettingsManager
    @ObservationIgnored private let discoverFolders: @Sendable (URL) -> [URL]?
    @ObservationIgnored private let toastCenter: WorkshopToastCenter
    @ObservationIgnored private let repositoryCoordinator: WorkshopRepositoryCoordinator
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let surveySteamDeleted: SteamDeletedSurveying
    /// Ids whose scan conflict was already shown this launch; the scan reruns on later Workshop visits.
    @ObservationIgnored private var reportedScanConflictIDs: Set<String> = []

    /// What a download scan saw, so a Workshop visit can tell whether anything changed since.
    private struct DownloadScanMark: Equatable {
        struct HistoryEntry: Hashable {
            let workshopID: String
            let importedAt: Date
        }

        /// Item folder name to modification date, read before the scan.
        let contentRoot: [String: Date]
        /// The history after the scan, so its own imports don't count as a change.
        let history: Set<HistoryEntry>
    }

    /// nil until a scan runs to the end; a cancelled or terminated scan leaves it as it was.
    @ObservationIgnored private var lastCompletedScan: DownloadScanMark?
    /// One Steam-deleted pass at a time; one that starts while another surveys is skipped.
    @ObservationIgnored private var isPruning = false

    /// Drops one history entry Steam deleted, without a delete tombstone; true when it was removed.
    @ObservationIgnored var removeVanishedImport: @MainActor (WPEHistoryEntry) -> Bool

    init(
        importService: WallpaperEngineImportService = WallpaperEngineImportService(),
        settings: SettingsManager = .shared,
        discoverFolders: (@Sendable (URL) -> [URL]?)? = nil,
        toastCenter: WorkshopToastCenter = .shared,
        repositoryCoordinator: WorkshopRepositoryCoordinator = .shared,
        defaults: UserDefaults = .appScoped(),
        removeVanishedImport: (@MainActor (WPEHistoryEntry) -> Bool)? = nil,
        surveySteamDeleted: SteamDeletedSurveying? = nil
    ) {
        self.removeVanishedImport = removeVanishedImport ?? { _ in false }
        self.surveySteamDeleted = surveySteamDeleted ?? {
            Self.entriesSteamDeleted($0, steamRoot: $1, baseline: $2, identity: $3)
        }
        self.importService = importService
        self.discoverFolders = discoverFolders ?? Self.discoverProjectFolders
        self.toastCenter = toastCenter
        self.repositoryCoordinator = repositoryCoordinator
        self.defaults = defaults
        self.settings = settings
    }

    var steamPruneBaseline: SteamPruneBaseline? {
        defaults.data(forKey: Self.pruneBaselineKey).flatMap { try? JSONDecoder().decode(SteamPruneBaseline.self, from: $0) }
    }

    /// One pass for every folder: a request made while another import or the download scan runs waits for it.
    func importProjects(from folders: [URL]) {
        guard !isTerminated else { return }
        guard importer == nil else {
            pendingFolders.append(folders)
            return
        }
        importer = .folders
        importTask = Task { [weak self] in
            guard let self else { return }
            await importQueue(startingWith: folders)
            importTask = nil
        }
    }

    func shutdown() {
        isTerminated = true
        pendingFolders.removeAll()
        importTask?.cancel()
        progress = nil
    }

    private var allowsImport: Bool {
        !isTerminated && !Task.isCancelled
    }

    private func importQueue(startingWith folders: [URL]) async {
        var next: [URL]? = folders
        while let batch = next, allowsImport {
            await importAll(from: batch)
            next = pendingFolders.isEmpty ? nil : pendingFolders.removeFirst()
        }
        importer = nil
    }

    private func importAll(from folders: [URL]) async {
        let scoped = folders.filter { $0.startAccessingSecurityScopedResource() }
        defer {
            for folder in scoped {
                folder.stopAccessingSecurityScopedResource()
            }
        }

        let title = ListFormatter.localizedString(byJoining: folders.map(\.lastPathComponent))
        let discoverFolders = discoverFolders
        let discovery = Task.detached(priority: .utility) { @Sendable in
            var projectFolders: [URL] = []
            var unreadableFolders = 0
            for folder in folders {
                guard !Task.isCancelled else { break }
                if let found = discoverFolders(folder) {
                    projectFolders += found
                } else {
                    unreadableFolders += 1
                }
            }
            return (projectFolders, unreadableFolders)
        }
        let (projectFolders, unreadableFolders) = await withTaskCancellationHandler {
            await discovery.value
        } onCancel: {
            discovery.cancel()
        }
        guard allowsImport else { return }
        if unreadableFolders == folders.count {
            toastCenter.post(
                headline: String(localized: "Import failed", bundle: .appLanguage, comment: "Folder import failure toast headline."),
                title: title,
                message: String(localized: "That folder couldn't be read.", bundle: .appLanguage, comment: "Folder import failure: the chosen folder could not be enumerated."),
                isSuccess: false
            )
            return
        }
        guard !projectFolders.isEmpty else {
            toastCenter.post(
                headline: String(localized: "Import failed", bundle: .appLanguage, comment: "Folder import failure toast headline."),
                title: title,
                message: String(localized: "No Wallpaper Engine projects were found in that folder.", bundle: .appLanguage, comment: "Folder import failure: the chosen folder had no project.json."),
                isSuccess: false
            )
            return
        }

        var imported = 0
        var rejected = 0
        var unreadable = unreadableFolders
        var conflictTitles: [String] = []
        var wallpaperEntries = 0
        progress = Progress(title: title, completed: 0, total: projectFolders.count)
        for projectFolder in projectFolders {
            guard allowsImport else { return }
            let outcome = await importOne(projectFolder, deliberate: true, onWallpaperImported: { wallpaperEntries += 1 })
            guard allowsImport else { return }
            switch outcome {
            case .imported: imported += 1
            case .rejected: rejected += 1
            case .unreadable: unreadable += 1
            case let .conflict(title): conflictTitles.append(title)
            }
            progress?.completed += 1
        }

        progress = nil
        emitSummary(title: title, imported: imported, rejected: rejected, unreadable: unreadable, conflictTitles: conflictTitles)
        onLocalLibraryImported?(wallpaperEntries)
    }

    /// The download scan for launch and re-authorization: it needs a usable library grant, not SteamCMD.
    func ingestBoundLibraryDownloads(using doctor: SteamCMDDoctorService) async {
        guard (try? doctor.resolveWorkdirURL()) != nil else { return }
        await scanDownloads(using: doctor, contentRoot: downloadedItemDates(using: doctor))
    }

    /// The Workshop page's scan; skips the import pass while the content root and history match the last completed scan.
    func ingestExistingDownloads(using doctor: SteamCMDDoctorService) async {
        guard allowsImport, importer == nil else { return }
        let contentRoot = await downloadedItemDates(using: doctor)
        if let contentRoot, lastCompletedScan == DownloadScanMark(contentRoot: contentRoot, history: historyMark()) {
            // The scan's Steam-deleted pass still runs: it also advances the prune baseline.
            await pruneSteamDeletedImports(using: doctor)
            return
        }
        await scanDownloads(using: doctor, contentRoot: contentRoot)
    }

    /// Skipped, not queued, while anything else imports: the scan reruns on a later Workshop visit.
    private func scanDownloads(using doctor: SteamCMDDoctorService, contentRoot: [String: Date]?) async {
        guard allowsImport, importer == nil else { return }
        importer = .downloadScan
        defer {
            importer = nil
            if !isTerminated, !pendingFolders.isEmpty {
                importProjects(from: pendingFolders.removeFirst())
            }
        }

        let settings = settings.loadGlobalSettings()
        // Re-import when the stored source bookmark no longer resolves.
        var known = Set<String>()
        var staleIDs = Set<String>()
        var staleSteamEntries: [WPEHistoryEntry] = []
        // Every check in this scan shares one resolve per entry: each resolve is a ScopedBookmarkAgent request.
        let folders = self.settings.sourceFolderPaths()
        for entry in settings.recentWPEImports {
            if folders.path(of: entry) != nil {
                known.insert(entry.origin.workshopID)
            } else {
                staleIDs.insert(entry.origin.workshopID)
                if entry.origin.steamFolderItemID != nil {
                    staleSteamEntries.append(entry)
                }
            }
        }
        // Skip items the user explicitly deleted so a still-present Steam item
        // does not silently reappear after removal from the Loomscreen library.
        known.formUnion(settings.deletedWorkshopIDs)
        // A registered preset leaves no history entry; without this the scan would re-register every downloaded preset, overwriting a local rename and restamping createdAt.
        known.formUnion(settings.scenePresets.values.compactMap {
            if case .workshop(let workshopID) = $0.source { return workshopID }
            return nil
        })
        var added = 0
        var repaired = 0
        var conflicts = 0
        // A read failure may be transient, so such a scan never lets a later visit skip.
        var unreadable = 0

        await doctor.enumerateDownloadedItemFolders { [weak self] folder in
            guard let self, allowsImport else { return }
            let id = folder.lastPathComponent
            guard !known.contains(id) else {
                guard !settings.deletedWorkshopIDs.contains(id),
                      let existing = self.settings.conflictingWPEImport(workshopID: id, sourceFolder: folder, folders: folders) else { return }
                let outcome: ProjectImportOutcome = existing.origin.steamFolderItemID == nil
                    ? await importOne(folder, deliberate: false, supersedesLocalCopy: true, folders: folders)
                    : .conflict(title: existing.origin.title)
                switch outcome {
                case .imported:
                    added += 1
                case .conflict:
                    if reportedScanConflictIDs.insert(id).inserted {
                        conflicts += 1
                    }
                case .unreadable:
                    unreadable += 1
                case .rejected:
                    break
                }
                return
            }
            let isRelink = staleIDs.contains(id)
            switch await importOne(folder, deliberate: false, preservesHistory: isRelink, folders: folders) {
            case .imported:
                if isRelink {
                    repaired += 1
                } else {
                    added += 1
                }
                known.insert(id)
            case .conflict:
                if reportedScanConflictIDs.insert(id).inserted {
                    conflicts += 1
                }
            case .unreadable:
                unreadable += 1
            case .rejected:
                break
            }
        }
        await removeSteamDeleted(staleSteamEntries, using: doctor)

        guard allowsImport else { return }
        if let contentRoot, unreadable == 0 {
            lastCompletedScan = DownloadScanMark(contentRoot: contentRoot, history: historyMark())
        }
        guard added > 0 || repaired > 0 || conflicts > 0 else { return }
        toastCenter.post(
            headline: String(localized: "Library synced", bundle: .appLanguage, comment: "Toast headline after auto-importing existing SteamCMD downloads."),
            title: String(localized: "SteamCMD downloads", bundle: .appLanguage, comment: "Toast subject for the SteamCMD download sync."),
            message: Self.syncSummary(added: added, repaired: repaired, conflicts: conflicts),
            isSuccess: true
        )
    }

    /// Item folder name to modification date under the bound library's content root; nil when it can't be listed.
    private func downloadedItemDates(using doctor: SteamCMDDoctorService) async -> [String: Date]? {
        guard let access = try? doctor.beginWorkdirAccess() else { return nil }
        defer { access.end() }
        let contentRoot = SteamLibraryPaths.workshopContentRoot(steamRoot: access.url)
        return await Task.detached(priority: .utility) { () -> [String: Date]? in
            let key = URLResourceKey.contentModificationDateKey
            guard let items = try? FileManager().contentsOfDirectory(
                at: contentRoot, includingPropertiesForKeys: [key], options: [.skipsHiddenFiles]
            ) else { return nil }
            return Dictionary(items.map { item in
                (item.lastPathComponent, (try? item.resourceValues(forKeys: [key]).contentModificationDate) ?? .distantPast)
            }, uniquingKeysWith: { first, _ in first })
        }.value
    }

    private func historyMark() -> Set<DownloadScanMark.HistoryEntry> {
        Set(settings.loadGlobalSettings().recentWPEImports.map {
            DownloadScanMark.HistoryEntry(workshopID: $0.origin.workshopID, importedAt: $0.importedAt)
        })
    }

    /// Drops the Steam entries Steam deleted, importing nothing; SteamCMD removes unsubscribed items whenever it logs in.
    func pruneSteamDeletedImports(using doctor: SteamCMDDoctorService) async {
        let candidates = settings.loadGlobalSettings().recentWPEImports.filter { $0.origin.steamFolderItemID != nil }
        await removeSteamDeleted(candidates, using: doctor)
    }

    /// Ignores task cancellation: a cancelled download's SteamCMD run still deleted items.
    private func removeSteamDeleted(_ candidates: [WPEHistoryEntry], using doctor: SteamCMDDoctorService) async {
        // Skips the whole pass while any item mutates: one SteamCMD login touches several items, and the hook reruns after it.
        guard !isTerminated, !isPruning, !repositoryCoordinator.hasActiveMutations,
              let access = try? doctor.beginWorkdirAccess() else { return }
        isPruning = true
        defer {
            isPruning = false
            access.end()
        }
        let steamRoot = access.url
        let baseline = steamPruneBaseline
        let epoch = repositoryCoordinator.mutationEpoch
        let survey = await Task.detached(priority: .utility) { [surveySteamDeleted] in
            await surveySteamDeleted(candidates, steamRoot, baseline, Self.libraryIdentity(of: steamRoot))
        }.value
        // The survey ran off the main actor; any mutation or history change since then voids it, even one already finished.
        let history = settings.loadGlobalSettings().recentWPEImports
        guard let survey, !isTerminated, repositoryCoordinator.mutationEpoch == epoch,
              survey.deleted.allSatisfy({ entry in
                  history.contains {
                      $0.origin.workshopID == entry.origin.workshopID && $0.importedAt == entry.importedAt
                          && $0.origin.sourceFolderBookmark == entry.origin.sourceFolderBookmark
                  }
              }),
              // Steam or Finder can bring a source back during the survey without bumping the epoch.
              survey.deleted.isEmpty || Self.entriesSteamDeleted(
                  survey.deleted, steamRoot: steamRoot, baseline: baseline, identity: Self.libraryIdentity(of: steamRoot)
              )?.deleted.count == survey.deleted.count
        else { return }
        var removed = 0
        var unremoved: Set<String> = []
        for entry in survey.deleted {
            if removeVanishedImport(entry) {
                removed += 1
            } else if let id = entry.origin.steamFolderItemID {
                unremoved.insert(id)
            }
        }
        // Advanced only here: a skipped or voided pass, or a failed removal, must leave what it missed to the next one.
        if let next = survey.baseline, let data = try? JSONEncoder().encode(SteamPruneBaseline(
            libraryIdentity: next.libraryIdentity, listedIDs: Set(next.listedIDs).union(unremoved).sorted()
        )) {
            defaults.set(data, forKey: Self.pruneBaselineKey)
        }
        if removed > 0 {
            Logger.notice("Removed \(removed) library entries whose Steam Workshop items Steam deleted", category: .workshop)
        }
    }

    nonisolated static func syncSummary(added: Int, repaired: Int, conflicts: Int = 0) -> String {
        var parts: [String] = []
        if added > 0 {
            parts.append(String(localized: "added \(added)", bundle: .appLanguage, comment: "Library-sync summary fragment. Placeholder is the number of newly imported wallpapers."))
        }
        if repaired > 0 {
            parts.append(String(localized: "relinked \(repaired)", bundle: .appLanguage, comment: "Library-sync summary fragment. Placeholder is the number of wallpapers whose broken folder access was restored."))
        }
        if conflicts > 0 {
            parts.append(String(localized: "\(conflicts) skipped: already in library from another folder", bundle: .appLanguage, locale: AppLanguagePreference.current.locale, comment: "Library-sync summary fragment. Placeholder is the number of downloaded items whose Workshop id the library already holds from a different folder."))
        }
        return ListFormatter.localizedString(byJoining: parts)
    }

    /// Cheap liveness probe for a stored import: the source bookmark must still
    /// resolve *and* point at a folder that exists.
    static func originResolves(_ origin: WPEOrigin) -> Bool {
        guard case .success(let resolved) = SecurityScopedBookmarkResolver.shared.resolve(
            origin.sourceFolderBookmark,
            target: .transient
        ) else { return false }
        return SecurityScopedBookmarkResolver.withScopedAccess(resolved.url) { _ in
            FileManager.default.fileExists(atPath: resolved.url.path(percentEncoded: false))
        }
    }

    /// Entries whose folder is missing from the content root listing, unlisted by the acf though `baseline` listed them for this same
    /// `identity`, and whose bookmark reports its folder gone; nil when the content root can't be listed or the acf can't be read.
    /// Needs `steamRoot`'s access open. The app's own delete keeps the acf entry, so an unlisted id means Steam removed the item.
    nonisolated static func entriesSteamDeleted(
        _ entries: [WPEHistoryEntry],
        steamRoot: URL,
        baseline: SteamPruneBaseline?,
        identity: String?,
        resolver: SecurityScopedBookmarkResolver = .shared
    ) -> SteamDeletedSurvey? {
        let contentRoot = SteamLibraryPaths.workshopContentRoot(steamRoot: steamRoot)
        let acf = steamRoot.appendingPathComponent(
            "steamapps/workshop/appworkshop_\(SteamLibraryPaths.wallpaperEngineAppID).acf",
            isDirectory: false
        )
        guard let listing = try? FileManager().contentsOfDirectory(atPath: contentRoot.path(percentEncoded: false)),
              let text = try? String(contentsOf: acf, encoding: .utf8),
              let installed = SteamWorkshopManifest.installedIDs(fromACF: text)
        else { return nil }
        let listedBefore: Set<String> = if let baseline, baseline.libraryIdentity == identity {
            Set(baseline.listedIDs)
        } else {
            []
        }
        let present = Set(listing)
        let canonicalContentRoot = contentRoot.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        let deleted = entries.filter { entry in
            // The stored path, read without resolving the bookmark.
            guard let path = URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: entry.origin.sourceFolderBookmark)?.path
            else { return false }
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            let parent = folder.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
            // Resolved last so only these few entries cost a ScopedBookmarkAgent request.
            return !installed.contains(folder.lastPathComponent)
                && listedBefore.contains(folder.lastPathComponent)
                && parent.path(percentEncoded: false) == canonicalContentRoot
                && !present.contains(folder.lastPathComponent)
                && sourceFolderConfirmedMissing(entry.origin, resolver: resolver)
        }
        return SteamDeletedSurvey(
            deleted: deleted,
            baseline: identity.map { SteamPruneBaseline(libraryIdentity: $0, listedIDs: installed.sorted()) }
        )
    }

    /// The library folder's volume and file id; a folder rebuilt at the same path gets a new one. nil when either can't be read.
    nonisolated static func libraryIdentity(of steamRoot: URL) -> String? {
        guard let values = try? steamRoot.resourceValues(forKeys: [.volumeUUIDStringKey, .fileIdentifierKey]),
              let volume = values.volumeUUIDString,
              let file = values.fileIdentifier
        else { return nil }
        return "\(volume):\(file)"
    }

    /// True only when resolving the bookmark reports its folder gone; a folder it finds anywhere, or can't reach, is not.
    private nonisolated static func sourceFolderConfirmedMissing(_ origin: WPEOrigin, resolver: SecurityScopedBookmarkResolver) -> Bool {
        do {
            _ = try resolver.resolveData(origin.sourceFolderBookmark)
            return false
        } catch {
            let error = error as NSError
            return error.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code)
        }
    }

    /// Why one project did not come in. A Bool would make the summary call every failure unsupported, including an unreadable project.json.
    enum ProjectImportOutcome: Equatable, Sendable {
        case imported
        /// Read fine, but not something this app can show.
        case rejected
        /// Could not be read — a damaged project, a permission fault.
        case unreadable
        /// Not imported: another folder already holds this Workshop id in the library. `title` is that entry's.
        case conflict(title: String)
    }

    /// Record history entry; deliberate=true lifts delete tombstones (auto-scan does not).
    private func importOne(
        _ projectFolder: URL,
        deliberate: Bool,
        preservesHistory: Bool = false,
        supersedesLocalCopy: Bool = false,
        folders: WPESourceFolderPaths? = nil,
        onWallpaperImported: (@MainActor () -> Void)? = nil
    ) async -> ProjectImportOutcome {
        guard allowsImport else { return .unreadable }
        if let project = try? WallpaperEngineProject.read(from: projectFolder),
           let existing = settings.conflictingWPEImport(workshopID: project.workshopID, sourceFolder: projectFolder, folders: folders),
           !(supersedesLocalCopy && existing.origin.steamFolderItemID == nil) {
            Logger.info("Skipped a project whose Workshop id is already in the library from another folder", category: .workshop)
            return .conflict(title: existing.origin.title)
        }
        do {
            let result = try await importService.importProject(folder: projectFolder)
            guard allowsImport else { return .unreadable }
            switch result {
            case .ready(_, let origin), .unsupported(let origin):
                settings.recordWPEImport(
                    WPEHistoryEntry(origin: origin, importedAt: Date(), lastUsedAt: nil),
                    clearsDeleteTombstone: deliberate,
                    preservesHistory: preservesHistory
                )
                onWallpaperImported?()
                return .imported
            case let .workshopPreset(preset):
                await settings.registerScenePreset(
                    preset,
                    clearsDeleteTombstone: deliberate
                )
                return .imported
            case let .sceneFailure(cause, _, _):
                Logger.warning("Failed to read a scene during import: \(cause.reason)", category: .workshop)
                return .unreadable
            case let .rejected(reason):
                Logger.info("Skipped a project during import: \(reason)", category: .workshop)
                return .rejected
            }
        } catch {
            Logger.info("Failed to read a project during import: \(error.localizedDescription)", category: .workshop)
            return .unreadable
        }
    }

    private func emitSummary(title: String, imported: Int, rejected: Int, unreadable: Int, conflictTitles: [String]) {
        let conflictNote = conflictTitles.isEmpty ? nil : String(localized: "\(conflictTitles.count) skipped: already in your library from another folder.", bundle: .appLanguage, locale: AppLanguagePreference.current.locale, comment: "Folder import summary sentence appended after the linked/skipped counts. Placeholder is the number of projects whose Workshop id the library already holds from a different folder.")
        guard imported > 0 else {
            // One word here would make a folder of damaged projects read as a folder of the wrong kind of file.
            let failure = unreadable > 0 && rejected == 0
                ? String(localized: "None of the projects in that folder could be read.", bundle: .appLanguage, comment: "Folder import failure: every discovered project failed to read.")
                : String(localized: "None of the projects in that folder could be imported.", bundle: .appLanguage, comment: "Folder import failure: every discovered project was rejected.")
            let message = if conflictTitles.count == 1, rejected == 0, unreadable == 0 {
                String(localized: "\(conflictTitles[0]) is already in your library from another folder.", bundle: .appLanguage, comment: "Folder import failure: the one chosen project has a Workshop id the library already holds from a different folder. Placeholder is the title of the wallpaper already in the library.")
            } else {
                [failure, conflictNote].compactMap(\.self).joined(separator: " ")
            }
            toastCenter.post(
                headline: String(localized: "Import failed", bundle: .appLanguage, comment: "Folder import failure toast headline."),
                title: title,
                message: message,
                isSuccess: false
            )
            return
        }

        let counts = if rejected > 0, unreadable > 0 {
            String(localized: "Linked \(imported), skipped \(rejected), \(unreadable) unreadable.", bundle: .appLanguage, comment: "Folder-link success summary. Placeholders are the linked, skipped and unreadable counts.")
        } else if unreadable > 0 {
            String(localized: "Linked \(imported), \(unreadable) couldn't be read.", bundle: .appLanguage, comment: "Folder-link success summary with unreadable projects. Placeholders are the linked and unreadable counts.")
        } else if rejected > 0 {
            String(localized: "Linked \(imported), skipped \(rejected).", bundle: .appLanguage, comment: "Folder-link success summary with skipped count. Placeholders are linked and skipped counts.")
        } else {
            String(localized: "Linked \(imported) project folders to your library.", bundle: .appLanguage, locale: AppLanguagePreference.current.locale, comment: "Folder-link success summary. Placeholder is the linked project count; source folders remain in place.")
        }
        toastCenter.post(
            headline: String(localized: "Linked", bundle: .appLanguage, comment: "Folder-link success toast headline."),
            title: title,
            message: [counts, conflictNote].compactMap(\.self).joined(separator: " "),
            isSuccess: true
        )
    }

    /// nil when the folder could not be read at all — different from a folder that holds no projects.
    private nonisolated static func discoverProjectFolders(in root: URL) -> [URL]? {
        guard !Task.isCancelled else { return [] }
        let fileManager = FileManager()
        if fileManager.fileExists(atPath: root.appendingPathComponent("project.json").path) {
            return [root]
        }

        let children: [URL]
        do {
            children = try fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            )
        } catch {
            Logger.info("Could not read the chosen import folder: \(error.localizedDescription)", category: .workshop)
            return nil
        }

        var projects: [URL] = []
        for child in children {
            guard !Task.isCancelled else { break }
            let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir, fileManager.fileExists(atPath: child.appendingPathComponent("project.json").path) {
                projects.append(child)
            }
        }
        return projects
    }
}
#endif
