#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import os
import Testing

@Suite("Workshop folder import — queued requests")
@MainActor
struct WorkshopFolderImportCoordinatorTests {
    /// A library whose one project.json does not parse: the project counts as unreadable and nothing
    /// reaches settings.
    private func unreadableLibrary() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkshopFolderImportCoordinatorTests-\(UUID().uuidString)", isDirectory: true)
        let project = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: project.appendingPathComponent("project.json"))
        return root
    }

    @Test(.timeLimit(.minutes(1)))
    func aFolderDroppedWhileImportingIsQueued() async throws {
        let first = try unreadableLibrary()
        let second = try unreadableLibrary()
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        let coordinator = WorkshopFolderImportCoordinator()
        let finished = ImportBatchLog()
        coordinator.onLocalLibraryImported = { _ in finished.batches += 1 }

        coordinator.importProjects(from: [first])
        coordinator.importProjects(from: [second])
        #expect(coordinator.isImporting)
        while coordinator.isImporting {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(finished.batches == 2, "a folder that arrives mid-import must wait its turn, not vanish")
        #expect(coordinator.progress == nil)
    }

    @Test("An import returning after final flush cannot publish history", .timeLimit(.minutes(1)))
    func lateImportCannotWriteAfterTerminationFlush() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("FolderExit-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("project")
        try writeVideoProject(at: folder, workshopID: "late-exit")
        let defaults = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.FolderExit")
        defer { defaults.discard() }
        let manager = SettingsManager(directory: ConfigurationDirectory(root: root.appendingPathComponent("settings")), defaults: defaults.defaults)
        let gate = SuccessfulValidationGate()
        let coordinator = WorkshopFolderImportCoordinator(
            importService: WallpaperEngineImportService(validateVideo: { _ in await gate.park() }, makeBookmark: { Data($0.path.utf8) }),
            settings: manager
        )
        let finished = ImportBatchLog()
        coordinator.onLocalLibraryImported = { _ in finished.batches += 1 }
        coordinator.importProjects(from: [folder])
        try await settle { await gate.entries == 1 }
        #expect(await gate.entries == 1)

        let presetFolder = root.appendingPathComponent("preset")
        try writePresetProject(at: presetFolder)
        coordinator.importProjects(from: [presetFolder])
        coordinator.shutdown()
        coordinator.shutdown()
        coordinator.importProjects(from: [presetFolder])
        #expect(await manager.flushPendingWrites())
        await gate.release()
        try await settle { !coordinator.isImporting }

        #expect(manager.loadGlobalSettings().recentWPEImports.isEmpty)
        #expect(manager.loadGlobalSettings().scenePresets.isEmpty)
        #expect(finished.batches == 0)
        #expect(!manager.persistenceStatus.hasUnsavedChanges)
        await TestScratch.discard(root, flushing: manager)
    }

    @Test("A rescan of a library past 200 items imports nothing new", .timeLimit(.minutes(1)))
    func rescanOfLargeLibraryKeepsEveryItem() async throws {
        let itemCount = 201
        let steam = try SteamDownloads(itemCount: itemCount)
        defer { steam.discard() }
        let defaults = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.LargeLibraryScan")
        defer { defaults.discard() }
        let root = steam.root.appendingPathComponent("settings")
        let manager = SettingsManager(directory: ConfigurationDirectory(root: root), defaults: defaults.defaults)
        let toastCenter = WorkshopToastCenter()
        // Real bookmarks: the scan only counts an item as known when its source bookmark resolves.
        let coordinator = WorkshopFolderImportCoordinator(
            importService: WallpaperEngineImportService(validateVideo: { _ in }, makeBookmark: { try? $0.bookmarkData() }),
            settings: manager,
            toastCenter: toastCenter
        )

        await coordinator.ingestExistingDownloads(using: steam.doctor)
        #expect(toastCenter.lastEvent?.message == WorkshopFolderImportCoordinator.syncSummary(added: itemCount, repaired: 0))
        let firstToast = toastCenter.lastEvent?.token
        let firstImportedAt = Dictionary(
            uniqueKeysWithValues: manager.loadGlobalSettings().recentWPEImports.map { ($0.origin.workshopID, $0.importedAt) }
        )

        await coordinator.ingestBoundLibraryDownloads(using: steam.doctor)
        let recent = manager.loadGlobalSettings().recentWPEImports
        #expect(toastCenter.lastEvent?.token == firstToast, "the second scan re-imported items it had already imported")
        #expect(recent.count == itemCount)
        #expect(firstImportedAt.count == itemCount)
        for entry in recent {
            #expect(entry.importedAt == firstImportedAt[entry.origin.workshopID], "item \(entry.origin.workshopID) was re-imported")
        }
        await TestScratch.discard(root, flushing: manager)
    }

    // MARK: - One Workshop id, one library entry

    @Test(
        "A Workshop id already in the library from another folder is not imported again",
        .timeLimit(.minutes(1)),
        arguments: [("local", "steam"), ("steam", "local"), ("local", "local-again")]
    )
    func importOfAnIDHeldByAnotherFolderIsAConflict(existing: String, incoming: String) async throws {
        let library = try ConflictLibrary()
        try library.coordinator.importProjects(from: [library.project(existing, title: "Already held")])
        try await settle { !library.coordinator.isImporting }
        let before = library.manager.loadGlobalSettings().recentWPEImports
        #expect(before.count == 1)
        let imported = ImportBatchLog()
        library.coordinator.onLocalLibraryImported = { imported.batches += $0 }

        try library.coordinator.importProjects(from: [library.project(incoming, title: "Incoming")])
        try await settle { !library.coordinator.isImporting }

        #expect(library.manager.loadGlobalSettings().recentWPEImports == before, "a second folder holding the id was imported over or beside the first")
        #expect(imported.batches == 0)
        let toast = try #require(library.toastCenter.lastEvent)
        #expect(!toast.isSuccess)
        #expect(toast.message.contains("Already held"), "the toast did not name the item already in the library: \(toast.message)")
        await library.discard()
    }

    @Test("A Workshop visit after a scan with an unreadable item scans again", .timeLimit(.minutes(1)))
    func aScanWithAnUnreadableItemIsNotTreatedAsDone() async throws {
        let scans = try CountedScans()
        let broken = SteamLibraryPaths.workshopContentRoot(steamRoot: scans.steam.root)
            .appendingPathComponent("9900000001", isDirectory: true)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: broken.appendingPathComponent("project.json"))
        await scans.visit()
        #expect(scans.manager.loadGlobalSettings().recentWPEImports.count == 1)
        _ = scans.takeResolves()

        await scans.visit()

        #expect(scans.takeResolves() > 0, "a scan that could not read an item counted as finished, so the next visit skipped it")
        await scans.discard()
    }

    // MARK: - Library scan without the Workshop page

    @Test("The launch scan imports the bound library's downloads without SteamCMD", .timeLimit(.minutes(1)))
    func launchScanImportsTheBoundLibrary() async throws {
        let steam = try SteamDownloads(itemCount: 2)
        let library = try ConflictLibrary()
        defer { steam.discard() }
        #expect(!steam.doctor.hasBoundBinary)

        await library.coordinator.ingestBoundLibraryDownloads(using: steam.doctor)

        #expect(library.importedIDs == Set(steam.itemFolders.map(\.lastPathComponent)))
        await library.discard()
    }

    @Test("A Steam library whose content folder is gone keeps every entry", .timeLimit(.minutes(1)))
    func unpluggedLibraryKeepsEntries() async throws {
        let scan = try await scanAfterSteamRemovedItem(removingContentRoot: true) { _ in appWorkshopACF(installed: []) }
        #expect(scan.remaining == [scan.itemID])
        #expect(scan.removed.isEmpty)
    }

    @Test("A missing or truncated acf keeps every entry", .timeLimit(.minutes(1)), arguments: [false, true])
    func unreadableACFKeepsEntries(truncated: Bool) async throws {
        let scan = try await scanAfterSteamRemovedItem { _ in
            truncated ? String(appWorkshopACF(installed: ["1"]).prefix(70)) : nil
        }
        #expect(scan.remaining == [scan.itemID])
        #expect(scan.removed.isEmpty)
    }

    private struct VanishedItemScan {
        let itemID: String
        let remaining: [String]
        let removed: [String]
        let tombstones: [String]
    }

    /// Imports one Steam download with an acf listing it, deletes its folder, writes the acf `acf(itemID)` returns (keeps the listing for nil), and scans again.
    private func scanAfterSteamRemovedItem(
        removingContentRoot: Bool = false,
        acf: (String) -> String?
    ) async throws -> VanishedItemScan {
        let steam = try SteamDownloads()
        let library = try ConflictLibrary(removedIDs: RemovedIDs())
        defer { steam.discard() }
        let folder = steam.itemFolders[0]
        let itemID = folder.lastPathComponent
        try writeAppWorkshopACF(appWorkshopACF(installed: [itemID]), steamRoot: steam.root)
        await library.coordinator.ingestExistingDownloads(using: steam.doctor)
        #expect(library.manager.loadGlobalSettings().recentWPEImports.map(\.origin.steamFolderItemID) == [itemID])
        // Records the baseline listing the item, as the prune after its download would.
        await library.coordinator.pruneSteamDeletedImports(using: steam.doctor)

        try FileManager.default.removeItem(at: removingContentRoot ? folder.deletingLastPathComponent() : folder)
        if let text = acf(itemID) {
            try writeAppWorkshopACF(text, steamRoot: steam.root)
        }
        await library.coordinator.ingestExistingDownloads(using: steam.doctor)

        let settings = library.manager.loadGlobalSettings()
        await library.discard()
        return VanishedItemScan(
            itemID: itemID,
            remaining: settings.recentWPEImports.map(\.origin.workshopID),
            removed: library.removedIDs?.ids ?? [],
            tombstones: settings.deletedWorkshopIDs
        )
    }

    private func importer(parkingOn gate: ValidationGate) -> WallpaperEngineImportService {
        WallpaperEngineImportService(
            validateVideo: { _ in try await gate.park() },
            makeBookmark: { url in Data(url.path.utf8) }
        )
    }

    /// Gives up after two seconds so a stuck importer fails the next expectation instead of the time limit.
    private func settle(_ done: () async -> Bool) async throws {
        for _ in 0 ..< 200 {
            if await done() {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

private func writeVideoProject(at folder: URL, workshopID: String, title: String = "Held") throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let manifest = #"{"workshopid":"\#(workshopID)","title":"\#(title)","type":"video","file":"video.mp4"}"#
    try Data(manifest.utf8).write(to: folder.appendingPathComponent("project.json"))
    try Data([0x00]).write(to: folder.appendingPathComponent("video.mp4"))
}

func appWorkshopACF(installed ids: [String]) -> String {
    let items = ids.map { "\t\t\"\($0)\"\n\t\t{\n\t\t\t\"size\"\t\t\"1\"\n\t\t}\n" }.joined()
    return "\"AppWorkshop\"\n{\n\t\"appid\"\t\t\"431960\"\n\t\"WorkshopItemsInstalled\"\n\t{\n\(items)\t}\n"
        + "\t\"WorkshopItemDetails\"\n\t{\n\(items)\t}\n}\n"
}

func writeAppWorkshopACF(_ text: String, steamRoot: URL) throws {
    try Data(text.utf8).write(to: steamRoot.appendingPathComponent("steamapps/workshop/appworkshop_431960.acf"))
}

/// Ids the coordinator asked to drop as deleted by Steam.
@MainActor
private final class RemovedIDs {
    var ids: [String] = []
}

private func writePresetProject(at folder: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let manifest = #"{"workshopid":"3471679253","title":"Preset","dependency":"3470764447","preset":{}}"#
    try Data(manifest.utf8).write(to: folder.appendingPathComponent("project.json"))
}

/// A scratch Steam library holding downloaded video items, and a doctor bound to it.
@MainActor
private struct SteamDownloads {
    let root: URL
    let itemFolders: [URL]
    let suite: TestScratch.DefaultsSuite
    let doctor: SteamCMDDoctorService

    init(itemCount: Int = 1, function: String = #function) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkshopFolderImportCoordinatorTests-\(UUID().uuidString)", isDirectory: true)
        self.root = root
        let firstID = UInt64.random(in: 9_000_000_000 ... 9_899_999_999)
        itemFolders = (0 ..< UInt64(itemCount)).map {
            SteamLibraryPaths.workshopContentRoot(steamRoot: root).appendingPathComponent(String(firstID + $0), isDirectory: true)
        }
        for folder in itemFolders {
            try writeVideoProject(at: folder, workshopID: folder.lastPathComponent)
        }
        suite = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.WorkshopFolderImportCoordinator", function: function)
        doctor = SteamCMDDoctorService(defaults: suite.defaults)
        doctor.workdirBookmarkData = try root.bookmarkData()
    }

    func discard() {
        suite.discard()
        try? FileManager.default.removeItem(at: root)
    }
}

/// A coordinator over a scratch library with real bookmarks: only an entry whose folder still resolves can conflict.
@MainActor
private struct ConflictLibrary {
    static let itemID = "2585024298"
    let root: URL
    let suite: TestScratch.DefaultsSuite
    let manager: SettingsManager
    let toastCenter = WorkshopToastCenter()
    let coordinator: WorkshopFolderImportCoordinator
    /// Set when the coordinator may drop entries Steam deleted; it then removes them from `manager` without a tombstone.
    let removedIDs: RemovedIDs?

    init(removedIDs: RemovedIDs? = nil, function: String = #function) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("FolderConflict-\(UUID().uuidString)", isDirectory: true)
        suite = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.FolderConflict", function: function)
        let manager = SettingsManager(directory: ConfigurationDirectory(root: root.appendingPathComponent("settings")), defaults: suite.defaults)
        self.manager = manager
        self.removedIDs = removedIDs
        coordinator = WorkshopFolderImportCoordinator(
            importService: WallpaperEngineImportService(validateVideo: { _ in }, makeBookmark: { try? $0.bookmarkData() }),
            settings: manager,
            toastCenter: toastCenter,
            defaults: suite.defaults,
            removeVanishedImport: { entry in
                guard let removedIDs else {
                    Issue.record("the scan removed \(entry.origin.workshopID) where no removal was expected")
                    return false
                }
                removedIDs.ids.append(entry.origin.workshopID)
                return manager.removeWPEImport(
                    workshopID: entry.origin.workshopID,
                    matchingImportedAt: entry.importedAt,
                    recordingDeleteTombstone: false
                )
            }
        )
    }

    /// `steam` is the item's folder in Steam's Workshop layout; any other name is a local folder whose manifest carries the id.
    func project(_ name: String, title: String) throws -> URL {
        let folder = name == "steam"
            ? SteamLibraryPaths.workshopContentRoot(steamRoot: root).appendingPathComponent(Self.itemID, isDirectory: true)
            : root.appendingPathComponent("Wallpapers/\(name)", isDirectory: true)
        try writeVideoProject(at: folder, workshopID: Self.itemID, title: title)
        return folder
    }

    var importedIDs: Set<String> {
        Set(manager.loadGlobalSettings().recentWPEImports.map(\.origin.workshopID))
    }

    func discard() async {
        suite.discard()
        await TestScratch.discard(root, flushing: manager)
    }
}

/// Workshop page visits over one Steam download. A scan resolves every history bookmark and a skipped visit none,
/// so `takeResolves()` tells them apart; with `parksImports`, imports park on `gate` and `gate.entries` counts them.
@MainActor
private struct CountedScans {
    let steam: SteamDownloads
    let suite: TestScratch.DefaultsSuite
    let manager: SettingsManager
    let gate: ValidationGate
    let coordinator: WorkshopFolderImportCoordinator
    private let resolves: OSAllocatedUnfairLock<Int>

    init(parksImports: Bool = false, function: String = #function) throws {
        steam = try SteamDownloads(function: function)
        suite = try TestScratch.defaultsSuite(prefix: "LiveWallpaperTests.CountedScans", function: function)
        let resolves = OSAllocatedUnfairLock(initialState: 0)
        self.resolves = resolves
        let manager = SettingsManager(
            directory: ConfigurationDirectory(root: steam.root.appendingPathComponent("settings")),
            defaults: suite.defaults,
            bookmarkResolver: SecurityScopedBookmarkResolver(
                resolveData: { data in
                    resolves.withLock { $0 += 1 }
                    var isStale = false
                    let url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale)
                    return (url, isStale)
                },
                refreshData: { try $0.bookmarkData() }
            )
        )
        self.manager = manager
        let gate = ValidationGate()
        self.gate = gate
        coordinator = WorkshopFolderImportCoordinator(
            importService: WallpaperEngineImportService(
                validateVideo: { [gate] _ in
                    if parksImports {
                        try await gate.park()
                    }
                },
                makeBookmark: { try? $0.bookmarkData() }
            ),
            settings: manager,
            toastCenter: WorkshopToastCenter(),
            defaults: suite.defaults
        )
    }

    func visit() async {
        await coordinator.ingestExistingDownloads(using: steam.doctor)
    }

    /// History bookmarks resolved since the last call.
    func takeResolves() -> Int {
        resolves.withLock { count in
            defer { count = 0 }
            return count
        }
    }

    func discard() async {
        suite.discard()
        await TestScratch.discard(steam.root.appendingPathComponent("settings"), flushing: manager)
        steam.discard()
    }
}

/// Parks every video validation until released; afterwards each one fails at once, so nothing is recorded.
private actor ValidationGate {
    private(set) var entries = 0
    private var parked: [CheckedContinuation<Void, any Error>] = []
    private var isReleased = false

    func park() async throws {
        entries += 1
        guard !isReleased else { throw CancellationError() }
        try await withCheckedThrowingContinuation { parked.append($0) }
    }

    func release() {
        isReleased = true
        for continuation in parked {
            continuation.resume(throwing: CancellationError())
        }
        parked = []
    }
}

private actor SuccessfulValidationGate {
    private(set) var entries = 0
    private var continuation: CheckedContinuation<Void, Never>?

    func park() async {
        entries += 1
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
private final class ImportBatchLog {
    var batches = 0
}
#endif
