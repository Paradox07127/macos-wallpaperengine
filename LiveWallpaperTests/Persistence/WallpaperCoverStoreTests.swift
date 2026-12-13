import AppKit
import Foundation
import ImageIO
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing
import UniformTypeIdentifiers

@MainActor
@Suite("Wallpaper cover store", .serialized)
struct WallpaperCoverStoreTests {
    private static func solidImage(_ color: NSColor, size: NSSize = NSSize(width: 8, height: 6)) -> NSImage {
        let image = NSImage(size: size)
        image.lockFocus()
        color.setFill()
        NSRect(origin: .zero, size: size).fill()
        image.unlockFocus()
        return image
    }

    private static func makeStore() throws -> (WallpaperCoverStore, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cover-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (WallpaperCoverStore(directory: ConfigurationDirectory(root: root)), root)
    }

    @Test("The orphan sweep keeps named covers and deletes the rest")
    func orphanSweep() throws {
        let (store, root) = try Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let kept = UUID()
        let orphan = UUID()
        let keptName = try #require(store.store(Self.solidImage(.red), for: kept))
        let orphanName = try #require(store.store(Self.solidImage(.blue), for: orphan))

        store.removeOrphans(keeping: [keptName])

        let covers = root.appendingPathComponent("Covers", isDirectory: true)
        let names = try Set(FileManager.default.contentsOfDirectory(atPath: covers.path))
        #expect(names == [keptName])
        #expect(!names.contains(orphanName))
    }

    @Test("Card cover reads preserve enough portrait pixels to fill the tile without caching the full poster")
    func cardCoverDecode() async throws {
        let (writer, root) = try Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let name = try #require(writer.store(Self.solidImage(.green, size: NSSize(width: 400, height: 600)), for: UUID()))
        let reader = WallpaperCoverStore(directory: ConfigurationDirectory(root: root))
        let tile = try #require(await reader.cover(named: name, filling: CGSize(width: 160, height: 90)))
        #expect(tile.width == 160 && tile.height == 240)
        let full = try #require(await reader.cover(named: name))
        #expect(full.size.width >= 400 && full.size.height >= 600)
    }

    @Test("A wide cover decodes tall enough to fill a square tile")
    func wideCoverFillsSquareTile() async throws {
        let (writer, root) = try Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let name = try #require(writer.store(Self.solidImage(.green, size: NSSize(width: 400, height: 100)), for: UUID()))
        let reader = WallpaperCoverStore(directory: ConfigurationDirectory(root: root))
        let tile = try #require(await reader.cover(named: name, filling: CGSize(width: 20, height: 20)))
        #expect(tile.width == 80 && tile.height == 20, "the short side came back shorter than the tile it has to fill")
    }

    @Test func concurrentColdReadsPreserveImages() async throws {
        let (writer, root) = try Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let names = try (0 ..< 50).map { _ in
            try #require(writer.store(Self.solidImage(.blue), for: UUID()))
        }
        let reader = WallpaperCoverStore(directory: ConfigurationDirectory(root: root))
        let tasks = names.map { name in Task { await reader.cover(named: name) } }
        for (name, task) in zip(names, tasks) {
            let expected = try #require(NSImage(contentsOf: root.appendingPathComponent("Covers/\(name)")))
            let actual = try #require(await task.value)
            #expect(actual.size == expected.size)
            #expect(abs(actual.size.width / actual.size.height - 8.0 / 6.0) < 0.0001)
        }
    }

    @Test func replacingCoverInvalidatesQueuedColdRead() async throws {
        let (writer, root) = try Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let name = try #require(writer.store(Self.solidImage(.red), for: id))
        let gate = PreviewWorkGate(limit: 1)
        let reader = WallpaperCoverStore(directory: ConfigurationDirectory(root: root), readGate: gate)
        let blocker = CoverReadBlocker()
        let holder = Task { await gate.run { await blocker.wait() } }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while await gate.activeCount == 0, ContinuousClock.now < deadline {
            await Task.yield()
        }
        try #require(await gate.activeCount == 1)
        let pending = Task { await reader.cover(named: name) }
        while await gate.queuedCount == 0, ContinuousClock.now < deadline {
            await Task.yield()
        }
        #expect(await gate.queuedCount == 1)
        _ = reader.store(Self.solidImage(.green, size: NSSize(width: 12, height: 9)), for: id)
        #expect(await pending.value?.size == NSSize(width: 12, height: 9))
        await blocker.open()
        await holder.value
        #expect(await reader.cover(named: name)?.size == NSSize(width: 12, height: 9))
        reader.remove(named: name)
        #expect(await reader.cover(named: name) == nil)
    }

    @Test("The Edit Desk's library sweeps against the one keep-set")
    func librarySweepsWithOneKeepSet() throws {
        let model = try RepositoryRoot.source("LiveWallpaper/Views/EditDesk/Library/SavedLibraryModel.swift")
        #expect(model.contains("inputs.savedCoverFileNames = { WallpaperCoverStore.keptFileNames() }"), "the Edit Desk's library sweeps against a set of its own")
        let sweeps = try RepositoryRoot.swiftFiles(under: "LiveWallpaper").flatMap { file in
            try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
                .filter { $0.contains("removeOrphans(") && !$0.contains("func removeOrphans") }
                .map { "\(RepositoryRoot.relativePath(of: file)): \($0.trimmingCharacters(in: .whitespaces))" }
        }
        let own = sweeps.filter { !$0.contains("removeOrphans(keeping: WallpaperCoverStore.keptFileNames())") && !$0.contains("removeOrphans(keeping: $0)") }
        #expect(own.isEmpty, Comment(rawValue: "sweeps with a keep-set of their own: \(own)"))
    }

    private actor CoverReadBlocker {
        private var opened = false
        private var continuation: CheckedContinuation<Void, Never>?
        func wait() async {
            if opened {
                return
            }
            await withCheckedContinuation { continuation = $0 }
        }

        func open() {
            opened = true
            continuation?.resume()
            continuation = nil
        }
    }
}
