#if !LITE_BUILD
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import os
@testable import LiveWallpaper

@Suite("Workshop preview disk cache")
struct WorkshopPreviewDiskCacheTests {
    // MARK: - Criterion 1: a disk hit makes no network request

    @Test("A cold-memory loader reads the preview off disk without fetching again")
    @MainActor
    func diskHitMakesNoSecondFetch() async throws {
        let directory = Fixtures.makeDirectory()
        defer { Fixtures.remove(directory) }
        let disk = WorkshopPreviewDiskCache(directoryURL: directory)
        let counter = FetchCounter()
        let bytes = GIFTestFixtures.png(width: 32, height: 18)
        let fetch: WorkshopPreviewByteFetch = { _ in
            await counter.increment()
            return bytes
        }

        let first = WorkshopPreviewImageLoader(diskCache: disk, fetch: fetch)
        #expect(await first.load(Fixtures.url, size: .tile) != nil)
        #expect(await counter.count == 1)

        // A separate instance: its `NSCache` is empty, so only the disk layer
        // can serve this without going back to `fetch`.
        let second = WorkshopPreviewImageLoader(diskCache: disk, fetch: fetch)
        #expect(await second.load(Fixtures.url, size: .tile) != nil)
        #expect(await counter.count == 1)
    }

    // MARK: - Criterion 3: atomic writes, concurrent writers

