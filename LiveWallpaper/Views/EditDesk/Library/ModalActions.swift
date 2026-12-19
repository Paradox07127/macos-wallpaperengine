import AppKit
import LiveWallpaperCore

@MainActor
final class ModalActions {
    struct Display {
        let id: CGDirectDisplayID
        let name: String
        let frame: CGRect
    }

    @MainActor
    struct Inputs {
        var item: @MainActor (String) -> LibraryItem? = { _ in nil }
        var displays: @MainActor () -> [Display] = { [] }
        #if !LITE_BUILD
        var installedLibrary = InstalledLibraryModel()
        var localInfo: @MainActor (WPEHistoryEntry) async -> LocalProjectInfo? = { await loadWPELocalProjectInfo(for: $0) }
        var phase: @MainActor (UInt64) -> WorkshopDownloadCoordinator.DownloadPhase = { _ in .idle }
        var progress: @MainActor (UInt64) -> Double? = { _ in nil }
        var progressBytes: @MainActor (UInt64) -> WorkshopDownloadCoordinator.DownloadProgressBytes? = { _ in nil }
        var fetchingDependencies: @MainActor (UInt64) -> Bool = { _ in false }
        var update: @MainActor (WPEHistoryEntry) -> Void = { _ in }
        var cancelUpdate: @MainActor (UInt64) -> Void = { _ in }
        var deleteInstalled: @MainActor (WPEHistoryEntry, InstalledLibraryModel) -> Void = { _, _ in }
        /// The video a Workshop row plays when its project is one; its still is a frame of that file.
        var workshopVideo: @MainActor (LibraryItem) async -> WallpaperContent? = { _ in nil }
        /// Displays running this very copy as itself; the row's `onDisplays` also counts another copy or a variant.
        var runningOn: @MainActor (WPEHistoryEntry) -> [CGDirectDisplayID] = { _ in [] }
        #endif

        static func live(library: SavedLibraryModel, screenManager: ScreenManager) -> Inputs {
            var inputs = Inputs()
            inputs.item = { id in library.items.first { $0.id == id } }
            inputs.displays = {
                screenManager.screens.map { Display(id: $0.id, name: $0.name, frame: $0.frame) }
            }
            #if !LITE_BUILD
            inputs.workshopVideo = { await library.workshopVideo(for: $0) }
            inputs.runningOn = { entry in
                screenManager.screens.compactMap { screen in
                    guard let configuration = screenManager.getConfiguration(for: screen) else { return nil }
                    return SavedLibraryModel.isRunning(entry, in: configuration) ? screen.id : nil
                }
            }
            #endif
            return inputs
        }
    }

    private var inputs: Inputs
    private let bookmarks: BookmarkStore
    private let thumbnails: ShelfThumbnailCache
    private var apply: @MainActor (ApplyIntent, CGDirectDisplayID) -> Void
    /// Takes "All Displays" as one change.
    private var applyToAll: @MainActor (ApplyIntent, [CGDirectDisplayID]) -> Void
    /// Where removing and renaming a saved entry are recorded; nil records nothing.
    private let undo: EditDeskUndoStack?
    private let libraryBookmarks: LibraryBookmarkStore
    /// nil offers no System Wallpaper rows.
    private let exportService: WallpaperExportService?
    /// Shows the presenter's confirmation; the action runs only from its confirm button.
    private var confirm: @MainActor (PendingDestructive) -> Void
    private let reportFailure: @MainActor (String) -> Void

    init(
        inputs: Inputs, bookmarks: BookmarkStore, thumbnails: ShelfThumbnailCache, undo: EditDeskUndoStack? = nil,
        libraryBookmarks: LibraryBookmarkStore = .shared, exportService: WallpaperExportService? = nil,
        confirm: @escaping @MainActor (PendingDestructive) -> Void = { $0.perform() },
        reportFailure: @escaping @MainActor (String) -> Void = { _ in },
        apply: @escaping @MainActor (ApplyIntent, CGDirectDisplayID) -> Void,
        applyToAll: @escaping @MainActor (ApplyIntent, [CGDirectDisplayID]) -> Void
    ) {
        self.inputs = inputs
        self.bookmarks = bookmarks
        self.thumbnails = thumbnails
        self.undo = undo
        self.libraryBookmarks = libraryBookmarks
        self.exportService = exportService
        self.confirm = confirm
        self.reportFailure = reportFailure
        self.apply = apply
        self.applyToAll = applyToAll
    }

