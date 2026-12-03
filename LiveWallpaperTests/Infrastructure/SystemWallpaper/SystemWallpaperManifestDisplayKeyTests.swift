import ColorSync
import CoreGraphics
import Foundation
@testable import LiveWallpaper
import Testing

@Suite("System wallpaper manifest display keys")
@MainActor
struct SystemWallpaperManifestDisplayKeyTests {
    private static let addedAt = Date(timeIntervalSince1970: 1_760_000_000)
    private static let uuidItem = SystemWallpaperManifest.Item(id: "uuid-item", title: "UUID", fileName: "uuid.mp4", addedAt: addedAt)
    private static let legacyItem = SystemWallpaperManifest.Item(id: "legacy-item", title: "Legacy", fileName: "legacy.mp4", addedAt: addedAt)

    /// A display that is attached right now, so CoreGraphics knows its UUID.
    private let displayID = CGMainDisplayID()

    private func displayUUID() throws -> String {
        let uuid = try #require(CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue())
        return CFUUIDCreateString(nil, uuid) as String
    }

    private func manifest(selections: [String: String] = [:], cleared: [String: Int] = [:]) -> SystemWallpaperManifest {
        SystemWallpaperManifest(version: SystemWallpaperManifest.currentVersion, items: [Self.uuidItem, Self.legacyItem],
                                displaySelections: selections, clearedDisplays: cleared)
    }

    private func makeService() throws -> (service: WallpaperExportService, root: URL) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("SystemWallpaperManifestDisplayKeyTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try SystemWallpaperCoding.encoder.encode(manifest()).write(to: root.appendingPathComponent("manifest.json"))
        let now = Self.addedAt
        let service = WallpaperExportService(dependencies: .init(
            sharedRoot: root, resolver: .live, now: { now }, makeThumbnailJPEG: { _ in nil }
        ))
        return (service, root)
    }

    private func manifestOnDisk(_ root: URL) throws -> SystemWallpaperManifest {
        try SystemWallpaperCoding.decoder.decode(SystemWallpaperManifest.self, from: Data(contentsOf: root.appendingPathComponent("manifest.json")))
    }

    @Test("Selecting and clearing write the display's UUID and its current ID")
    func writesUseDisplayUUID() throws {
        let uuid = try displayUUID()
        let legacyKey = String(displayID)
        let (service, root) = try makeService()
        defer { try? FileManager.default.removeItem(at: root) }

        try service.selectItem(Self.uuidItem.id, for: displayID)
        #expect(try manifestOnDisk(root).displaySelections == [uuid: Self.uuidItem.id, legacyKey: Self.uuidItem.id])

        try service.clearSelection(for: displayID, generation: 4)
        let cleared = try manifestOnDisk(root)
        #expect(cleared.clearedDisplays == [uuid: 4, legacyKey: 4])
        #expect(cleared.displaySelections.isEmpty)
    }

    @Test("The UUID entry wins over a stale entry under the display's old ID")
    func uuidEntryWinsOverLegacyID() throws {
        let uuid = try displayUUID()
        let legacyKey = String(displayID)
        let selected = SystemWallpaperManifest.selectedChoiceID

        let both = manifest(selections: [uuid: Self.uuidItem.id, legacyKey: Self.legacyItem.id])
        #expect(both.item(for: selected, displayID: displayID)?.id == Self.uuidItem.id)

        let clearedNow = manifest(selections: [legacyKey: Self.legacyItem.id], cleared: [uuid: 1])
        #expect(clearedNow.isCleared(displayID: displayID))
        #expect(clearedNow.item(for: selected, displayID: displayID) == nil)

        let reselected = manifest(selections: [uuid: Self.uuidItem.id], cleared: [legacyKey: 1])
        #expect(!reselected.isCleared(displayID: displayID), "a clear under the old ID outlived a newer UUID selection")
        #expect(reselected.item(for: selected, displayID: displayID)?.id == Self.uuidItem.id)
    }

    @Test("A manifest keyed only by display ID still resolves")
    func legacyIDKeysStillResolve() {
        let legacyKey = String(displayID)
        let selected = SystemWallpaperManifest.selectedChoiceID

        let legacy = manifest(selections: [legacyKey: Self.legacyItem.id])
        #expect(legacy.item(for: selected, displayID: displayID)?.id == Self.legacyItem.id)

        let legacyCleared = manifest(cleared: [legacyKey: 2])
        #expect(legacyCleared.isCleared(displayID: displayID))
        #expect(legacyCleared.item(for: selected, displayID: displayID) == nil)
    }
}