    /// A stress test, not a proof: it catches a write straight to the destination with high probability,
    /// not with certainty. Separate instances throughout: one instance serialises its own queue.
    @Test("Concurrent writes of one key never leave a spliced or partial file")
    func concurrentWritesOfOneKeyStayIntact() async throws {
        let directory = Fixtures.makeDirectory()
        defer { Fixtures.remove(directory) }
        let writerA = WorkshopPreviewDiskCache(directoryURL: directory)
        let writerB = WorkshopPreviewDiskCache(directoryURL: directory)
        let readers = (0..<8).map { _ in WorkshopPreviewDiskCache(directoryURL: directory) }
        let payloadA = Data(repeating: 0xAA, count: 4_000_000)
        let payloadB = Data(repeating: 0xBB, count: 8_000_000)

        let observed = await withTaskGroup(of: (sampleCount: Int, invalidSamples: [String]).self) { group in
            for index in 0..<24 {
                group.addTask {
                    if index.isMultiple(of: 2) {
                        await writerA.store(payloadA, for: Fixtures.url, size: .tile)
                    } else {
                        await writerB.store(payloadB, for: Fixtures.url, size: .tile)
                    }
                    return (0, [])
                }
            }
            for (readerIndex, reader) in readers.enumerated() {
                group.addTask {
                    var sampleCount = 0
                    var invalidSamples: [String] = []
                    for sampleIndex in 0 ..< 400 {
                        if let sample = await reader.data(for: Fixtures.url, size: .tile) {
                            sampleCount += 1
                            if sample != payloadA, sample != payloadB {
                                invalidSamples.append("reader \(readerIndex), sample \(sampleIndex)")
                            }
                        }
                    }
                    return (sampleCount, invalidSamples)
                }
            }
            var sampleCount = 0
            var invalidSamples: [String] = []
            for await batch in group {
                sampleCount += batch.sampleCount
                invalidSamples.append(contentsOf: batch.invalidSamples)
            }
            return (sampleCount: sampleCount, invalidSamples: invalidSamples)
        }

        // Require a real read, then check every complete byte sequence before releasing it.
        #expect(observed.sampleCount > 0)
        #expect(observed.invalidSamples.isEmpty)

        let settled = try #require(await readers[0].data(for: Fixtures.url, size: .tile))
        #expect(settled == payloadA || settled == payloadB)

        let leftovers = try FileManager.default
            .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "tmp" }
        #expect(leftovers.isEmpty)
    }

    @Test("Corrupt cache recovery stops after one undecodable response and leaves no poisoned entry")
    @MainActor
    func corruptedDiskEntryRecoveryIsBounded() async {
        let directory = Fixtures.makeDirectory()
        defer { Fixtures.remove(directory) }
        let disk = WorkshopPreviewDiskCache(directoryURL: directory)
        let junk = Data("not an image".utf8)
        await disk.store(junk, for: Fixtures.url, size: .tile)
        let counter = FetchCounter()
        let loader = WorkshopPreviewImageLoader(
            diskCache: disk,
            fetch: { _ in
                await counter.increment()
                return junk
            },
            retryBackoff: [0, 0]
        )

        #expect(await loader.load(Fixtures.url, size: .tile) == nil)
        #expect(await counter.count == 1)
        #expect(await disk.data(for: Fixtures.url, size: .tile) == nil)
    }

    @Test("A first read brings an over-cap directory back under the cap")
    func firstUseSweepEnforcesTheCapWithoutAWrite() async throws {
        let directory = Fixtures.makeDirectory()
        defer { Fixtures.remove(directory) }
        let payload = Data(repeating: 0x02, count: 100_000)
        for index in 0..<5 {
            try Fixtures.plant(
                payload,
                named: "entry-\(index).bin",
                in: directory,
                created: Date(timeIntervalSinceNow: -Double(100 - index))
            )
        }
        let cache = WorkshopPreviewDiskCache(directoryURL: directory, capBytes: 250_000)

        // Not a formality: without it, a sweep that deleted everything and a
        // sweep that never saw the files would both satisfy the last line.
        #expect(await cache.sizeBytes() == 500_000)
        #expect(await cache.data(for: Fixtures.url(index: 99), size: .tile) == nil)
        let remaining = await cache.sizeBytes()
        #expect(remaining <= 250_000)
        #expect(remaining > 0)
    }

    // MARK: - Criterion 8: the privacy posture the ephemeral session bought

    @Test("A cache file is the image bytes verbatim and its name does not disclose the URL")
    func entriesCarryNoHTTPMetadataAndNoURL() async throws {
        let directory = Fixtures.makeDirectory()
        defer { Fixtures.remove(directory) }
        let cache = WorkshopPreviewDiskCache(directoryURL: directory)
        let payload = GIFTestFixtures.png(width: 40, height: 24)

        await cache.store(payload, for: Fixtures.url, size: .tile)

        let files = try FileManager.default
            .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        let file = try #require(files.first)

        // Byte-for-byte: any envelope carrying headers, a status line, a
        // `Set-Cookie`, or even the URL itself would make this fail.
        let onDisk = try Data(contentsOf: file)
        #expect(onDisk == payload)

        let name = file.lastPathComponent
        #expect(name.range(of: "^[a-f0-9]{64}\\.bin$", options: .regularExpression) != nil)
        #expect(!name.contains("steamuserimages"))
        #expect(!name.contains("akamaihd"))
        #expect(!name.contains("ugc"))

        let permissions = try #require(
            FileManager.default.attributesOfItem(
                atPath: file.path(percentEncoded: false)
            )[.posixPermissions] as? NSNumber
        )
        #expect(permissions.intValue == 0o600)
    }

    @Test("The preview session still refuses cookies and still has no URL cache")
    func sessionStaysCookielessAndUncached() {
        let config = WorkshopPreviewImageLoader.makeSessionConfiguration()
        #expect(config.httpCookieAcceptPolicy == .never)
        #expect(config.httpShouldSetCookies == false)
        // The disk layer is `WorkshopPreviewDiskCache`, which stores image bytes
        // only. Turning `urlCache` on to get one would persist response headers.
        #expect(config.urlCache == nil)
        #expect(config.requestCachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
    }
}

// MARK: - Helpers

private actor FetchCounter {
    private(set) var count = 0
    func increment() { count += 1 }
}

private enum Fixtures {
    static let url = url(index: 0)

    static func url(index: Int) -> URL {
        URL(string: "https://steamuserimages-a.akamaihd.net/ugc/\(index)/preview.jpg")!
    }

    static func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("workshop-preview-disk-\(UUID().uuidString)", isDirectory: true)
    }

    static func remove(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Puts a file straight into the cache directory, bypassing `store`, so a test can stage
    /// what an earlier run or a crash left behind.
    static func plant(
        _ bytes: Data,
        named name: String,
        in directory: URL,
        created: Date = Date()
    ) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name, isDirectory: false)
        try bytes.write(to: url)
        try fileManager.setAttributes(
            [.creationDate: created, .modificationDate: created],
            ofItemAtPath: url.path(percentEncoded: false)
        )
    }

    static func pixels(of image: CGImage) -> Data? {
        guard let data = image.dataProvider?.data else { return nil }
        return data as Data
    }
}
#endif
