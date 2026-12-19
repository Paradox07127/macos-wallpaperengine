#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import Testing

@Suite("Storage inventory and cache maintenance")
struct AppStorageInventoryTests {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("storage-inventory-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func symlinksDoNotCountExternalFiles() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let owned = root.appendingPathComponent("owned", isDirectory: true)
        let external = root.appendingPathComponent("external", isDirectory: true)
        try FileManager.default.createDirectory(at: owned, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 32768).write(to: external.appendingPathComponent("original.mp4"))
        let link = owned.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: external)
        let measured = await AppStorageScanner().scan([.init(kind: .support, url: owned), .init(kind: .temporary, url: link)])
        #expect(measured[0].bytes == 0)
        #expect(measured[0].fileCount == 0)
        #expect(measured[1].status == .unavailable)
        #expect(FileManager.default.fileExists(atPath: external.appendingPathComponent("original.mp4").path))
    }

    @Test(arguments: [true, false])
    func exclusionNamedThroughALinkedFolderIsNotCounted(locationThroughLink: Bool) async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let real = root.appendingPathComponent("real", isDirectory: true)
        let excluded = real.appendingPathComponent("bucket/excluded", isDirectory: true)
        let kept = real.appendingPathComponent("bucket/kept", isDirectory: true)
        try FileManager.default.createDirectory(at: excluded, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 65536).write(to: excluded.appendingPathComponent("owned-elsewhere.bin"))
        try Data(repeating: 2, count: 8192).write(to: kept.appendingPathComponent("owned-here.bin"))
        let link = root.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let linkedBucket = link.appendingPathComponent("bucket", isDirectory: true)
        let location = AppStorageLocation(kind: .support, url: locationThroughLink ? linkedBucket : real.appendingPathComponent("bucket", isDirectory: true))
        let exclusion = locationThroughLink ? excluded : linkedBucket.appendingPathComponent("excluded", isDirectory: true)

        let measured = await AppStorageScanner().scan([location], excluding: [exclusion])

        #expect(measured[0].status == .complete)
        #expect(measured[0].fileCount == 1, "the excluded folder was walked because its path was spelled through a different link")
    }

    @Test func boundedWalkReportsPartialAndMissingIsDistinct() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0 ..< 4 {
            try Data(repeating: 1, count: 8192).write(to: root.appendingPathComponent("\(index).bin"))
        }
        let measured = await AppStorageScanner().scan([
            .init(kind: .support, url: root),
            .init(kind: .covers, url: root.appendingPathComponent("absent")),
        ], budget: 1)
        #expect(measured[0].fileCount == 1)
        #expect(measured[0].status == .partial)
        #expect(measured[1].status == .missing)
    }

    @Test func parityShaderCachePurgeLeavesSiblingFilesUntouched() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let shaders = root.appendingPathComponent("shader-cache", isDirectory: true)
        try FileManager.default.createDirectory(at: shaders, withIntermediateDirectories: true)
        try Data([1]).write(to: shaders.appendingPathComponent("compiled.metallib"))
        let retained = root.appendingPathComponent("keep.txt")
        try Data([2]).write(to: retained)
        let location = AppStorageLocation(kind: .shaders, url: shaders)
        let before = await AppStorageScanner().scan([location])
        #expect(before[0].fileCount == 1 && before[0].status == .complete)
        let cache = WPEParityShaderDiskCache(rootURL: shaders)
        try await cache.purge()
        let after = await AppStorageScanner().scan([location])
        #expect(after[0].status == .missing)
        #expect(try Data(contentsOf: retained) == Data([2]))
        try await cache.purge()
    }

    @Test func audioCacheRebuildsAfterClearingWithoutRemovingStagingFiles() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("input.ogg")
        let cacheRoot = root.appendingPathComponent("cache", isDirectory: true)
        try Data([1, 2, 3]).write(to: source)
        let transcoder = OggAudioTranscoder(cacheDirectory: cacheRoot, decode: { _, destination, _ in
            try? Data([4, 5, 6]).write(to: destination)
            return destination
        })
        let first = try #require(await transcoder.transcodedM4A(forOgg: source))
        let staged = cacheRoot.appendingPathComponent(".active.m4a.partial")
        try Data([7]).write(to: staged)
        try await transcoder.clearCache()
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(FileManager.default.fileExists(atPath: staged.path))
        let next = try #require(await transcoder.transcodedM4A(forOgg: source))
        #expect(FileManager.default.fileExists(atPath: next.path))
    }
}
#endif
