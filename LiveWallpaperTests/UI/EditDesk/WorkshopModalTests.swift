#if !LITE_BUILD
import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

@Suite("Workshop modal — bottom-row state, status line, paging and source shape")
@MainActor
struct WorkshopModalTests {
    // MARK: Bottom row

    private let left = ModalActions.Display(id: 1, name: "Left", frame: CGRect(x: -1440, y: 0, width: 1440, height: 900))
    private let right = ModalActions.Display(id: 2, name: "Right", frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))

    /// `extra` adds displays to the right of the two every row has.
    private func row(
        installed: Bool = false, canRun: Bool = true, ticket: DeferredApplyCoordinator.State? = nil,
        queued: CGDirectDisplayID? = nil, banned: Bool = false, ready: Bool = true, busy: Bool = false,
        activeOn: Set<CGDirectDisplayID> = [], extra: [ModalActions.Display] = []
    ) -> WorkshopModalButtonRow {
        WorkshopModalButtonRow.make(
            targets: WorkshopModalTargets.make(displays: [left, right] + extra, activeOn: activeOn),
            isInstalled: installed, canRun: canRun, ticketState: ticket, queuedScreenID: queued,
            isBanned: banned, isDownloadReady: ready, isBusy: busy
        )
    }

    private func pressable(_ row: WorkshopModalButtonRow) -> [CGDirectDisplayID] {
        row.targets.filter { ModalDisplayButtons.isEnabled($0, canApply: row.canPress, mode: row.mode) }.map(\.id)
    }

    private func preparing(_ row: WorkshopModalButtonRow) -> [CGDirectDisplayID] {
        row.targets.filter(\.isPreparing).map(\.id)
    }

    private func leading(_ row: WorkshopModalButtonRow) -> CGDirectDisplayID? {
        row.targets.first(where: \.isPrimary)?.id
    }

    /// The buttons as the row draws them, left to right, and what goes under Other Displays.
    private func layout(_ row: WorkshopModalButtonRow) -> (buttons: [CGDirectDisplayID], menu: [CGDirectDisplayID]) {
        let split = ModalGeometry.applyButtons(targets: row.targets)
        return (split.buttons.map(\.id), split.overflow.map(\.id))
    }

    @Test("A queued display unplugged mid-download is not swapped for another display, and the status line keeps its name")
    func unpluggedQueuedDisplayIsNotSwappedForAnother() {
        let unplugged = row(ticket: .waiting, queued: 3, busy: true)
        #expect(leading(unplugged) == nil, "leading with another display would say the ticket goes there")
        #expect(preparing(unplugged).isEmpty)
        #expect(pressable(unplugged) == [1, 2])
        let name = "Studio"
        #expect(presentation(.waiting, phase: .downloading, screenName: name).status
            == String(localized: "Will apply to \(name) when done", bundle: .appLanguage))
    }

    // MARK: Status line

    private func presentation(
        _ ticketState: DeferredApplyCoordinator.State?, phase: WorkshopDownloadCoordinator.DownloadPhase,
        fetching: Bool = false, fraction: Double? = nil, installed: Bool = false, screenName: String = "",
        blocker: String? = nil
    ) -> WorkshopDownloadPresentation {
        WorkshopDownloadPresentation.make(
            ticketState: ticketState, screenName: screenName, wallpapersOn: true, phase: phase,
            isFetchingDependencies: fetching, fraction: fraction, downloadedBytes: nil, totalBytes: nil,
            bytesPerSecond: nil, isInstalled: installed, reportsSave: true, blocker: blocker
        )
    }

    @Test("A later transfer of the same item shows its live progress over the last ticket's result")
    func liveTransferOutranksASettledTicket() {
        let settled = DeferredApplyCoordinator.State.downloadOnly(.failed(reason: "Offline"))
        let downloading = presentation(settled, phase: .downloading, fraction: 0.25, installed: true)
        #expect(downloading.progress == .fraction(0.25))
        #expect(downloading.status == String(localized: "Downloading…", bundle: .appLanguage))
        #expect(!downloading.isFailure)
        #expect(presentation(settled, phase: .importing, installed: true).status == String(localized: "Importing…", bundle: .appLanguage))
        #expect(
            presentation(settled, phase: .importing, fetching: true, installed: true).status
                == String(localized: "Downloading required items…", bundle: .appLanguage)
        )
        let applied = DeferredApplyCoordinator.State.finished(ApplyReport(outcome: .applied, exitedSpanMode: false))
        #expect(presentation(applied, phase: .downloading, fraction: 0.25, installed: true).progress == .fraction(0.25))
        // Control: with nothing of the item in flight the line reports the ticket's result.
        let result = presentation(settled, phase: .succeeded, installed: true)
        #expect(result.status == "Offline")
        #expect(result.isFailure)
    }

    @Test("An entry recorded under a copied manifest's old id is still the Steam item whose folder it came from")
    func legacyManifestIDEntryIsInstalledForItsSteamFolder() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("modal-legacy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func origin(inFolder relativePath: String) throws -> WPEOrigin {
            let folder = root.appendingPathComponent(relativePath, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return WPEOrigin(
                workshopID: "2585024298", title: "Lunar Tear [4K]", originalType: .scene,
                sourceFolderBookmark: try #require(ResourceUtilities.createBookmark(for: folder)),
                cacheRelativePath: nil, previewFileName: nil
            )
        }
        func mode(for origin: WPEOrigin) -> ModalDisplayButtons.Mode {
            row(installed: WorkshopModalContent.isInstalled(
                hasLibraryEntry: origin.matchesWorkshopItem("3159206868"), isDownloading: false, isFetchingDependencies: false
            )).mode
        }

        let steam = try origin(inFolder: "steamapps/workshop/content/431960/3159206868")
        #expect(mode(for: steam) == .apply)
        #expect(steam.matchesWorkshopItem("2585024298"))
        // Control: outside Steam's layout a numeric folder name says nothing about the item.
        #expect(mode(for: try origin(inFolder: "3159206868")) == .download)

    }

    private func item(posted: Date, isBanned: Bool = false) throws -> WorkshopQueryItem {
        try WorkshopQueryItem(
            id: 42, rawTitle: "Rain", shortDescription: "", creatorID: "76561198000000000", creatorPersonaName: "kaze",
            previewImageURL: nil, fileSizeBytes: 95_500_000, timeUpdated: posted,
            subscriptionCount: 2900, viewCount: 1300, favoriteCount: 134,
            rating: .score(0.68, votesUp: 36, votesDown: 17), timeCreated: posted, tags: ["Scene", "3840 x 2160"],
            visibility: .public, isBanned: isBanned,
            steamCommunityURL: #require(URL(string: "https://steamcommunity.com/sharedfiles/filedetails/?id=42"))
        )
    }

    // MARK: Source contract

    /// `#expect(source.contains(…))` prints the whole file when it fails; this keeps a miss to one line.
    private func has(_ needle: String, in source: String) -> Bool {
        source.contains(needle)
    }
}
#endif
