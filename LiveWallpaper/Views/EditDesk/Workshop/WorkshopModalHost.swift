#if !LITE_BUILD
import CoreGraphics
import LiveWallpaperCore
import SwiftUI

/// What the wiring needs from `ScreenManager`: the live panels, and the right to stamp a selection
/// generation on one of them. `DeferredApplyScreenResolving` covers the coordinator's half.
@MainActor
protocol WorkshopApplyTargetSelecting {
    var screens: [Screen] { get }
    @discardableResult
    func beginExplicitWallpaperSelection(for screen: Screen) -> Int
}

extension ScreenManager: WorkshopApplyTargetSelecting {}

/// The modal's download → deferred-apply wiring, kept out of the view so its transitions can be
/// driven without a window.
@MainActor
struct WorkshopModalWiring {
    /// The download coordinator as this wiring uses it.
    struct Downloads {
        /// The entry is the local copy the user approved replacing; nil when none was asked about.
        var start: @MainActor (UInt64, WPEHistoryEntry?) -> WorkshopDownloadAttempt?
        var active: @MainActor (UInt64) -> WorkshopDownloadAttempt?
        var cancel: @MainActor (UInt64) -> Void
        /// The closure answers whether a display still waits to apply the attempt.
        var deferSuccessToast: @MainActor (WorkshopDownloadAttempt, @escaping @MainActor () -> Bool) -> Void = { _, _ in }
        /// The local copy a download would take the place of; nil downloads without asking.
        var localCopyToReplace: @MainActor (UInt64) -> WPEHistoryEntry? = { _ in nil }
        var isBusy: @MainActor (UInt64) -> Bool = { _ in false }
        var isFetchingDependencies: @MainActor (UInt64) -> Bool = { _ in false }
    }

    let downloads: Downloads
    let deferredApply: DeferredApplyCoordinator
    let screens: any WorkshopApplyTargetSelecting
    /// The item's library entry, read at press time; nil when the library has none.
    var libraryEntry: @MainActor (UInt64) -> WPEHistoryEntry? = { _ in nil }
    /// Shows the replace-local-copy question; its `perform` starts the download.
    var confirm: @MainActor (PendingDestructive) -> Void = { _ in }
    var applyInstalled: @MainActor (WPEHistoryEntry, CGDirectDisplayID) -> Void = { _, _ in }

    func ticket(for itemID: UInt64) -> DeferredApplyCoordinator.Ticket? {
        deferredApply.ticket(for: itemID)
    }

    /// A display pressed for an item, from the modal's buttons or a card's menu: applies the library copy,
    /// moves a queued apply, or downloads first.
    func press(_ screenID: CGDirectDisplayID, itemID: UInt64) {
        let entry = libraryEntry(itemID)
        let isInstalled = WorkshopModalContent.isInstalled(
            hasLibraryEntry: entry != nil, isDownloading: downloads.isBusy(itemID),
            isFetchingDependencies: downloads.isFetchingDependencies(itemID)
        )
        switch WorkshopModalPress.action(isInstalled: isInstalled, ticketState: ticket(for: itemID)?.state) {
        case .applyNow:
            if let entry {
                prepareDirectApply(itemID: itemID)
                applyInstalled(entry, screenID)
            }
        case .retarget:
            retarget(itemID: itemID, to: screenID)
        case .applyWhenDownloaded:
            confirmingReplacement(for: itemID) { [self] in
                applyWhenDownloaded(itemID: itemID, to: screenID, replacing: $0)
            }
        case .ignore:
            break
        }
    }

    /// Asks first when the download would take a local copy's place; a download already running is not asked about again.
    func confirmingReplacement(for itemID: UInt64, download: @escaping @MainActor (WPEHistoryEntry?) -> Void) {
        guard downloads.active(itemID) == nil, let local = downloads.localCopyToReplace(itemID) else {
            download(nil)
            return
        }
        confirm(PendingDestructive(.replaceLocalCopy(title: local.origin.title)) { download(local) })
    }

