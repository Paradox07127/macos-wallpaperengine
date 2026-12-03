import Darwin
import Foundation
import Testing
@testable import LiveWallpaper

struct WallpaperEnginePackageTests {
    @Test("Parses valid package")
    func parsesValidPackage() throws {
        let data = makePackage(entries: [
            EntrySpec("models/a.json", [0x01, 0x02]),
            EntrySpec("textures/b.bin", [0x03])
        ])

        let package = try parseStreaming(data)

        #expect(package.magic == "PKGV0022")
        #expect(package.entries.map(\.name) == ["models/a.json", "textures/b.bin"])
        #expect(package.entries.count == 2)
        if package.entries.count == 2 {
            #expect(package.entries[0].dataOffset == 0)
            #expect(package.entries[0].dataSize == 2)
            #expect(package.entries[1].dataOffset == 2)
            #expect(package.entries[1].dataSize == 1)
        }
    }

    @Test("Rejects bad magic")
    func rejectsBadMagic() {
        let data = makePackage(magic: "BAD0", entries: [EntrySpec("a.bin", [0x01])])

        #expect(throws: WPEPackageError.self) {
            try parseStreaming(data)
        }
    }

    @Test("Rejects truncated header")
    func rejectsTruncatedHeader() {
        let data = Data([0x08, 0x00, 0x00, 0x00])

        #expect(throws: WPEPackageError.self) {
            try parseStreaming(data)
        }
    }

    @Test("Rejects entry out of bounds")
    func rejectsEntryOutOfBounds() {
        let data = makePackage(entries: [
            EntrySpec("a.bin", [0x01], offset: 10_000, dataSize: 4)
        ])

        #expect(throws: WPEPackageError.self) {
            try parseStreaming(data)
        }
    }

    @Test("Rejects path traversal")
    func rejectsPathTraversal() {
        let data = makePackage(entries: [EntrySpec("../etc/passwd", [0x01])])

        #expect(throws: WPEPackageError.self) {
            try parseStreaming(data)
        }
    }

    @Test("Rejects absolute path")
    func rejectsAbsolutePath() {
        let data = makePackage(entries: [EntrySpec("/etc/passwd", [0x01])])

        #expect(throws: WPEPackageError.self) {
            try parseStreaming(data)
        }
    }

    @Test("Duplicate entries keep the last occurrence")
    func duplicateEntriesKeepLast() throws {
        let data = makePackage(entries: [
            EntrySpec("same.bin", [0x01]),
            EntrySpec("other.bin", [0x02]),
            EntrySpec("same.bin", [0x03, 0x04])
        ])

        let package = try parseStreaming(data)

        #expect(package.entries.map(\.name) == ["same.bin", "other.bin"])
        #expect(package.nameIndex["same.bin"]?.dataOffset == 2)
        #expect(package.nameIndex["same.bin"]?.dataSize == 2)
        #expect(package.caseFoldCollisions.isEmpty)
    }

    @Test("Records case-fold collisions while the last case variant wins lookup")
    func recordsCaseFoldCollisions() throws {
        let data = makePackage(entries: [
            EntrySpec("Material.json", [0x01]),
            EntrySpec("material.json", [0x02]),
            EntrySpec("MATERIAL.JSON", [0x03]),
        ])

        let package = try parseStreaming(data)

        #expect(package.nameIndex["material.json"]?.name == "MATERIAL.JSON")
        #expect(package.caseFoldCollisions == [
            WallpaperEnginePackage.CaseFoldCollision(
                winningName: "material.json",
                shadowedName: "Material.json"
            ),
            WallpaperEnginePackage.CaseFoldCollision(
                winningName: "MATERIAL.JSON",
                shadowedName: "material.json"
            ),
        ])
    }

    @Test("Entries that normalize to the same path keep the last occurrence")
    func duplicateCanonicalEntryPathsKeepLast() throws {
        let data = makePackage(entries: [
            EntrySpec("models/./same.bin", [0x01]),
            EntrySpec("models//same.bin", [0x02, 0x03]),
            EntrySpec("models/same.bin", [0x04, 0x05, 0x06])
        ])

        let package = try parseStreaming(data)

        #expect(package.entries.map(\.name) == ["models/same.bin"])
        #expect(package.nameIndex["models/same.bin"]?.dataSize == 3)
    }

    @Test("A package with a duplicate entry opens and serves the last entry's bytes")
    func duplicateEntryPackageServesLastBytes() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("scene.pkg")
        try makePackage(entries: [
            EntrySpec("fonts/a.otf", [0xAA]),
            EntrySpec("fonts/a.otf", [0xBB, 0xCC])
        ]).write(to: url)

        let provider = try await WPEPackageSceneAssetProvider.open(packageURL: url)

        #expect(try provider.data(atRelativePath: "fonts/a.otf") == Data([0xBB, 0xCC]))
    }

    @Test("Package version 25 and above is rejected; version 24 opens")
    func rejectsUnsupportedPackageVersion() throws {
        let entries = [EntrySpec("a.bin", [0x01])]

        #expect(throws: WPEPackageError.invalidMagic("PKGV0025")) {
            try parseStreaming(makePackage(magic: "PKGV0025", entries: entries))
        }
        #expect(try parseStreaming(makePackage(magic: "PKGV0024", entries: entries)).magic == "PKGV0024")
    }

    @Test("A header string longer than eight bytes is rejected")
    func rejectsLongHeaderString() {
        #expect(throws: WPEPackageError.invalidMagic("length:9")) {
            try parseStreaming(makePackage(magic: "PKGV00240", entries: [EntrySpec("a.bin", [0x01])]))
        }
    }

    @Test("Names sharing one data span and extension stage a single file")
    func sharedSpanStagesOnce() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("scene.pkg")
        try makePackage(entries: [
            EntrySpec("videos/a.mp4", [0x01, 0x02, 0x03]),
            EntrySpec("videos/b.mp4", [], offset: 0, dataSize: 3),
            EntrySpec("videos/c.mov", [], offset: 0, dataSize: 3),
        ]).write(to: url)
        let provider = try await WPEPackageSceneAssetProvider.open(packageURL: url)

        let first = try provider.stagedURL(atRelativePath: "videos/a.mp4")
        let second = try provider.stagedURL(atRelativePath: "videos/b.mp4")
        let stagingDirectory = first.deletingLastPathComponent()

        #expect(first == second)
        #expect(try FileManager.default.contentsOfDirectory(atPath: stagingDirectory.path).count == 1)

        let otherExtension = try provider.stagedURL(atRelativePath: "videos/c.mov")

        #expect(otherExtension != first)
        #expect(otherExtension.pathExtension == "mov")
        #expect(try FileManager.default.contentsOfDirectory(atPath: stagingDirectory.path).count == 2)
    }

    @Test("Aliases of one span under different extensions cannot stage more bytes than the package holds")
    func stagedBytesStayWithinThePackageSize() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("scene.pkg")
        let payload = [UInt8](repeating: 0x5a, count: 256)
        try makePackage(entries: [EntrySpec("a.x0", payload)] + (1 ... 4).map {
            EntrySpec("a.x\($0)", [], offset: 0, dataSize: UInt32(payload.count))
        }).write(to: url)
        let provider = try await WPEPackageSceneAssetProvider.open(packageURL: url)

        _ = try provider.stagedURL(atRelativePath: "a.x0")
        #expect(throws: WPESceneAssetProviderError.unreadable("a.x1")) {
            try provider.stagedURL(atRelativePath: "a.x1")
        }
    }

    @Test("Parses UTF-8 names")
    func parsesUTF8Names() throws {
        let name = "材质/妃咲 60帧 .json"
        let data = makePackage(entries: [EntrySpec(name, [0x2a])])

        let package = try parseStreaming(data)

        #expect(package.entries.first?.name == name)
    }

    @Test("Rejects entry count above the production budget before allocating entries")
    func rejectsEntryCountBudget() {
        var data = Data()
        appendU32(8, to: &data)
        data.append(contentsOf: "PKGV0022".utf8)
        appendU32(WallpaperEnginePackage.IndexLimits.production.maxEntryCount + 1, to: &data)

        #expect(throws: WPEPackageError.resourceLimitExceeded(.entryCount)) {
            try parseStreaming(data)
        }
    }

    @Test("The index parser enforces aggregate name bytes")
    func parsersEnforceAggregateNameBudget() throws {
        let data = makePackage(entries: [
            EntrySpec("12345678", [0x01]),
            EntrySpec("abcdefgh", [0x02])
        ])
        var limits = WallpaperEnginePackage.IndexLimits.production
        limits.maxAggregateNameBytes = 15

        #expect(throws: WPEPackageError.resourceLimitExceeded(.aggregateNameBytes)) {
            try parseStreaming(data, limits: limits)
        }
    }

    @Test("Raw empty path components cannot bypass the path-depth budget")
    func rejectsRawPathDepthBudget() {
        let data = makePackage(entries: [EntrySpec("a////b", [0x01])])
        var limits = WallpaperEnginePackage.IndexLimits.production
        limits.maxPathDepth = 4

        #expect(throws: WPEPackageError.resourceLimitExceeded(.pathDepth)) {
            try parseStreaming(data, limits: limits)
        }
    }

    @Test("Case-insensitive index keys have an independent aggregate budget")
    func rejectsLowercaseIndexBudget() {
        let data = makePackage(entries: [
            EntrySpec("AA.bin", [0x01]),
            EntrySpec("BB.bin", [0x02])
        ])
        var limits = WallpaperEnginePackage.IndexLimits.production
        limits.maxLowercaseIndexBytes = 11

        #expect(throws: WPEPackageError.resourceLimitExceeded(.lowercaseIndexBytes)) {
            try parseStreaming(data, limits: limits)
        }
    }

    @Test("Package parsing cooperatively cancels during the entry loop")
    func packageParsingCancels() {
        let entries = (0..<300).map { EntrySpec("assets/\($0).bin", [0x01]) }
        let data = makePackage(entries: entries)
        var cancellationChecks = 0

        #expect(throws: CancellationError.self) {
            try parseStreaming(data) {
                cancellationChecks += 1
                return cancellationChecks == 2
            }
        }
    }

    @Test("Async package provider opens on the utility loader and remains readable")
    func asyncPackageProviderOpen() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("scene.pkg")
        try makePackage(entries: [EntrySpec("assets/value.bin", [0xde, 0xad])]).write(to: url)

        let provider = try await WPEPackageSceneAssetProvider.open(packageURL: url)

        #expect(try provider.data(atRelativePath: "assets/value.bin") == Data([0xde, 0xad]))
    }

    @Test("Cancelled FIFO packages do not strand the loader or a subsequent valid read")
    func fifoPackagesDoNotStrandLoader() async throws {
        let root = temporaryRoot()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fifos = ["first.pkg", "second.pkg"].map { root.appendingPathComponent($0) }
        for fifo in fifos {
            try #require(mkfifo(fifo.path, 0o600) == 0)
        }
        // Release a regressed blocking open so a failed assertion cannot hang the host.
        let rescue = DispatchWorkItem {
            for fifo in fifos {
                let descriptor = Darwin.open(fifo.path, O_RDWR | O_NONBLOCK)
                if descriptor >= 0 {
                    Darwin.close(descriptor)
                }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: rescue)
        defer { rescue.cancel() }
        let start = ContinuousClock.now
        let readers = fifos.map { fifo in
            Task {
                do {
                    let prepared = try await WPEPackageIndexLoader.load(from: fifo)
                    try? prepared.handle.close()
                    return false
                } catch {
                    return true
                }
            }
        }
        try await Task.sleep(for: .milliseconds(100))
        for reader in readers {
            reader.cancel()
        }
        let regular = root.appendingPathComponent("regular.pkg")
        try makePackage(entries: [EntrySpec("assets/value.bin", [0xDE, 0xAD])]).write(to: regular)
        let provider = try await WPEPackageSceneAssetProvider.open(packageURL: regular)
        #expect(try provider.data(atRelativePath: "assets/value.bin") == Data([0xDE, 0xAD]))
        for reader in readers {
            #expect(await reader.value)
        }
        #expect(start.duration(to: .now) < .seconds(2))
    }

    /// Parses in-memory package bytes through the shipping streaming parser —
    /// production has no data-backed entry point, so tests must not have one either.
    private func parseStreaming(
        _ data: Data,
        limits: WallpaperEnginePackage.IndexLimits = .production,
        shouldCancel: () -> Bool = { false }
    ) throws -> WallpaperEnginePackage {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("scene.pkg")
        try data.write(to: url)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try WallpaperEnginePackage.parseIndex(
            streamingFrom: handle, limits: limits, shouldCancel: shouldCancel
        )
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func makePackage(magic: String = "PKGV0022", entries: [EntrySpec]) -> Data {
        var payload = Data()
        var resolvedEntries: [(name: String, offset: UInt32, size: UInt32)] = []

        for entry in entries {
            let offset = entry.offset ?? UInt32(payload.count)
            let size = entry.dataSize ?? UInt32(entry.bytes.count)
            resolvedEntries.append((entry.name, offset, size))
            payload.append(contentsOf: entry.bytes)
        }

        var data = Data()
        let magicBytes = Array(magic.utf8)
        appendU32(UInt32(magicBytes.count), to: &data)
        data.append(contentsOf: magicBytes)
        appendU32(UInt32(resolvedEntries.count), to: &data)

        for entry in resolvedEntries {
            let nameBytes = Array(entry.name.utf8)
            appendU32(UInt32(nameBytes.count), to: &data)
            data.append(contentsOf: nameBytes)
            appendU32(entry.offset, to: &data)
            appendU32(entry.size, to: &data)
        }

        data.append(payload)
        return data
    }

    private func appendU32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xff))
        data.append(UInt8((value >> 8) & 0xff))
        data.append(UInt8((value >> 16) & 0xff))
        data.append(UInt8((value >> 24) & 0xff))
    }
}

private struct EntrySpec: Sendable {
    let name: String
    let bytes: [UInt8]
    let offset: UInt32?
    let dataSize: UInt32?

    init(_ name: String, _ bytes: [UInt8], offset: UInt32? = nil, dataSize: UInt32? = nil) {
        self.name = name
        self.bytes = bytes
        self.offset = offset
        self.dataSize = dataSize
    }
}
