import Foundation
@testable import LiveWallpaper
import Testing

@Suite("WPE storage inventory: off-main walk, budget, cancellation")
struct WPEStorageInventoryTests {
    @Test("A budget smaller than the tree stops the walk short")
    func budgetStopsTheWalkShort() async throws {
        let directory = try makeFixture(fileCount: 40, bytesPerFile: 16)
        defer { try? FileManager.default.removeItem(at: directory) }
        let roots = WPEStorageInventory.ScanRoots(steamRoot: nil, engineAssetsRoot: directory)

        let full = await WPEStorageInventoryScanner.shared.scan(roots: roots, budget: .max)
        let capped = await WPEStorageInventoryScanner.shared.scan(roots: roots, budget: 10)

        #expect(capped.engineAssetsBytes < full.engineAssetsBytes)
        #expect(capped.engineAssetsBytes > 0, "the budget stopped the walk before it read anything")
    }

    @Test("A cancelled task stops the walk before it reads an entry")
    func cancelledWalkStopsImmediately() async throws {
        let directory = try makeFixture(fileCount: 40, bytesPerFile: 16)
        defer { try? FileManager.default.removeItem(at: directory) }

        let task = Task { () -> UInt64 in
            // Start walking only once cancellation is already visible, so the
            // assertion does not race the enumerator.
            while !Task.isCancelled {
                await Task.yield()
            }
            var visited = 0
            var complete = true
            return WPEStoragePaths.allocatedBytes(at: directory, budget: .max, visited: &visited, complete: &complete)
        }
        task.cancel()

        #expect(await task.value == 0)
    }

    @Test("A symlink as the root still measures the tree behind it")
    func symlinkRootIsMeasured() throws {
        let directory = try makeFixture(fileCount: 4, bytesPerFile: 16)
        defer { try? FileManager.default.removeItem(at: directory) }
        let link = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPEStorageInventoryTests-link-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: directory)
        defer { try? FileManager.default.removeItem(at: link) }

        #expect(WPEStoragePaths.allocatedBytes(at: link) == WPEStoragePaths.allocatedBytes(at: directory))
        #expect(WPEStoragePaths.allocatedBytes(at: link) > 0)
    }

    @Test("An unreadable subdirectory marks the inventory incomplete")
    func unreadableSubdirectoryIsIncomplete() async throws {
        let directory = try makeFixture(fileCount: 4, bytesPerFile: 16)
        let locked = directory.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data(repeating: 0xEF, count: 16).write(to: locked.appendingPathComponent("inside.bin"))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: directory)
        }

        let inventory = await WPEStorageInventoryScanner.shared.scan(
            roots: WPEStorageInventory.ScanRoots(steamRoot: nil, engineAssetsRoot: directory),
            budget: .max
        )

        #expect(inventory.engineAssetsBytes > 0)
        #expect(inventory.isIncomplete, "an unreadable subtree was reported as an exact total")
    }

    private func makeFixture(fileCount: Int, bytesPerFile: Int) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WPEStorageInventoryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let payload = Data(repeating: 0xAB, count: bytesPerFile)
        for index in 0 ..< fileCount {
            try payload.write(to: root.appendingPathComponent("file-\(index).bin"))
        }
        return root
    }
}
