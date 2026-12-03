import Foundation
import LiveWallpaperCore
import Testing
@testable import LiveWallpaper

@Suite("WPE history", .serialized) @MainActor
struct WPEHistoryTests {
    @Test("A Steam folder recorded under a copied manifest's id is the same entry as its re-download under the folder's id")
    func steamFolderReRecordReplacesManifestIDEntry() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("history-steam-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func entry(_ workshopID: String, inFolder relativePath: String) throws -> WPEHistoryEntry {
            let folder = root.appendingPathComponent(relativePath, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let origin = WPEOrigin(
                workshopID: workshopID, title: "Lunar Tear [4K]", originalType: .scene,
                sourceFolderBookmark: try #require(ResourceUtilities.createBookmark(for: folder)),
                cacheRelativePath: "wpe-cache/\(workshopID)", previewFileName: nil
            )
            return WPEHistoryEntry(origin: origin, importedAt: Date(timeIntervalSince1970: Double(workshopID) ?? 0))
        }

        try TestScratch.withCleanGlobalSettings {
            let manager = SettingsManager.shared
            let steamFolder = "steamapps/workshop/content/431960/3159206868"
            manager.recordWPEImport(try entry("2585024298", inFolder: steamFolder))
            manager.recordWPEImport(try entry("3159206868", inFolder: steamFolder))
            #expect(manager.loadGlobalSettings().recentWPEImports.map(\.origin.workshopID) == ["3159206868"])
        }
        // Control: outside Steam's layout a numeric folder name says nothing about the item, so two ids stay two entries.
        try TestScratch.withCleanGlobalSettings {
            let manager = SettingsManager.shared
            manager.recordWPEImport(try entry("2585024298", inFolder: "loose/3159206868"))
            manager.recordWPEImport(try entry("3159206868", inFolder: "loose/3159206868"))
            #expect(manager.loadGlobalSettings().recentWPEImports.map(\.origin.workshopID) == ["3159206868", "2585024298"])
        }
    }

    @Test("Re-recording a Steam folder replaces only that folder's entry, not another folder whose manifest names it")
    func steamFolderReRecordKeepsOtherFolderNamingIt() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("history-steam-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func entry(_ workshopID: String, inFolder itemID: String) throws -> WPEHistoryEntry {
            let folder = root.appendingPathComponent("steamapps/workshop/content/431960/\(itemID)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let origin = try WPEOrigin(
                workshopID: workshopID, title: "Item \(itemID)", originalType: .scene,
                sourceFolderBookmark: #require(ResourceUtilities.createBookmark(for: folder)),
                cacheRelativePath: "wpe-cache/\(workshopID)", previewFileName: nil
            )
            return WPEHistoryEntry(origin: origin, importedAt: Date(timeIntervalSince1970: Double(workshopID) ?? 0))
        }

        try TestScratch.withCleanGlobalSettings {
            let manager = SettingsManager.shared
            try manager.recordWPEImport(entry("100", inFolder: "200"))
            try manager.recordWPEImport(entry("200", inFolder: "300"))
            try manager.recordWPEImport(entry("200", inFolder: "200"))
            #expect(manager.loadGlobalSettings().recentWPEImports.map(\.origin.steamFolderItemID) == ["200", "300"])
        }
    }

    @Test("A local copy whose manifest still names a Steam item is recorded beside that item, not over it")
    func localCopyIsRecordedBesideSteamOriginal() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("history-local-copy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func entry(inFolder relativePath: String, importedAt: Double) throws -> WPEHistoryEntry {
            let folder = root.appendingPathComponent(relativePath, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let origin = try WPEOrigin(
                workshopID: "2585024298", title: "Lunar Tear [4K]", originalType: .video,
                sourceFolderBookmark: #require(ResourceUtilities.createBookmark(for: folder)),
                cacheRelativePath: "wpe-cache/2585024298", previewFileName: nil
            )
            return WPEHistoryEntry(origin: origin, importedAt: Date(timeIntervalSince1970: importedAt))
        }

        try TestScratch.withCleanGlobalSettings {
            let manager = SettingsManager.shared
            try manager.recordWPEImport(entry(inFolder: "steamapps/workshop/content/431960/2585024298", importedAt: 1))
            try manager.recordWPEImport(entry(inFolder: "Wallpapers/edit", importedAt: 2))
            let recent = manager.loadGlobalSettings().recentWPEImports
            #expect(recent.map(\.origin.steamFolderItemID) == [nil, "2585024298"])
        }
        // Control: two local copies of one manifest id stay one entry.
        try TestScratch.withCleanGlobalSettings {
            let manager = SettingsManager.shared
            try manager.recordWPEImport(entry(inFolder: "Wallpapers/edit", importedAt: 1))
            try manager.recordWPEImport(entry(inFolder: "Wallpapers/edit-again", importedAt: 2))
            let recent = manager.loadGlobalSettings().recentWPEImports
            #expect(recent.map(\.importedAt) == [Date(timeIntervalSince1970: 2)])
        }
    }

    @Test("Legacy JSON without sizeBytes decodes to nil")
    func legacyDecodeWithoutSize() throws {
        let entry = makeEntry("7", title: "Legacy")
        let data = try JSONEncoder().encode(entry)
        #expect(!String(decoding: data, as: UTF8.self).contains("sizeBytes"))

        let decoded = try JSONDecoder().decode(WPEHistoryEntry.self, from: data)
        #expect(decoded.sizeBytes == nil)
        #expect(decoded.origin.workshopID == "7")
    }

    private func makeEntry(
        _ workshopID: String,
        title: String? = nil,
        lastUsedAt: Date? = nil,
        sizeBytes: Int64? = nil
    ) -> WPEHistoryEntry {
        let origin = WPEOrigin(
            workshopID: workshopID,
            title: title ?? "Wallpaper \(workshopID)",
            originalType: .video,
            sourceFolderBookmark: Data(workshopID.utf8),
            cacheRelativePath: "wpe-cache/\(workshopID)",
            previewFileName: "preview.gif"
        )
        return WPEHistoryEntry(
            origin: origin,
            importedAt: Date(timeIntervalSince1970: Double(workshopID) ?? 0),
            lastUsedAt: lastUsedAt,
            sizeBytes: sizeBytes
        )
    }
}