    /// Downloads the item if it is not already coming, and queues the apply against the generation
    /// this press stamps on the chosen display: anything the user applies there afterwards wins.
    @discardableResult
    func applyWhenDownloaded(
        itemID: UInt64, to screenID: CGDirectDisplayID, replacing: WPEHistoryEntry? = nil
    ) -> DeferredApplyCoordinator.Ticket? {
        guard let screen = screens.screens.first(where: { $0.id == screenID }),
              let attempt = downloads.active(itemID) ?? downloads.start(itemID, replacing) else { return nil }
        let generation = screens.beginExplicitWallpaperSelection(for: screen)
        let ticket = deferredApply.submit(
            attempt: attempt, target: .init(screen: screen, selectionGeneration: generation)
        )
        downloads.deferSuccessToast(attempt) { [weak ticket] in ticket?.state == .waiting }
        return ticket
    }

    /// Moves a queued apply to another display. Refused once the apply is running — the wallpaper is
    /// already going somewhere and re-pointing it would leave the first display half-changed.
    @discardableResult
    func retarget(itemID: UInt64, to screenID: CGDirectDisplayID) -> Bool {
        guard let ticket = deferredApply.ticket(for: itemID), ticket.state == .waiting,
              let screen = screens.screens.first(where: { $0.id == screenID }) else { return false }
        let generation = screens.beginExplicitWallpaperSelection(for: screen)
        return deferredApply.updateTarget(
            .init(screen: screen, selectionGeneration: generation), for: ticket
        )
    }

    /// Keeps the download and drops the apply: the wallpaper lands in the library and nowhere else.
    func saveOnly(itemID: UInt64, replacing: WPEHistoryEntry? = nil) {
        dropQueuedApply(itemID: itemID)
        _ = downloads.active(itemID) ?? downloads.start(itemID, replacing)
    }

    func cancelDownload(itemID: UInt64) {
        dropQueuedApply(itemID: itemID)
        downloads.cancel(itemID)
    }

    /// Before the installed item goes straight to a display: an apply queued for any display is dropped,
    /// the download itself keeps running.
    func prepareDirectApply(itemID: UInt64) {
        dropQueuedApply(itemID: itemID)
        deferredApply.discardIfSettled(itemID: itemID)
    }

    private func dropQueuedApply(itemID: UInt64) {
        // Not `!isSettled`: an apply already running no longer waits on this download, and cancelling it would drop its result.
        guard let ticket = deferredApply.ticket(for: itemID), ticket.state == .waiting else { return }
        deferredApply.cancel(ticket)
    }
}

extension WorkshopModalWiring {
    /// `item` names the download; `confirm` shows the replace-local-copy question.
    static func live(
        session: WorkshopSession, doctor: SteamCMDDoctorService, screenManager: ScreenManager, sceneCapable: Bool,
        undo: EditDeskUndoStack?, toasts: EditDeskToastCenter,
        item: @escaping @MainActor (UInt64) -> WorkshopQueryItem?,
        confirm: @escaping @MainActor (PendingDestructive) -> Void
    ) -> WorkshopModalWiring {
        WorkshopModalWiring(
            downloads: .init(
                start: { itemID, replacing in
                    let item = item(itemID)
                    let title = item?.title ?? String(itemID)
                    WorkshopDownloadCoordinator.shared.retainListedSize(item?.fileSizeBytes, for: itemID)
                    return WorkshopDownloadCoordinator.shared.download(
                        itemID: itemID, title: title, using: doctor, replacing: replacing,
                        isApplication: item?.isApplication ?? false
                    )
                },
                active: { WorkshopDownloadCoordinator.shared.activeAttempt(for: $0) },
                cancel: { WorkshopDownloadCoordinator.shared.cancel($0) },
                deferSuccessToast: { WorkshopDownloadCoordinator.shared.deferSuccessToast(of: $0, while: $1) },
                localCopyToReplace: { WorkshopDownloadCoordinator.shared.localCopyToReplace(for: $0) },
                isBusy: { WorkshopDownloadCoordinator.shared.isBusy($0) },
                isFetchingDependencies: { WorkshopDownloadCoordinator.shared.fetchingDependencies.contains($0) }
            ),
            deferredApply: session.deferredApply,
            screens: screenManager,
            libraryEntry: { loadLibraryEntry(for: $0) },
            confirm: confirm,
            applyInstalled: { entry, screenID in
                applyInstalled(
                    entry, to: screenID, screenManager: screenManager, sceneCapable: sceneCapable, undo: undo, toasts: toasts
                )
            }
        )
    }

