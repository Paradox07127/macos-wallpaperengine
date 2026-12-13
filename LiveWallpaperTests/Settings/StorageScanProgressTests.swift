#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import Testing

@Suite("Storage page scan progress")
@MainActor
struct StorageScanProgressTests {
    @Test(.timeLimit(.minutes(1)))
    func eachLocationAdvancesProgressUntilTheTotal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("storage-progress-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let locations = try (0 ..< 6).map { index in
            let folder = root.appendingPathComponent("location-\(index)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: UInt8(index), count: 4096 * (index + 1)).write(to: folder.appendingPathComponent("file.bin"))
            return AppStorageLocation(kind: .temporary, url: folder)
        }
        let sources = [StorageLinkedSource(url: root.appendingPathComponent("gone", isDirectory: true), bookmark: Data([1, 2, 3]))]
        let model = StorageScanModel()
        model.totalLocations = locations.count + sources.count
        let generation = model.inventoryGeneration
        var progress: [Int] = []

        let measured = await StorageLinkedSources.scan(sources, locations: locations, excluding: []) { @MainActor measurement in
            model.record(measurement, generation: generation)
            progress.append(model.completedLocations)
        }

        #expect(progress == Array(1 ... model.totalLocations))
        #expect(model.completedLocations == model.totalLocations)
        #expect(Set(model.storageMeasurements.map(\.id)) == Set(measured.map(\.id)))
        #expect(measured.prefix(locations.count).map(\.location.id) == locations.map(\.id))
    }

    @Test func aSupersededPassDoesNotWriteItsResults() {
        let model = StorageScanModel()
        let stale = model.inventoryGeneration
        model.inventoryGeneration &+= 1
        let measurement = AppStorageMeasurement(
            location: AppStorageLocation(kind: .video, url: URL(fileURLWithPath: "/tmp/video")),
            bytes: 4096, fileCount: 1, status: .complete
        )

        model.record(measurement, generation: stale)
        #expect(model.storageMeasurements.isEmpty)
        #expect(model.completedLocations == 0)

        model.record(measurement, generation: model.inventoryGeneration)
        #expect(model.storageMeasurements.map(\.bytes) == [4096])
        #expect(model.completedLocations == 1)
    }
}
#endif