    #if LITE_BUILD
    convenience init(
        library: SavedLibraryModel, screenManager: ScreenManager, thumbnails: ShelfThumbnailCache,
        undo: EditDeskUndoStack?, exportService: WallpaperExportService?,
        confirm: @escaping @MainActor (PendingDestructive) -> Void,
        reportFailure: @escaping @MainActor (String) -> Void,
        apply: @escaping @MainActor (ApplyIntent, CGDirectDisplayID) -> Void,
        applyToAll: @escaping @MainActor (ApplyIntent, [CGDirectDisplayID]) -> Void
    ) {
        self.init(
            inputs: .live(library: library, screenManager: screenManager), bookmarks: .shared, thumbnails: thumbnails,
            undo: undo, exportService: exportService, confirm: confirm, reportFailure: reportFailure,
            apply: apply, applyToAll: applyToAll
        )
    }
    #else
    convenience init(
        library: SavedLibraryModel, screenManager: ScreenManager, thumbnails: ShelfThumbnailCache,
        doctor: SteamCMDDoctorService, installedLibrary: InstalledLibraryModel, undo: EditDeskUndoStack?,
        exportService: WallpaperExportService?,
        confirm: @escaping @MainActor (PendingDestructive) -> Void,
        reportFailure: @escaping @MainActor (String) -> Void,
        apply: @escaping @MainActor (ApplyIntent, CGDirectDisplayID) -> Void,
        applyToAll: @escaping @MainActor (ApplyIntent, [CGDirectDisplayID]) -> Void
    ) {
        var inputs = Inputs.live(library: library, screenManager: screenManager)
        inputs.installedLibrary = installedLibrary
        let store = BookmarkStore.shared
        let libraryBookmarks = LibraryBookmarkStore.shared
        let coordinator = WorkshopDownloadCoordinator.shared
        inputs.phase = { coordinator.phase(for: $0) }
        inputs.progress = { coordinator.progress[$0] }
        inputs.progressBytes = { coordinator.progressBytes[$0] }
        inputs.fetchingDependencies = { coordinator.fetchingDependencies.contains($0) }
        inputs.update = { entry in
            guard let id = UInt64(entry.origin.workshopID) else { return }
            guard let local = coordinator.localCopyToReplace(for: id) else {
                coordinator.download(itemID: id, title: entry.origin.title, using: doctor)
                return
            }
            confirm(PendingDestructive(.replaceLocalCopy(title: local.origin.title)) {
                coordinator.download(itemID: id, title: entry.origin.title, using: doctor, replacing: local)
            })
        }
        inputs.cancelUpdate = { coordinator.cancel($0) }
        inputs.deleteInstalled = { entry, model in
            model.performDelete(entry, services: InstalledLibraryModel.DeleteServices(
                containsBookmark: {
                    WorkshopSavedRecords.contains(workshopID: $0, bookmarks: store, libraryBookmarks: libraryBookmarks)
                },
                removeBookmarks: {
                    WorkshopSavedRecords.remove(workshopID: $0, bookmarks: store, libraryBookmarks: libraryBookmarks)
                },
                removeImportIfMatching: {
                    screenManager.removeWPEImport(workshopID: $0.workshopID, matchingImportedAt: $0.importedAt)
                },
                isMutating: { UInt64($0).map { coordinator.isBusy($0) } ?? false },
                deleteSharedRepositoryItem: { origin in
                    guard let steamRoot = try? doctor.resolveWorkdirURL(),
                          let workshopID = InstalledLibraryModel.repositoryDeletionItemID(for: origin, steamRoot: steamRoot)
                    else { return nil }
                    return try await WorkshopRepositoryCoordinator.shared.withExclusiveMutation(workshopID: workshopID) {
                        try await SteamConnectorClient.deleteWorkshopItem(
                            workshopID: workshopID, libraryPath: steamRoot.path(percentEncoded: false)
                        )
                    }
                }
            ))
        }
        self.init(
            inputs: inputs, bookmarks: store, thumbnails: thumbnails, undo: undo, libraryBookmarks: libraryBookmarks,
            exportService: exportService, confirm: confirm, reportFailure: reportFailure, apply: apply, applyToAll: applyToAll
        )
    }
    #endif

