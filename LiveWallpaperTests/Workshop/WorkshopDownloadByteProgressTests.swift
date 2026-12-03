#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import Testing

@Suite("Workshop download byte progress — staged size, presentation and recording", .timeLimit(.minutes(1)))
@MainActor
struct WorkshopDownloadByteProgressTests {
    // MARK: Staged size

    private func makeScratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("byte-progress-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test("Real files count, links and their targets do not")
    func allocatedBytesSkipsSymlinks() throws {
        let root = try makeScratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let staged = root.appendingPathComponent("staged", isDirectory: true)
        let nested = staged.appendingPathComponent("materials", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 5000).write(to: staged.appendingPathComponent("scene.pkg"))
        try Data(repeating: 2, count: 100).write(to: nested.appendingPathComponent("project.json"))
        let outside = root.appendingPathComponent("big.bin")
        try Data(repeating: 3, count: 1_000_000).write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: staged.appendingPathComponent("link.bin"), withDestinationURL: outside
        )

        #expect(SteamDirectorySize.allocatedBytes(at: staged, entryLimit: 10000) == 5100)
    }

    @Test("A preallocated file counts only the blocks it really holds")
    func allocatedBytesIgnoresPreallocatedLength() throws {
        let root = try makeScratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("scene.pkg")
        FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: Data(repeating: 1, count: 4096))
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 10_000_000)
        try handle.close()

        #expect(SteamDirectorySize.allocatedBytes(at: root, entryLimit: 10000) == 4096)
    }

    // MARK: Recording

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0 ..< 200 {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test("Byte-only samples supersede stale fractions and preserve the known total")
    func fractionlessFrameRecomputesProgress() async throws {
        let itemID: UInt64 = 920_000_001
        let downloader = ProgressReportingDownloader()
        let downloads = WorkshopDownloadCoordinator(
            repositoryCoordinator: WorkshopRepositoryCoordinator(),
            toasts: WorkshopToastCenter()
        )
        downloads.download(itemID: itemID, title: String(itemID), using: downloader)
        #expect(await waitUntil { downloader.onProgress != nil })
        let report = try #require(downloader.onProgress)
        #expect(downloads.transferState(for: itemID, at: Date()) == .waiting)

        report(42, 1000, 10000)
        #expect(await waitUntil { downloads.progress[itemID] == 0.42 })
        report(nil, 2000, nil)
        #expect(await waitUntil { downloads.progressBytes[itemID]?.downloaded == 2000 })
        #expect(downloads.progress[itemID] == 0.2)
        #expect(downloads.progressBytes[itemID]?.total == 10000)
        report(70, nil, nil)
        #expect(await waitUntil { downloads.progress[itemID] == 0.7 })
        #expect(downloads.progressBytes[itemID]?.downloaded == 2000)
        #expect(downloads.progressBytes[itemID]?.total == 10000)
        report(nil, 4000, nil)
        #expect(await waitUntil { downloads.progress[itemID] == 0.4 })
        let advancedAt = try #require(downloads.lastAdvanceAt[itemID])
        #expect(downloads.transferState(for: itemID, at: advancedAt.addingTimeInterval(11)) == .stalled)
        #expect(downloads.bytesPerSecond(for: itemID, at: advancedAt.addingTimeInterval(6)) == nil)
        let phase = try #require(downloader.onPhase)
        phase(.restarting)
        #expect(await waitUntil { downloads.transferState(for: itemID, at: Date()) == .restarting })
        #expect(downloads.progress[itemID] == nil)
        #expect(downloads.progressBytes[itemID]?.total == 10000)
        report(nil, 1000, nil)
        #expect(await waitUntil { downloads.progress[itemID] == 0.1 })
        #expect(downloads.transferState(for: itemID, at: Date()) == .transferring)
        downloader.release()
    }
}

@MainActor
private final class ProgressReportingDownloader: WorkshopItemDownloading {
    private(set) var onProgress: SteamCMDDoctorService.SteamCMDProgressHandler?
    private(set) var onPhase: (@Sendable (SteamOperationProgress.Phase) -> Void)?
    private var gate: CheckedContinuation<Void, Never>?

    func downloadWorkshopItem<Imported: Sendable>(
        _: UInt64,
        onProgress: SteamCMDDoctorService.SteamCMDProgressHandler?,
        onContentReady _: @MainActor @Sendable (URL) async -> Imported
    ) async -> WorkshopItemDownloadResult<Imported> {
        self.onProgress = onProgress
        await withCheckedContinuation { gate = $0 }
        return .failed(reason: "released by test")
    }

    func downloadWorkshopItem<Imported: Sendable>(
        _ itemID: UInt64,
        onProgress: SteamCMDDoctorService.SteamCMDProgressHandler?,
        onPhase: (@Sendable (SteamOperationProgress.Phase) -> Void)?,
        onContentReady: @MainActor @Sendable (URL) async -> Imported
    ) async -> WorkshopItemDownloadResult<Imported> {
        self.onPhase = onPhase
        return await downloadWorkshopItem(itemID, onProgress: onProgress, onContentReady: onContentReady)
    }

    func release() {
        gate?.resume()
        gate = nil
    }
}
#endif
