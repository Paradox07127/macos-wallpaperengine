#if !LITE_BUILD
import Darwin
import Foundation
import LiveWallpaperCore
import Testing
@testable import LiveWallpaper

@Suite("WPE in-place asset reading")
struct WPEInPlaceAssetReadingTests {
    // MARK: - Helpers

    private func u32(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    private func makePackageData(_ entries: [(name: String, data: Data)]) -> Data {
        var header = Data()
        let magic = "PKGV0001"
        header.append(u32(UInt32(magic.utf8.count)))
        header.append(contentsOf: magic.utf8)
        header.append(u32(UInt32(entries.count)))

        var blob = Data()
        var offset: UInt32 = 0
        for entry in entries {
            let nameBytes = Array(entry.name.utf8)
            header.append(u32(UInt32(nameBytes.count)))
            header.append(contentsOf: nameBytes)
            header.append(u32(offset))
            header.append(u32(UInt32(entry.data.count)))
            blob.append(entry.data)
            offset += UInt32(entry.data.count)
        }
        return header + blob
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("inplace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    @Test("An escaping legacy package leaves the loose source fallback available")
    func legacyPackageEscapeFallsBackToLooseSource() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bytes = Data("loose-scene".utf8)
        try bytes.write(to: folder.appendingPathComponent("scene.json"))
        let outside = root.appendingPathComponent("outside.pkg")
        try makePackageData([("scene.json", Data("outside-sentinel".utf8))]).write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("scene.pkg"), withDestinationURL: outside
        )
        let bookmark = Data("fixture-bookmark".utf8)
        let origin = WPEOrigin(
            workshopID: "fixture", title: "Fixture", originalType: .scene,
            sourceFolderBookmark: bookmark, cacheRelativePath: nil, previewFileName: nil
        )
        let builder = AmbientWallpaperSessionBuilder(
            bookmarkResolver: SecurityScopedBookmarkResolver(
                resolveData: { _ in (folder, false) }, refreshData: { _ in bookmark }
            ),
            relocateWorkshopSource: { _ in nil }
        )
        let descriptor = SceneDescriptor(
            workshopID: "fixture", cacheRelativePath: "wpe-cache/fixture",
            entryFile: "scene.json", capabilityTier: .degraded, assetStorage: .cache
        )
        let assets = builder.sceneAssets(
            descriptor: descriptor, origin: origin,
            cacheURL: root.appendingPathComponent("missing-cache"),
            fileManager: .default, onOriginBookmarkRefresh: { _, _ in }
        )
        let provider = try #require(assets?.provider)
        let data = try provider.data(atRelativePath: "scene.json")
        #expect(data == bytes)
    }

    // MARK: - Package provider

    @Test("Package provider reads entries in place and matches canonical lookups")
    func packageProviderReadsInPlace() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let sceneJSON = #"{"k":"v"}"#.data(using: .utf8)!
        let texBytes = Data([0xAA, 0xBB, 0xCC, 0xDD])
        let pkg = makePackageData([
            (name: "scene.json", data: sceneJSON),
            (name: "materials/a.tex", data: texBytes)
        ])
        let pkgURL = root.appendingPathComponent("scene.pkg")
        try pkg.write(to: pkgURL)

        let provider = try WPEPackageSceneAssetProvider(packageURL: pkgURL)

        #expect(try provider.data(atRelativePath: "scene.json") == sceneJSON)
        #expect(try provider.data(atRelativePath: "./materials/a.tex") == texBytes)
        #expect(provider.exists(atRelativePath: "materials/a.tex"))
        #expect(!provider.exists(atRelativePath: "missing.tex"))
        #expect(!provider.exists(atRelativePath: "../escape"))
        #expect(throws: WPESceneAssetProviderError.self) {
            _ = try provider.data(atRelativePath: "missing.tex")
        }
        #expect(provider.entryNames == ["materials/a.tex", "scene.json"])
    }

    @Test("Synchronous package readers reject no-writer FIFOs and then accept regular symlinks", arguments: [false, true])
    func synchronousPackageReadersRejectFIFO(video: Bool) throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let fifo = root.appendingPathComponent("blocked.pkg")
        try #require(mkfifo(fifo.path, 0o600) == 0)
        let rescue = DispatchWorkItem {
            let descriptor = Darwin.open(fifo.path, O_RDWR | O_NONBLOCK)
            if descriptor >= 0 {
                Darwin.close(descriptor)
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: rescue)
        defer { rescue.cancel() }
        let start = ContinuousClock.now
        #expect(throws: (any Error).self) {
            if video {
                _ = try InMemoryVideoAssetLoader.loadPackageEntry(packageURL: fifo, entryName: "clip.mp4")
            } else {
                _ = try WPEPackageSceneAssetProvider(packageURL: fifo)
            }
        }
        #expect(start.duration(to: .now) < .seconds(2))
        let regular = root.appendingPathComponent("actual.pkg")
        let payload = Data([0xDE, 0xAD])
        try makePackageData([("clip.mp4", payload)]).write(to: regular)
        let link = root.appendingPathComponent("scene.pkg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: regular)
        if video {
            let result = try InMemoryVideoAssetLoader.loadPackageEntry(packageURL: link, entryName: "clip.mp4")
            #expect(result.customURL.lastPathComponent == "clip.mp4")
        } else {
            let provider = try WPEPackageSceneAssetProvider(packageURL: link)
            #expect(try provider.data(atRelativePath: "clip.mp4") == payload)
        }
    }

    @Test("Package entry lookup is case-insensitive and last-match-wins on collision")
    func packageEntryLastMatchWins() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let pkg = makePackageData([
            (name: "Material.json", data: Data("first".utf8)),
            (name: "material.json", data: Data("second".utf8)),
        ])
        let pkgURL = root.appendingPathComponent("scene.pkg")
        try pkg.write(to: pkgURL)

        let provider = try WPEPackageSceneAssetProvider(packageURL: pkgURL)
        #expect(try provider.data(atRelativePath: "material.json") == Data("second".utf8))
        #expect(try provider.data(atRelativePath: "MATERIAL.JSON") == Data("second".utf8))
        #expect(provider.caseFoldCollisions == [
            WallpaperEnginePackage.CaseFoldCollision(
                winningName: "material.json",
                shadowedName: "Material.json"
            ),
        ])
    }

    @Test("sweepStaleStagingDirectories reclaims matching entries and spares others")
    func sweepReclaimsOnlyStagingEntries() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let prefix = WPEPackageSceneAssetProvider.stagingDirectoryNamePrefix

        let staging1 = root.appendingPathComponent("\(prefix)\(UUID().uuidString)", isDirectory: true)
        let staging2 = root.appendingPathComponent("\(prefix)\(UUID().uuidString)", isDirectory: true)
        let unrelated = root.appendingPathComponent("keep-me", isDirectory: true)
        for dir in [staging1, staging2, unrelated] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data([0xAB]).write(to: staging1.appendingPathComponent("asset.bin"))
        let stray = root.appendingPathComponent("\(prefix)stray", isDirectory: false)
        try Data([0xCD]).write(to: stray)

        let removed = WPEPackageSceneAssetProvider.sweepStaleStagingDirectories(in: root, fileManager: fm)

        #expect(removed == 3)
        #expect(!fm.fileExists(atPath: staging1.path))
        #expect(!fm.fileExists(atPath: staging2.path))
        #expect(!fm.fileExists(atPath: stray.path))
        #expect(fm.fileExists(atPath: unrelated.path))
    }

    @Test("SceneDescriptor round-trips packageSource and sourceDirectory storage")
    func descriptorStorageRoundTrips() throws {
        for storage in [SceneAssetStorage.packageSource(fileName: "scene.pkg"), .sourceDirectory] {
            let descriptor = SceneDescriptor(
                workshopID: "id",
                cacheRelativePath: "wpe-cache/id",
                entryFile: "scene.json",
                capabilityTier: .degraded,
                assetStorage: storage
            )
            let data = try JSONEncoder().encode(descriptor)
            let decoded = try JSONDecoder().decode(SceneDescriptor.self, from: data)
            #expect(decoded == descriptor)
            #expect(decoded.assetStorage == storage)
        }
    }
}
#endif