    static func loadLibraryEntry(for itemID: UInt64) -> WPEHistoryEntry? {
        let workshopID = String(itemID)
        return SettingsManager.shared.loadGlobalSettings().recentWPEImports.first { $0.origin.matchesWorkshopItem(workshopID) }
    }

    /// Already in the library: the same route the library modal takes, with no download in between.
    static func applyInstalled(
        _ entry: WPEHistoryEntry, to screenID: CGDirectDisplayID, screenManager: ScreenManager, sceneCapable: Bool,
        undo: EditDeskUndoStack?, toasts: EditDeskToastCenter
    ) {
        guard let screen = screenManager.screens.first(where: { $0.id == screenID }) else { return }
        let router = ApplyRouter(manager: screenManager, bookmarks: BookmarkStore.shared, sceneCapable: sceneCapable)
        let recording = undo?.begin(.applyWallpaper, displays: [screen])
        Task { @MainActor in
            var report = await router.apply(.installedWorkshop(entry), to: screen)
            report.undoStepID = recording?.settle(screen.id, applied: report.outcome == .applied)
            let messages = DeferredApplyToasts.messages(
                for: .finished(report), screenName: screen.name, screenID: screen.id,
                wallpapersOn: screenManager.wallpapersGloballyEnabled, afterDownload: false
            )
            for message in messages ?? [] {
                toasts.post(
                    message.text, style: message.style, screenID: message.screenID, persistent: message.persists,
                    undoStepID: message.undoStepID
                )
            }
        }
    }
}

/// SCREENS.md S8b over the Workshop grid: resolves the opened item and its neighbours on the page,
/// turns a display press into an apply or a queued one, and hands `WorkshopModal` everything it draws.
struct WorkshopModalHost: View {
    @Binding var presentedItemID: UInt64?
    /// The current browse page; the opened item is read from here first so a refreshed persona or
    /// rating shows up without a second fetch.
    let items: [WorkshopQueryItem]
    /// Saved references refresh on open even when their fallback metadata exists.
    var refreshDetailsOnOpen = false
    let session: WorkshopSession
    let toasts: EditDeskToastCenter
    let windowSize: CGSize
    /// Opens the Steam wizard over the modal when a setup step blocks the download.
    let onConnectSteam: () -> Void
    /// Opens a display's detail page; the modal closes first.
    let showDisplay: @MainActor (CGDirectDisplayID) -> Void

    @Environment(ScreenManager.self) private var screenManager
    @Environment(WorkshopServices.self) private var services
    @Environment(SteamCMDDoctorService.self) private var doctor
    @Environment(\.featureCatalog) private var featureCatalog
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(EditDeskUndoStack.self) private var undo: EditDeskUndoStack?

    /// The opened item when it is not on the current page, fetched once.
    @State private var detachedItem: WorkshopQueryItem?
    @State private var installedEntry: WPEHistoryEntry?
    @State private var pendingDestructive: PendingDestructive?

    private var downloads: WorkshopDownloadCoordinator {
        .shared
    }

    private var item: WorkshopQueryItem? {
        guard let presentedItemID else { return nil }
        let pageItem = items.first { $0.id == presentedItemID }
        let loaded = detachedItem.flatMap { $0.id == presentedItemID ? $0 : nil }
        return loaded?.preservingDetails(from: pageItem) ?? pageItem
    }