    /// Drops the hooks that capture the page. Setting the page's state to nil is not enough: SwiftUI keeps the old value.
    func detach() {
        apply = { _, _ in }
        applyToAll = { _, _ in }
        confirm = { _ in }
        #if !LITE_BUILD
        inputs.update = { _ in }
        #endif
    }

    static func intent(for item: LibraryItem) -> ApplyIntent? {
        guard item.isSupported else { return nil }
        switch item.source {
        case let .bookmark(bookmark):
            return .bookmark(bookmark)
        case let .aerial(asset):
            // Not `asset.url`: the folder's scope closed when the scan ended; the file's own bookmark still resolves with one.
            return .bookmark(WallpaperBookmark(label: asset.displayName, content: .video(bookmarkData: asset.bookmarkData)))
        #if !LITE_BUILD
        case let .workshop(entry):
            return .installedWorkshop(entry)
        #endif
        }
    }

    func seedContent(for item: LibraryItem, preview: CGImage? = nil) -> WallpaperModalContent {
        var content = WallpaperModalContent(itemID: item.id, title: item.title, kind: item.kind)
        content.preview = preview
        content.canApply = item.isSupported
        #if !LITE_BUILD
        if case let .workshop(entry) = item.source, entry.origin.resourceLocation == .unsupported {
            content.unsupportedOrigin = entry.origin
        }
        #endif
        if !item.isSupported {
            // The unsupported-project banner already says why; this line would only repeat it.
            if content.unsupportedOrigin == nil {
                content.notice = String(localized: "Can't run on this Mac", bundle: .appLanguage)
            }
        } else if item.isSourceMissing {
            content.notice = DropFailure.sourceMissing.toastText
        }
        return content
    }

    func content(for item: LibraryItem) async -> WallpaperModalContent {
        var content = seedContent(for: item)
        #if LITE_BUILD
        content.facts = WallpaperFacts.library(
            item, sizeBytes: Self.fileSize(of: item), now: Date(), locale: AppLanguagePreference.current.locale
        )
        #else
        await fillProjectDetails(of: item, into: &content)
        #endif
        if content.workshopID == nil {
            content.fileFacts = fileFacts(for: item)
        }
        return content
    }

    func targets(
        for item: LibraryItem, covers: [CGDirectDisplayID: CGImage] = [:], preferred: CGDirectDisplayID? = nil
    ) -> [ModalDisplayTarget] {
        var activeOn = item.onDisplays
        #if !LITE_BUILD
        if case let .workshop(entry) = item.source {
            activeOn = inputs.runningOn(entry)
        }
        #endif
        return Self.targets(displays: inputs.displays(), activeOn: Set(activeOn), covers: covers, preferred: preferred)
    }

    static func targets(
        displays: [Display], activeOn: Set<CGDirectDisplayID>, covers: [CGDirectDisplayID: CGImage],
        preferred: CGDirectDisplayID? = nil
    ) -> [ModalDisplayTarget] {
        let displays = displays.sorted { $0.frame.minX < $1.frame.minX }
        return displays.enumerated().map { index, display in
            ModalDisplayTarget(
                id: display.id, name: display.name, shortcutIndex: index + 1,
                frame: display.frame,
                thumbnail: covers[display.id], isPrimary: display.id == preferred,
                isApplied: activeOn.contains(display.id)
            )
        }
    }

    /// `box` is in pixels. `liveStill` is the preview as it is when the item is on a display: nothing is decoded.
    func preview(for item: LibraryItem, box: CGSize, liveStill: CGImage?) async -> CGImage? {
        if let liveStill {
            return liveStill
        }
        guard let request = item.thumbnail else { return nil }
        #if LITE_BUILD
        return await thumbnails.still(request, box: box)
        #else
        let video = await inputs.workshopVideo(item)
        guard !Task.isCancelled else { return nil }
        return await thumbnails.still(request, box: box, video: video)
        #endif
    }

    /// `current`: the displays whose newest cover capture has landed. Any other cover may still show the wallpaper
    /// that ran there before, so it never stands in for the item.
    static func liveStill(
        showingOn displays: [CGDirectDisplayID], covers: [CGDirectDisplayID: CGImage], current: Set<CGDirectDisplayID>
    ) -> CGImage? {
        displays.lazy.filter { current.contains($0) }.compactMap { covers[$0] }.first
    }

