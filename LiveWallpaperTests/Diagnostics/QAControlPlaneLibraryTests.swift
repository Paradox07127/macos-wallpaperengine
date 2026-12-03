#if DEBUG
import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import os
import Testing

@Suite("QA full library", .serialized)
@MainActor
struct QAControlPlaneLibraryTests {
    @Test("Read-only catalog exposes unmarked content and opaque Aerial IDs without probing or migration")
    func readOnlyCatalog() throws {
        let saved = WallpaperBookmark(label: "Saved", content: .video(bookmarkData: Data("saved-grant".utf8)))
        let aerial = AerialAsset(id: "sky", url: URL(fileURLWithPath: "/private/secret/sky.mov"), displayName: "Sky", category: nil, fileSize: nil, bookmarkData: Data("aerial-grant".utf8))
        var mutations = 0
        var probes = 0
        var inputs = SavedLibraryModel.Inputs()
        inputs.bookmarks = { [saved] }
        inputs.aerials = { .init(assets: [aerial]) }
        inputs.remapLibraryBookmark = { _, _ in mutations += 1 }
        inputs.sourceAvailable = { _ in probes += 1; return true }
        inputs.removeOrphanCovers = { _ in mutations += 1 }
        inputs.scanAerials = { mutations += 1 }
        let entries = try QALibraryCatalog.entries(inputs: inputs)
        #expect(entries.count == 2)
        #expect(entries.allSatisfy { !$0.bookmarked })
        let json = try JSONSerialization.data(withJSONObject: QALibraryCatalog.list(entries, arguments: [:]))
        let text = try #require(String(bytes: json, encoding: .utf8))
        #expect(!text.contains("/private/secret"))
        #expect(!text.contains("aerial-grant"))
        #expect(!text.contains("saved-grant"))
        #expect(mutations == 0 && probes == 0)
        #expect(try QALibraryCatalog.list(entries, arguments: ["bookmarked": true])["total"] as? Int == 0)
        #expect(try QALibraryCatalog.list(entries, arguments: ["source": "aerial"])["total"] as? Int == 1)
    }


    @Test("Full schemas expose typed inputs, required fields and bounded wait")
    func schemas() throws {
        let tools = QAControlPlane.libraryToolDescriptions
        let apply = try #require(tools.first { $0["name"] as? String == "wallpaper.applyLibraryItem" })
        let schema = try #require(apply["inputSchema"] as? [String: Any])
        #expect(schema["required"] as? [String] == ["screenID", "itemID"])
        #expect(schema["additionalProperties"] as? Bool == false)
        #expect(apply["outputSchema"] != nil)
        #expect(JSONSerialization.isValidJSONObject(tools))
    }
}
#endif