    var body: some View {
        ZStack(alignment: .top) {
            if let item {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    WorkshopModal(
                        content: content(for: item),
                        doctor: doctor,
                        facts: WorkshopModalContent.facts(
                            item: item, importedAt: installedExtras(for: item) == nil ? nil : installedEntry?.importedAt,
                            now: Date(), locale: AppLanguagePreference.current.locale
                        ),
                        row: row(for: item),
                        download: presentation(for: item, at: context.date),
                        unsupportedOrigin: unsupportedOrigin(for: item),
                        isRevealed: session.matureReveal.isRevealed(item.id),
                        matureReveal: session.matureReveal,
                        navigation: navigation(for: item),
                        windowSize: windowSize,
                        // The whole top bar stays clickable: traffic lights and the window drag region live there.
                        titlebarInset: DesignTokens.EditDesk.Spacing.topBar,
                        onDismiss: { presentedItemID = nil },
                        actions: actions(for: item)
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(
            presentedItemID == nil
                ? DesignTokens.Motion.modalDismissal(reduceMotion: reduceMotion)
                : DesignTokens.Motion.modalPresentation(reduceMotion: reduceMotion),
            value: presentedItemID != nil
        )
        .task(id: presentedItemID) { await open() }
        .onReceive(NotificationCenter.default.publisher(for: .wpeHistoryDidChange)) { _ in
            refreshInstalledEntry()
        }
        .confirmDestructive($pendingDestructive)
    }

    // MARK: Opening

    private func open() async {
        guard let presentedItemID else {
            detachedItem = nil
            installedEntry = nil
            return
        }
        refreshInstalledEntry()
        let fallback = items.first { $0.id == presentedItemID }
        // Likes: hold the opening snapshot so an unlike mid-request can't drop the modal and leave presentedItemID set.
        detachedItem = refreshDetailsOnOpen ? fallback : nil
        if let fallback {
            WorkshopBookmarkActions.refreshDetails(fallback)
        }
        guard refreshDetailsOnOpen || fallback == nil else { return }
        let outcome = await services.itemDetails.load(ids: [presentedItemID])
        guard !Task.isCancelled, self.presentedItemID == presentedItemID,
              let fetched = outcome.items.first(where: { $0.id == presentedItemID }) else { return }
        let resolved = fetched.preservingDetails(from: item ?? fallback)
        detachedItem = resolved
        WorkshopBookmarkActions.refreshDetails(resolved)
    }

    private func refreshInstalledEntry() {
        guard let presentedItemID else { return }
        installedEntry = WorkshopModalWiring.loadLibraryEntry(for: presentedItemID)
    }

    // MARK: Content

    private func content(for item: WorkshopQueryItem) -> WorkshopModalContent {
        WorkshopModalContent(item: item, installed: installedExtras(for: item))
    }

    private func installedExtras(for item: WorkshopQueryItem) -> InstalledItemExtras? {
        let entry = installedEntry.flatMap { $0.origin.matchesWorkshopItem(String(item.id)) ? $0 : nil }
        guard WorkshopModalContent.isInstalled(
            hasLibraryEntry: entry != nil, isDownloading: downloads.isBusy(item.id),
            isFetchingDependencies: downloads.fetchingDependencies.contains(item.id)
        ) else { return nil }
        let isFlagged = entry.map {
            InstalledLibraryModel.hasNewerVersion($0, remoteEpochs: InstalledLibraryModel.Dependencies.live.loadRemoteUpdateEpochs())
        } ?? false
        return InstalledItemExtras(updateState: WorkshopModalContent.updateState(
            isFlagged: isFlagged, phase: downloads.phase(for: item.id)
        ))
    }

    private func targets(for item: WorkshopQueryItem) -> [ModalDisplayTarget] {
        let displays = screenManager.screens.map {
            ModalActions.Display(id: $0.id, name: $0.name, frame: $0.frame)
        }
        // Applying presses `installedEntry`, so only a display running that very copy is already showing it.
        let entry = installedEntry.flatMap { $0.origin.matchesWorkshopItem(String(item.id)) ? $0 : nil }
        let activeOn = Set(screenManager.screens.filter { screen in
            guard let entry, let configuration = screenManager.getConfiguration(for: screen) else { return false }
            return SavedLibraryModel.isRunning(entry, in: configuration)
        }.map(\.id))
        return WorkshopModalTargets.make(displays: displays, activeOn: activeOn)
    }

    /// The loaded page's order; an item opened from a required-items row has no neighbours.
    private func navigation(for item: WorkshopQueryItem) -> ModalNavigation {
        let neighbours = WorkshopModalPaging.neighbours(of: item.id, in: items.map(\.id))
        return ModalNavigation(
            canGoPrevious: neighbours.previous != nil, canGoNext: neighbours.next != nil,
            previous: { presentedItemID = neighbours.previous }, next: { presentedItemID = neighbours.next }
        )
    }

    // MARK: Bottom

    private func row(for item: WorkshopQueryItem) -> WorkshopModalButtonRow {
        let ticket = wiring.ticket(for: item.id)
        return WorkshopModalButtonRow.make(
            targets: targets(for: item),
            isInstalled: installedExtras(for: item) != nil,
            canRun: unsupportedOrigin(for: item) == nil,
            ticketState: ticket?.state,
            queuedScreenID: ticket?.target.screenID,
            isBanned: item.isBanned,
            isApplication: item.isApplication,
            isDownloadReady: doctor.isDownloadReady,
            isBusy: downloads.isBusy(item.id)
        )
    }

    private func presentation(for item: WorkshopQueryItem, at now: Date) -> WorkshopDownloadPresentation {
        var presentation = WorkshopDownloadPresentation.make(
            ticketState: wiring.ticket(for: item.id)?.state,
            screenName: ticketScreenName(for: item),
            wallpapersOn: screenManager.wallpapersGloballyEnabled,
            phase: downloads.phase(for: item.id),
            isFetchingDependencies: downloads.fetchingDependencies.contains(item.id),
            fraction: downloads.progress[item.id],
            downloadedBytes: downloads.progressBytes[item.id]?.downloaded,
            totalBytes: downloads.progressBytes[item.id]?.total ?? item.fileSizeBytes,
            bytesPerSecond: downloads.bytesPerSecond(for: item.id, at: now),
            isInstalled: installedExtras(for: item) != nil,
            reportsSave: true,
            blocker: doctor.downloadBlockerMessage,
            transferState: downloads.transferState(for: item.id, at: now)
        )
        if presentation == WorkshopDownloadPresentation(), installedExtras(for: item)?.updateState == .available {
            presentation.status = WorkshopDownloadPresentation.updateAvailableText
        }
        return presentation
    }

    private func unsupportedOrigin(for item: WorkshopQueryItem) -> WPEOrigin? {
        WorkshopModalContent.unsupportedOrigin(
            item: item, installedOrigin: installedExtras(for: item) == nil ? nil : installedEntry?.origin
        )
    }

    private func ticketScreenName(for item: WorkshopQueryItem) -> String {
        guard let ticket = wiring.ticket(for: item.id) else { return "" }
        return DeferredApplyToasts.screenName(for: ticket.target, in: screenManager.screens)
    }

    // MARK: Actions

    private var wiring: WorkshopModalWiring {
        .live(
            session: session, doctor: doctor, screenManager: screenManager,
            sceneCapable: featureCatalog.isEnabled(.scene), undo: undo, toasts: toasts,
            item: { [items, detachedItem] itemID in items.first { $0.id == itemID } ?? detachedItem },
            confirm: { pendingDestructive = $0 }
        )
    }

    private func actions(for item: WorkshopQueryItem) -> WorkshopModalActions {
        WorkshopModalActions(
            press: { wiring.press($0, itemID: item.id) },
            saveOnly: {
                wiring.confirmingReplacement(for: item.id) { [wiring] in wiring.saveOnly(itemID: item.id, replacing: $0) }
            },
            cancelDownload: { wiring.cancelDownload(itemID: item.id) },
            update: {
                wiring.confirmingReplacement(for: item.id) { [wiring] in _ = wiring.downloads.start(item.id, $0) }
            },
            connectSteam: { onConnectSteam() },
            openInSteam: { openURL(item.steamCommunityURL) },
            reveal: { session.matureReveal.reveal(item.id) },
            openItem: { presentedItemID = $0 },
            selectTag: { tag in
                presentedItemID = nil
                Task { await session.browse.browseTag(tag) }
            },
            browseCreator: { steamID, name in
                presentedItemID = nil
                Task { await session.browse.browseCreator(steamID: steamID, name: name) }
            },
            copyText: { text in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                toasts.post(String(localized: "Copied", bundle: .appLanguage), style: .success)
            },
            showDisplay: { id in
                presentedItemID = nil
                showDisplay(id)
            }
        )
    }
}
#endif
