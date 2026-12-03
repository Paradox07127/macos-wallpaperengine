#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Steam connector failure reporting")
struct SteamConnectorFailureSurfacingTests {
    @Test func failedDeleteKeepsHistoryAndBookmarks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = SteamLibraryPaths.workshopContentRoot(steamRoot: root).appendingPathComponent("100")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bookmark = try folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        let entry = WPEHistoryEntry(origin: WPEOrigin(
            workshopID: "100", title: "Fixture", originalType: .scene,
            sourceFolderBookmark: bookmark, cacheRelativePath: nil, previewFileName: nil
        ), importedAt: Date())
        let model = InstalledLibraryModel(dependencies: .init(
            loadEntries: { [entry] }, loadRemoteUpdateEpochs: { [:] }, saveRemoteUpdateEpochs: { _ in },
            loadLastUpdateCheckEpoch: { Date.now.timeIntervalSince1970 }, saveLastUpdateCheckEpoch: { _ in },
            makeMetadataService: { SteamWorkshopMetadataService() }, now: Date.init
        ))
        model.onAppear()
        defer { model.onDisappear() }
        var historyRemoved = false
        var bookmarkRemoved = false
        model.performDelete(entry, services: .init(
            containsBookmark: { _ in true }, removeBookmarks: { _ in bookmarkRemoved = true },
            removeImportIfMatching: { _ in
                historyRemoved = true
                return true
            },
            isMutating: { _ in false },
            deleteSharedRepositoryItem: { origin in
                let request = Task { @MainActor in
                    withUnsafeCurrentTask { $0?.cancel() }
                    return try await SteamConnectorClient.deleteWorkshopItem(workshopID: origin.workshopID, libraryPath: root.path)
                }
                return try await request.value
            }
        ))

        let deadline = ContinuousClock.now + .seconds(5)
        while model.errorMessage == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.errorMessage == SteamConnectorFailure.fixture(.cancelled).userFacingReason)
        #expect(!historyRemoved)
        #expect(!bookmarkRemoved)
    }

    @Test func failedAccountDiscoveryShowsItsReason() async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "connector-discovery")
        defer { scratch.discard() }
        let controller = WorkshopSetupController(doctor: SteamCMDDoctorService(defaults: scratch.defaults), defaults: scratch.defaults)
        await Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await controller.loadAccounts()
        }.value
        #expect(controller.setupError == SteamConnectorFailure.fixture(.cancelled).userFacingReason)
        #expect(controller.accountDetail == String(localized: "No account selected", bundle: .appLanguage))
    }

    @Test func failedClearKeepsManualBinding() async throws {
        let scratch = try TestScratch.defaultsSuite(prefix: "connector-clear")
        defer { scratch.discard() }
        let controller = WorkshopSetupController(doctor: SteamCMDDoctorService(defaults: scratch.defaults), defaults: scratch.defaults)
        controller.hasManualBinding = true
        await Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await controller.forgetManualBinary()
        }.value
        #expect(controller.hasManualBinding)
        #expect(controller.setupError == SteamConnectorFailure.fixture(.cancelled).userFacingReason)
        #expect(!controller.isDetectingBinary)
    }
}
#endif
