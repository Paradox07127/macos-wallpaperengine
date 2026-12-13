import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Library metadata sidecar")
struct LibraryMetadataSidecarTests {
    private actor ProbeCounter {
        var count = 0

        func record() -> Int {
            count += 1
            return count
        }
    }

    /// Holds every probe that enters until `release()`.
    private actor ProbeLatch {
        private(set) var started: [String] = []
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var released = false

        func enter(_ name: String) async {
            started.append(name)
            guard !released else { return }
            await withCheckedContinuation { waiting.append($0) }
        }

        func release() {
            released = true
            waiting.forEach { $0.resume() }
            waiting.removeAll()
        }
    }

    private static let sample = LibraryMetadata.Video(
        resolution: CGSize(width: 3840, height: 2160), isHDR: true,
        duration: 92, fileSize: 123_456, probedAt: Date(timeIntervalSince1970: 1234)
    )

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("library-metadata-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func bookmark(at root: URL, entryName: String? = nil) throws -> WallpaperBookmark {
        let url = root.appendingPathComponent("video.mp4")
        if !FileManager.default.fileExists(atPath: url.path) {
            try Data([0]).write(to: url)
        }
        return try WallpaperBookmark(label: "Video", content: .video(
            bookmarkData: url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil),
            packageEntryName: entryName
        ))
    }

    @Test("Concurrent entries can acquire video slots and remain cached after reopening", .timeLimit(.minutes(1)))
    func concurrentWrites() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = ConfigurationDirectory(root: root)
        let sample = Self.sample
        let store = LibraryMetadataSidecar(directory: directory) { _, _ in
            await PreviewWorkGate.video.run { sample }
        }
        let entries = try (0 ..< 12).map { try bookmark(at: root, entryName: "clip-\($0).mp4") }
        let tasks = entries.map { item in Task { await store.metadata(for: item) } }
        for task in tasks {
            #expect(await task.value == .video(sample))
        }
        let reopened = LibraryMetadataSidecar(directory: directory)
        for entry in entries {
            #expect(reopened.cached(for: entry) == .video(sample))
        }
    }

    @Test("A failed probe stores nothing and the next read retries")
    func retriesFailure() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let bookmark = try bookmark(at: root)
        let sample = Self.sample
        let counter = ProbeCounter()
        let store = LibraryMetadataSidecar(directory: ConfigurationDirectory(root: root)) { _, _ in
            await counter.record() == 1 ? nil : sample
        }
        #expect(await store.metadata(for: bookmark) == nil)
        #expect(store.cached(for: bookmark) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["video.mp4"])
        #expect(await store.metadata(for: bookmark) == .video(sample))
        #expect(await counter.count == 2)
    }

    @Test("Replacing the file behind a path re-probes instead of serving the old record")
    func revisionInvalidatesRecord() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let bookmark = try bookmark(at: root)
        let counter = ProbeCounter()
        let first = Self.sample
        let second = LibraryMetadata.Video(
            resolution: CGSize(width: 1920, height: 1080), isHDR: false,
            duration: 12, fileSize: 42, probedAt: Date(timeIntervalSince1970: 5678)
        )
        let store = LibraryMetadataSidecar(directory: ConfigurationDirectory(root: root)) { _, _ in
            await counter.record() == 1 ? first : second
        }
        #expect(await store.metadata(for: bookmark) == .video(first))

        // Same path, different video: a 1080p file replaces the 4K one it was probed from.
        let url = root.appendingPathComponent("video.mp4")
        try Data([1, 2, 3, 4]).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: url.path
        )
        #expect(store.cached(for: bookmark) == nil, "the record keyed on the old revision must not answer for the new file")
        #expect(await store.metadata(for: bookmark) == .video(second))
        #expect(await counter.count == 2)
    }

    @Test("A queued probe whose only caller was cancelled never runs", .timeLimit(.minutes(1)))
    func cancelledCallerWithdrawsQueuedProbe() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let latch = ProbeLatch()
        let sample = Self.sample
        let store = LibraryMetadataSidecar(directory: ConfigurationDirectory(root: root)) { _, entryName in
            await latch.enter(entryName ?? "")
            return sample
        }
        let blocking = try ["a.mp4", "b.mp4"].map { name in
            let item = try bookmark(at: root, entryName: name)
            return Task { await store.metadata(for: item) }
        }
        while await latch.started.count < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        let queued = try bookmark(at: root, entryName: "queued.mp4")
        let waiter = Task { await store.metadata(for: queued) }
        // Long enough for the bookmark to resolve and the probe to queue behind the two held slots.
        try await Task.sleep(for: .milliseconds(300))
        waiter.cancel()
        await latch.release()
        for task in blocking {
            _ = await task.value
        }
        #expect(await waiter.value == nil)
        #expect(await !latch.started.contains("queued.mp4"), "a probe nobody waits for still ran")
    }

    @Test("Every caller sharing a probe returns only once its record is cached and written", .timeLimit(.minutes(1)))
    func sharedProbeReturnsAfterPersisting() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = ConfigurationDirectory(root: root)
        let latch = ProbeLatch()
        let sample = Self.sample
        let store = LibraryMetadataSidecar(directory: directory) { _, _ in
            await latch.enter("shared")
            return sample
        }
        let item = try bookmark(at: root)
        let callers = (0 ..< 2).map { _ in
            Task { () -> [LibraryMetadata?] in
                let value = await store.metadata(for: item)
                return [value, store.cached(for: item), LibraryMetadataSidecar(directory: directory).cached(for: item)]
            }
        }
        while await latch.started.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(100))
        await latch.release()
        for caller in callers {
            #expect(await caller.value == [.video(sample), .video(sample), .video(sample)], "a caller returned before its record was cached and written")
        }
        #expect(await latch.started.count == 1)
    }
}
