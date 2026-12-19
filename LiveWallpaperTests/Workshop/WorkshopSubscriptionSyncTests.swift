#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import Testing

@Suite("Workshop subscription sync", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct WorkshopSubscriptionSyncTests {
    private let itemID: UInt64 = 42

    @Test("First subscription sync submits five missing items through three slots and imports every item")
    func firstBatchUsesThreeSlotsAndImportsAll() async throws {
        let fixture = try SyncFixture()
        try await TestScratch.withCleanup { await fixture.discard() } operation: {
            let ids: [UInt64] = [101, 102, 103, 104, 105]
            let batch = try SubscriptionBatchDownloader(root: fixture.root.appendingPathComponent("batch"), ids: ids)
            fixture.listing.ids = ids
            await fixture.sync.refresh(using: fixture.doctor)
            #expect(fixture.sync.downloadableSelection() == ids)
            fixture.sync.downloadSelected(using: batch)
            #expect(await waitUntil { batch.started.count == 3 })
            #expect(Set(batch.started) == Set(ids.prefix(3)))
            batch.release(ids[1])
            #expect(await waitUntil { batch.started.count == 4 })
            #expect(batch.started.last == ids[3])
            batch.release(ids[0])
            #expect(await waitUntil { batch.started.count == 5 })
            for id in ids {
                batch.release(id)
            }
            #expect(await waitUntil { ids.allSatisfy { fixture.downloads.phase(for: $0) == .succeeded && !fixture.downloads.isBusy($0) } })
            #expect(Set(fixture.settings.loadGlobalSettings().recentWPEImports.map(\.origin.workshopID)) == Set(ids.map(String.init)))
        }
    }

    @Test("An item SteamCMD installs while the subscription list is read is not missing")
    func installedDuringListingIsNotMissing() async throws {
        let fixture = try SyncFixture()
        await TestScratch.withCleanup { await fixture.discard() } operation: {
            fixture.listing.ids = [itemID]
            fixture.listing.installsBeforeAnswering = SteamLibraryPaths.workshopContentRoot(steamRoot: fixture.root)
                .appendingPathComponent(String(itemID), isDirectory: true)

            await fixture.sync.refresh(using: fixture.doctor)

            #expect(fixture.sync.phase == .ready(missing: []))
        }
    }

    @Test("A workshop folder that cannot be read fails the check instead of listing every item as missing")
    func unreadableContentFolderFailsCheck() async throws {
        let fixture = try SyncFixture()
        try await TestScratch.withCleanup { await fixture.discard() } operation: {
            try fixture.installInLibrary(itemID)
            try fixture.setContentFolderPermissions(0o000)
            fixture.listing.ids = [itemID]

            await fixture.sync.refresh(using: fixture.doctor)

            guard case .failed = fixture.sync.phase else {
                Issue.record("an unreadable library was read as empty, got \(fixture.sync.phase)")
                return
            }
            #expect(fixture.sync.requiresLibraryAccess, "the sheet offers no way to authorize the library again")
        }
    }

    @Test("A subscription read the connector cancelled says so instead of showing its raw output")
    func cancelledReadReportsCancellation() async throws {
        let fixture = try SyncFixture()
        await TestScratch.withCleanup { await fixture.discard() } operation: {
            fixture.listing.ids = []
            fixture.listing.outcome = .cancelled

            await fixture.sync.refresh(using: fixture.doctor)

            #expect(fixture.sync.phase == .failed(String(localized: "Reading your subscriptions was cancelled.", bundle: .appLanguage)))
        }
    }

    @Test("A check that fails mid-download keeps the download active and cancellable")
    func failedCheckKeepsActiveDownload() async throws {
        let fixture = try SyncFixture(parks: true)
        await TestScratch.withCleanup { await fixture.discard() } operation: {
            fixture.listing.ids = [itemID]
            await fixture.sync.refresh(using: fixture.doctor)
            fixture.sync.downloadSelected(using: fixture.downloader)
            #expect(await waitUntil { fixture.downloader.isParked })

            fixture.listing.ids = nil
            await fixture.sync.refresh(using: fixture.doctor)
            guard case .failed = fixture.sync.phase else {
                Issue.record("the check was expected to fail, got \(fixture.sync.phase)")
                fixture.downloader.release()
                return
            }

            #expect(fixture.sync.hasActiveDownloads, "a failed check hid the running download")
            #expect(fixture.sync.rows == [itemID])
            fixture.sync.cancelDownloads()
            #expect(!fixture.downloads.isBusy(itemID), "Cancel downloads left the running download alone")
            #expect(!fixture.sync.hasActiveDownloads)
            fixture.downloader.release()
        }
    }

    @Test("A missing subscription offers no download until its metadata fetch settles, and never for an Application")
    func noDownloadBeforeMetadataIsKnown() async throws {
        let fixture = try SyncFixture()
        await TestScratch.withCleanup { await fixture.discard() } operation: {
            fixture.listing.ids = [itemID]
            fixture.metadata.tags = ["Application"]
            fixture.metadata.holds = true
            let refresh = Task { await fixture.sync.refresh(using: fixture.doctor) }
            #expect(await waitUntil { fixture.metadata.isHeld })
            #expect(fixture.sync.phase == .ready(missing: [itemID]))

            #expect(fixture.sync.downloadableSelection().isEmpty, "an item was offered for download before its tags were known")
            fixture.sync.downloadSelected(using: fixture.downloader)
            #expect(!fixture.downloads.isBusy(itemID), "an item whose tags were not known yet started downloading")

            fixture.metadata.release()
            await refresh.value
            fixture.sync.downloadSelected(using: fixture.downloader)
            guard case .failed = fixture.downloads.phase(for: itemID) else {
                Issue.record("an Application item was not refused, got \(fixture.downloads.phase(for: itemID))")
                return
            }

            fixture.metadata.tags = nil
            await fixture.sync.refresh(using: fixture.doctor)
            #expect(fixture.sync.downloadableSelection() == [itemID], "an item whose metadata could not be read was held back")
        }
    }

    @Test("Metadata that arrives after a newer check started does not overwrite that check")
    func staleMetadataIsDiscarded() async throws {
        let fixture = try SyncFixture()
        await TestScratch.withCleanup { await fixture.discard() } operation: {
            fixture.listing.ids = [itemID]
            fixture.metadata.tags = ["Application"]
            fixture.metadata.holds = true
            let staleRefresh = Task { await fixture.sync.refresh(using: fixture.doctor) }
            #expect(await waitUntil { fixture.metadata.isHeld })

            fixture.metadata.holds = false
            fixture.metadata.tags = nil
            await fixture.sync.refresh(using: fixture.doctor)
            fixture.metadata.release()
            await staleRefresh.value

            #expect(fixture.sync.title(for: itemID) == String(itemID), "the earlier check's title replaced the newer check's")
            fixture.sync.downloadSelected(using: fixture.downloader)
            if case .failed = fixture.downloads.phase(for: itemID) {
                Issue.record("the earlier check's Application tag refused an item the newer check could not classify")
            }
        }
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0 ..< 200 {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}

@MainActor
private final class SubscriptionBatchDownloader: WorkshopItemDownloading {
    let root: URL
    private(set) var started: [UInt64] = []
    private var gates: [UInt64: CheckedContinuation<Void, Never>] = [:]

    init(root: URL, ids: [UInt64]) throws {
        self.root = root
        for id in ids {
            let folder = root.appendingPathComponent(String(id))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(#"{"workshopid":"\#(id)","title":"Item \#(id)","type":"video","file":"video.mp4"}"#.utf8).write(to: folder.appendingPathComponent("project.json"))
            try Data([0x00]).write(to: folder.appendingPathComponent("video.mp4"))
        }
    }

    func downloadWorkshopItem<Imported: Sendable>(_ itemID: UInt64, onProgress _: SteamCMDDoctorService.SteamCMDProgressHandler?, onContentReady: @MainActor @Sendable (URL) async -> Imported) async -> WorkshopItemDownloadResult<Imported> {
        started.append(itemID)
        await withCheckedContinuation { gates[itemID] = $0 }
        return await .imported(onContentReady(root.appendingPathComponent(String(itemID))))
    }

    func release(_ itemID: UInt64) {
        gates.removeValue(forKey: itemID)?.resume()
    }
}

/// nil `ids` stands for a connector that did not answer.
@MainActor
private final class SubscriptionListing {
    var ids: [UInt64]?
    var outcome: SteamSubscribedItemsResult.Outcome = .listed
    /// A folder the listing creates before it answers, as SteamCMD finishing a download during the read would.
    var installsBeforeAnswering: URL?
}

@MainActor
private final class SubscriptionMetadata {
    var tags: [String]? = ["Video"]
    var holds = false
    private var gate: CheckedContinuation<Void, Never>?

    var isHeld: Bool {
        gate != nil
    }

    func fetch(_ ids: [UInt64]) async -> [UInt64: Result<SteamWorkshopMetadata, SteamWorkshopMetadataError>] {
        let tags = tags
        if holds {
            await withCheckedContinuation { gate = $0 }
        }
        return Dictionary(uniqueKeysWithValues: ids.map { id in
            guard let tags else { return (id, .failure(.itemNotFound)) }
            return (id, .success(SteamWorkshopMetadata(
                publishedFileID: id, title: "Item \(id)", shortDescription: "", creatorID: nil, creatorPersonaName: nil,
                previewImageURL: nil, fileSizeBytes: nil, timeUpdated: nil, timeCreated: nil, visibility: .public,
                isBanned: false, appID: 431_960, steamCommunityURL: WorkshopCommunityURL.item(itemID: id), tags: tags,
                subscriptionCount: nil, viewCount: nil, favoriteCount: nil
            )))
        })
    }

    func release() {
        holds = false
        gate?.resume()
        gate = nil
    }
}

/// Delivers the video project in `folder`; `parks` holds the download until `release()`.
@MainActor
private final class SyncDownloader: WorkshopItemDownloading {
    private let folder: URL
    private let parks: Bool
    private var gate: CheckedContinuation<Void, Never>?

    init(folder: URL, parks: Bool) {
        self.folder = folder
        self.parks = parks
    }

    var isParked: Bool {
        gate != nil
    }

    func downloadWorkshopItem<Imported: Sendable>(
        _: UInt64,
        onProgress _: SteamCMDDoctorService.SteamCMDProgressHandler?,
        onContentReady: @MainActor @Sendable (URL) async -> Imported
    ) async -> WorkshopItemDownloadResult<Imported> {
        if parks {
            await withCheckedContinuation { gate = $0 }
        }
        return await .imported(onContentReady(folder))
    }

    func release() {
        gate?.resume()
        gate = nil
    }
}

@MainActor
private final class SyncFixture {
    let root: URL
    let steamSuite: TestScratch.DefaultsSuite
    let librarySuite: TestScratch.DefaultsSuite
    let settings: SettingsManager
    let doctor: SteamCMDDoctorService
    let downloader: SyncDownloader
    let downloads: WorkshopDownloadCoordinator
    let listing: SubscriptionListing
    let metadata: SubscriptionMetadata
    let sync: WorkshopSubscriptionSync

    init(parks: Bool = false, function: String = #function) throws {
        // An app-home fixture needs no external sandbox extension. The missing-grant case clears its bookmark.
        let root = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Caches/SubscriptionSync-\(UUID().uuidString)", isDirectory: true)
        self.root = root
        let source = root.appendingPathComponent("source/42", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data(#"{"workshopid":"42","title":"Item","type":"video","file":"video.mp4"}"#.utf8)
            .write(to: source.appendingPathComponent("project.json"))
        try Data([0x00]).write(to: source.appendingPathComponent("video.mp4"))
        try FileManager.default.createDirectory(
            at: SteamLibraryPaths.workshopContentRoot(steamRoot: root), withIntermediateDirectories: true
        )

        let steamSuite = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.SubscriptionSync.Steam", function: function)
        let librarySuite = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.SubscriptionSync.Library", function: function)
        self.steamSuite = steamSuite
        self.librarySuite = librarySuite
        let doctor = SteamCMDDoctorService(defaults: steamSuite.defaults)
        doctor.workdirBookmarkData = try root.bookmarkData()
        doctor.username = "tester"
        self.doctor = doctor
        let settings = SettingsManager(
            directory: ConfigurationDirectory(root: root.appendingPathComponent("settings")), defaults: librarySuite.defaults
        )
        self.settings = settings
        downloader = SyncDownloader(folder: source, parks: parks)
        let downloads = WorkshopDownloadCoordinator(
            importService: WallpaperEngineImportService(validateVideo: { _ in }, makeBookmark: { try? $0.bookmarkData() }),
            repositoryCoordinator: WorkshopRepositoryCoordinator(),
            settings: settings,
            toasts: WorkshopToastCenter(),
            cancelSteamCMD: { _ in }
        )
        self.downloads = downloads
        let listing = SubscriptionListing()
        self.listing = listing
        let metadata = SubscriptionMetadata()
        self.metadata = metadata
        sync = WorkshopSubscriptionSync(
            fetchMetadata: { await metadata.fetch($0) },
            downloads: downloads,
            queue: WorkshopDownloadQueue(downloads: downloads),
            listSubscriptions: { _ in
                if let folder = listing.installsBeforeAnswering {
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                }
                guard let ids = listing.ids else { return .failure(.fixture()) }
                return .success(SteamSubscribedItemsResult(outcome: listing.outcome, workshopIDs: ids.map(String.init), diagnosticTail: ""))
            }
        )
    }

    var contentFolder: URL {
        SteamLibraryPaths.workshopContentRoot(steamRoot: root)
    }

    func installInLibrary(_ itemID: UInt64) throws {
        try FileManager.default.createDirectory(
            at: contentFolder.appendingPathComponent(String(itemID), isDirectory: true),
            withIntermediateDirectories: true
        )
    }

    func setContentFolderPermissions(_ mode: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: contentFolder.path(percentEncoded: false))
    }

    func discard() async {
        // An unreadable folder would block removing the scratch root.
        try? setContentFolderPermissions(0o755)
        metadata.release()
        steamSuite.discard()
        librarySuite.discard()
        await TestScratch.discard(root, flushing: settings)
    }
}
#endif
