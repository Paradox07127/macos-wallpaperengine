#if !LITE_BUILD
import Foundation
import Testing
@testable import LiveWallpaper

@Suite("WPEVideoTextureDiskCache")
struct WPEVideoTextureDiskCacheTests {
    private func makeCache(
        maxBytes: UInt64 = WPEVideoTextureDiskCache.defaultMaxBytes,
        releaseSweepDelay: Duration = WPEVideoTextureDiskCache.releaseSweepDelay
    ) -> (WPEVideoTextureDiskCache, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpe-tex-video-test-\(UUID().uuidString)", isDirectory: true)
        let cache = WPEVideoTextureDiskCache(rootURL: root, maxBytes: maxBytes, releaseSweepDelay: releaseSweepDelay)
        return (cache, root)
    }

    @Test("Workshop-less imports land in the _unattributed bucket")
    func unattributedBucketForUnsafeID() async throws {
        let (cache, root) = makeCache()
        defer { try? FileManager.default.removeItem(at: root) }

        let url = try await cache.store(Data(repeating: 1, count: 512), workshopID: "")
        #expect(url.deletingLastPathComponent().lastPathComponent == WPEVideoTextureDiskCache.unattributedBucket)
    }

    @Test("Orphan GC never reclaims a leased (live) file")
    func collectOrphansSparesLeased() async throws {
        let (cache, root) = makeCache()
        defer { try? FileManager.default.removeItem(at: root) }

        let live = try await cache.store(Data(repeating: 5, count: 1024), workshopID: "999")
        let freedWhileLeased = await cache.collectOrphans(referencedWorkshopIDs: [])
        #expect(freedWhileLeased == 0)
        #expect(FileManager.default.fileExists(atPath: live.path))

        await cache.release(live)
        _ = await cache.collectOrphans(referencedWorkshopIDs: [])
        #expect(FileManager.default.fileExists(atPath: live.path) == false)
    }

    @Test("LRU eviction drops the oldest unleased file over the cap")
    func lruEvictsOldestUnleased() async throws {
        let (cache, root) = makeCache(maxBytes: 1_500)
        defer { try? FileManager.default.removeItem(at: root) }

        let older = try await cache.store(Data(repeating: 1, count: 1_000), workshopID: "111")
        await cache.release(older)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1)],
            ofItemAtPath: older.path
        )

        let newer = try await cache.store(Data(repeating: 2, count: 1_000), workshopID: "111")

        #expect(FileManager.default.fileExists(atPath: older.path) == false)
        #expect(FileManager.default.fileExists(atPath: newer.path))
    }

    @Test("Releasing the last lease brings an over-cap cache back under the cap", .timeLimit(.minutes(1)))
    func releaseSweepConvergesUnderCap() async throws {
        // 3500 bytes allocates 3500 or one 4 KiB block: two files exceed the cap either way, one fits.
        let cap: UInt64 = 6000
        let (cache, root) = makeCache(maxBytes: cap, releaseSweepDelay: .milliseconds(20))
        defer { try? FileManager.default.removeItem(at: root) }

        let released = try await cache.store(Data(repeating: 1, count: 3500), workshopID: "111")
        let held = try await cache.store(Data(repeating: 2, count: 3500), workshopID: "222")
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1)],
            ofItemAtPath: held.path
        )
        #expect(await cache.stats().totalBytes > cap)

        await cache.release(released)

        var stats = await cache.stats()
        let deadline = ContinuousClock.now + .seconds(2)
        while stats.totalBytes > cap, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            stats = await cache.stats()
        }
        #expect(stats.totalBytes <= cap, "a fully released cache stays over the cap until the next store or launch")
        #expect(FileManager.default.fileExists(atPath: released.path) == false)
        #expect(
            FileManager.default.fileExists(atPath: held.path),
            "the sweep removed a leased file even though it is the oldest"
        )
    }
}
#endif