    /// The modal's "…" rows for `item` in sections, as its context menus show them.
    func menuItems(
        for item: LibraryItem, requestRename: @escaping @MainActor () -> Void,
        requestDelete: @escaping @MainActor () -> Void
    ) -> [[StageMenuItem]] {
        actions(for: item).menuItems(
            targets: targets(for: item), canApply: item.isSupported, isUpdating: isUpdating(item),
            requestRename: requestRename, requestDelete: requestDelete
        )
    }

    #if !LITE_BUILD
    /// An installed Workshop item's transfer, pending update, or Installed status; nil without a Steam page. Read in the host's body, so the modal follows every byte count.
    func downloadStatus(for item: LibraryItem) -> WorkshopDownloadPresentation? {
        guard case let .workshop(entry) = item.source, let id = UInt64(entry.origin.workshopID) else { return nil }
        let bytes = inputs.progressBytes(id)
        var status = WorkshopDownloadPresentation.make(
            ticketState: nil, screenName: "", wallpapersOn: true, phase: inputs.phase(id),
            isFetchingDependencies: inputs.fetchingDependencies(id), fraction: inputs.progress(id),
            downloadedBytes: bytes?.downloaded, totalBytes: bytes?.total, bytesPerSecond: nil,
            isInstalled: true, reportsSave: false, blocker: nil
        )
        if status.status.isEmpty, status.progress == .none, updateState(for: entry) == .available {
            status.status = WorkshopDownloadPresentation.updateAvailableText
        }
        if status.status.isEmpty, status.progress == .none, steamID(for: item) != nil {
            status.status = String(localized: "Installed", bundle: .appLanguage)
        }
        return status.status.isEmpty && status.progress == .none ? nil : status
    }
    #endif

    /// What the delete confirmation says for `item`: whether deleting it frees disk space.
    func deletesFiles(_ item: LibraryItem) -> Bool {
        #if !LITE_BUILD
        if case let .workshop(entry) = item.source {
            return inputs.installedLibrary.deletesFiles(entry)
        }
        #endif
        return false
    }

    func removeFromSaved(_ items: [LibraryItem], recordsUndo: Bool = true) {
        var removals: [(bookmark: WallpaperBookmark, index: Int, marked: Bool)] = []
        var itemIDs: [LibraryItem.ID] = []
        var remaining = bookmarks.bookmarks
        for item in items {
            guard case let .bookmark(bookmark) = item.source,
                  let index = remaining.firstIndex(where: { $0.id == bookmark.id }) else { continue }
            removals.append((remaining.remove(at: index), index, libraryBookmarks.contains(item.id)))
            itemIDs.append(item.id)
        }
        guard !removals.isEmpty else { return }
        bookmarks.remove(Set(removals.map(\.bookmark.id)))
        libraryBookmarks.remove(itemIDs)
        if recordsUndo {
            undo?.recordRemovals(of: removals)
        }
    }

    /// The "…" menu offers Cancel Update while this is true, as the modal does while its content reads `.checking`.
    private func isUpdating(_ item: LibraryItem) -> Bool {
        #if !LITE_BUILD
        if case let .workshop(entry) = item.source, case .checking = updateState(for: entry) {
            return true
        }
        #endif
        return false
    }

    func actions(for item: LibraryItem) -> WallpaperModalActions {
        let id = item.id
        var actions = WallpaperModalActions(
            applyTo: { [self] displayID in
                guard let current = inputs.item(id), let intent = Self.intent(for: current) else { return }
                apply(intent, displayID)
            },
            applyToAllDisplays: { [self] in
                guard let current = inputs.item(id), let intent = Self.intent(for: current) else { return }
                applyToAll(intent, inputs.displays().map(\.id))
            }
        )
        actions.isBookmarked = libraryBookmarks.contains(id)
        actions.toggleBookmark = { [self] in libraryBookmarks.toggle(id) }
        if case .bookmark = item.source {
            actions.removeFromSaved = { [self] in
                guard let current = inputs.item(id), case let .bookmark(bookmark) = current.source,
                      let index = bookmarks.bookmarks.firstIndex(where: { $0.id == bookmark.id }) else { return }
                let removed = bookmarks.bookmarks[index]
                let marked = libraryBookmarks.contains(id)
                bookmarks.remove(removed.id)
                libraryBookmarks.remove(id)
                undo?.recordRemoval(of: removed, at: index, marked: marked)
            }
            actions.rename = { [self] name in
                guard let current = inputs.item(id), case let .bookmark(bookmark) = current.source,
                      let before = bookmarks.bookmarks.first(where: { $0.id == bookmark.id }) else { return }
                bookmarks.rename(before.id, to: name)
                guard bookmarks.bookmarks.first(where: { $0.id == before.id })?.label != before.label else { return }
                undo?.recordRename(of: before)
            }
        }
        #if !MAS_BUILD
        if let exportService, EditDeskRouter.systemWallpaperSupported,
           case let .bookmark(bookmark) = item.source, case .video = bookmark.content {
            let published = exportService.isPublished(bookmarkID: bookmark.id)
            actions.isInSystemWallpaper = published
            actions.toggleSystemWallpaper = { [self] in
                if published {
                    let itemID = bookmark.id.uuidString
                    confirm(PendingDestructive(
                        .removeSystemWallpaper(title: item.title, isInUse: exportService.isItemInUse(itemID))
                    ) {
                        do { try exportService.remove(itemID: itemID) } catch { self.reportFailure(error.localizedDescription) }
                    })
                } else {
                    Task {
                        do { try await exportService.publish(bookmark: bookmark) } catch { self.reportFailure(error.localizedDescription) }
                    }
                }
            }
        }
        #endif
        if Self.revealBookmark(for: item) != nil {
            actions.showInFinder = { [self] in
                guard let current = inputs.item(id), let data = Self.revealBookmark(for: current),
                      let resolved = try? SecurityScopedBookmarkResolver.shared.resolve(data, target: .transient).get()
                else { return }
                SecurityScopedBookmarkResolver.withScopedAccess(resolved.url) { _ in
                    NSWorkspace.shared.activateFileViewerSelecting([resolved.url])
                }
            }
        }
        #if !LITE_BUILD
        if steamID(for: item) != nil {
            actions.openInSteam = { [self] in
                guard let current = inputs.item(id), let steamID = steamID(for: current) else { return }
                NSWorkspace.shared.open(WorkshopCommunityURL.item(itemID: steamID))
            }
        }
        if case let .workshop(entry) = item.source {
            actions.showInFinder = { [self] in
                guard let current = inputs.item(id), case let .workshop(entry) = current.source else { return }
                inputs.installedLibrary.showInFinder(entry)
            }
            actions.deleteInstalled = { [self] in
                guard let current = inputs.item(id), case let .workshop(entry) = current.source else { return }
                inputs.deleteInstalled(entry, inputs.installedLibrary)
            }
            if steamID(for: item) != nil {
                if canUpdate(entry) {
                    actions.checkForUpdate = { [self] in
                        guard let current = inputs.item(id), case let .workshop(entry) = current.source,
                              canUpdate(entry) else { return }
                        inputs.update(entry)
                    }
                }
                actions.cancelUpdate = { [self] in
                    guard let current = inputs.item(id), let steamID = steamID(for: current) else { return }
                    inputs.cancelUpdate(steamID)
                }
            }
        }
        #endif
        return actions
    }

    #if !LITE_BUILD
    /// The rows, chips and description a Workshop project's manifest adds to the library's own rows.
    private func fillProjectDetails(of item: LibraryItem, into content: inout WallpaperModalContent) async {
        let now = Date()
        let locale = AppLanguagePreference.current.locale
        guard let entry = localInfoEntry(for: item) else {
            content.facts = WallpaperFacts.library(item, sizeBytes: Self.fileSize(of: item), now: now, locale: locale)
            return
        }
        let info = await inputs.localInfo(entry)
        let tags = info?.tags ?? []
        var manifestFacts = WallpaperFacts.tagFacts(tags)
        if let rating = info?.contentRating, !rating.isEmpty {
            manifestFacts = WallpaperFacts.merged(
                [WallpaperFact(kind: .ageRating, value: WorkshopTagLocalization.displayName(rating))], manifestFacts
            )
        }
        let library = WallpaperFacts.library(
            item, typeName: entry.origin.localizedDisplayTypeName,
            sizeBytes: Self.fileSize(of: item) ?? entry.sizeBytes ?? info?.sizeBytes, now: now, locale: locale
        )
        content.facts = WallpaperFacts.merged(library, manifestFacts)
        content.tags = WallpaperFacts.chips(tags)
        content.descriptionText = info?.cleanedDescription ?? ""
        content.workshopID = UInt64(entry.origin.workshopID)
        content.dependencyIDs = entry.origin.dependencyWorkshopIDs
        if case .workshop = item.source {
            content.installed = InstalledItemExtras(updateState: updateState(for: entry))
        }
    }
    #endif

    /// What the library measured itself: a probed video's file, an aerial's catalog size.
    private static func fileSize(of item: LibraryItem) -> Int64? {
        if case let .video(video)? = item.metadata, let size = video.fileSize {
            return size
        }
        if case let .aerial(asset) = item.source {
            return asset.fileSize
        }
        return nil
    }

    /// Where an item without a Workshop page lives: a path for files and folders, the address for a web page.
    private func fileFacts(for item: LibraryItem) -> [WallpaperFact] {
        if case let .aerial(asset) = item.source {
            return [WallpaperFact(kind: .location, value: asset.url.path(percentEncoded: false))]
        }
        if case let .bookmark(bookmark) = item.source, case let .html(.url(address), _) = bookmark.content {
            return [WallpaperFact(kind: .webAddress, value: address.absoluteString)]
        }
        #if !LITE_BUILD
        if case let .workshop(entry) = item.source {
            return location(of: entry.origin.sourceFolderBookmark)
        }
        #endif
        return Self.revealBookmark(for: item).map(location(of:)) ?? []
    }

    private func location(of bookmark: Data) -> [WallpaperFact] {
        guard let resolved = try? SecurityScopedBookmarkResolver.shared.resolve(bookmark, target: .transient).get() else { return [] }
        return [WallpaperFact(kind: .location, value: resolved.url.path(percentEncoded: false))]
    }

    private static func revealBookmark(for item: LibraryItem) -> Data? {
        if case let .aerial(asset) = item.source {
            return asset.bookmarkData
        }
        guard case let .bookmark(bookmark) = item.source else { return nil }
        switch bookmark.content {
        case let .video(data, _): return data
        case let .html(source, _): return source.localBookmarkData
        case .scene:
            #if !LITE_BUILD
            return bookmark.wpeOrigin?.sourceFolderBookmark
            #else
            return nil
            #endif
        }
    }

    #if !LITE_BUILD
    private func localInfoEntry(for item: LibraryItem) -> WPEHistoryEntry? {
        switch item.source {
        case let .workshop(entry): return entry
        case let .bookmark(bookmark):
            guard let origin = bookmark.wpeOrigin else { return nil }
            return WPEHistoryEntry(origin: origin, importedAt: bookmark.createdAt)
        case .aerial: return nil
        }
    }

    private func steamID(for item: LibraryItem) -> UInt64? {
        guard let entry = localInfoEntry(for: item),
              entry.origin.workshopID.allSatisfy(\.isNumber) else { return nil }
        return UInt64(entry.origin.workshopID)
    }

    /// Must change whenever `updateState(for:)` would, other than `.checking`'s progress, which nothing in the
    /// library modal shows: the modal reloads its content only when this changes.
    func installedStateKey(for item: LibraryItem) -> String {
        guard let entry = localInfoEntry(for: item), let id = UInt64(entry.origin.workshopID) else { return "" }
        return "\(inputs.phase(id)) \(inputs.installedLibrary.updatedWorkshopIDs.contains(entry.id))"
    }

    private func canUpdate(_ entry: WPEHistoryEntry) -> Bool {
        guard inputs.installedLibrary.updatedWorkshopIDs.contains(entry.id), entry.origin.originalType != .application,
              let id = UInt64(entry.origin.workshopID) else { return false }
        switch inputs.phase(id) {
        case .downloading, .importing: return false
        default: return true
        }
    }

    private func updateState(for entry: WPEHistoryEntry) -> InstalledItemExtras.UpdateState {
        guard let id = UInt64(entry.origin.workshopID) else { return .unknown }
        switch inputs.phase(id) {
        case .downloading, .importing: return .checking(progress: inputs.progress(id))
        case let .failed(message): return .failed(message: message)
        case .idle, .succeeded, .succeededAsPreset:
            return inputs.installedLibrary.updatedWorkshopIDs.contains(entry.id) ? .available : .upToDate
        }
    }
    #endif
}
