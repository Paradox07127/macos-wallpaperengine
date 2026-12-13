import Foundation
@testable import LiveWallpaperCore
import Testing

@MainActor
private final class MemorySchemePersistence: SchemePersisting {
    var stored: [ScreenScheme] = []
    private(set) var saveCount = 0

    func load() -> [ScreenScheme] {
        stored
    }

    func save(_ schemes: [ScreenScheme]) -> Bool {
        stored = schemes
        saveCount += 1
        return true
    }
}

private func configuration(screenID: UInt32 = 777) -> ScreenConfiguration {
    var config = ScreenConfiguration(
        screenID: screenID,
        wallpaper: .video(bookmarkData: Data([0x01, 0x02]))
    )
    config.displayFingerprint = "source-panel"
    config.playbackSpeed = 1.5
    return config
}

// MARK: - Schema

@Suite("Saved library covers")
struct SavedLibraryCoverTests {
    @Test("A scheme archived before covers existed still decodes")
    func schemeWithoutCoverDecodes() throws {
        // The hand-written `init(from:)` is the only decode path, so a missing
        // key has to be tolerated there rather than by a synthesized decoder.
        let json = try """
        {
          "id": "\(UUID().uuidString)",
          "name": "Legacy",
          "createdAt": 0,
          "updatedAt": 0,
          "configuration": \(String(data: JSONEncoder().encode(configuration()), encoding: .utf8)!),
          "overlay": \(String(data: JSONEncoder().encode(MonitorOverlayConfiguration.default), encoding: .utf8)!)
        }
        """
        let decoded = try JSONDecoder().decode(ScreenScheme.self, from: Data(json.utf8))
        #expect(decoded.coverFileName == nil)
        #expect(decoded.name == "Legacy")
    }

    @Test("A bookmark archived before covers existed still decodes")
    func bookmarkWithoutCoverDecodes() throws {
        let json = """
        {
          "id": "\(UUID().uuidString)",
          "label": "Legacy",
          "createdAt": 0,
          "content": {"video": {"bookmarkData": "CQ=="}}
        }
        """
        let decoded = try JSONDecoder().decode(WallpaperBookmark.self, from: Data(json.utf8))
        #expect(decoded.coverFileName == nil)
    }

    /// The cover stays named until the recapture lands: an unnamed PNG is an orphan to the
    /// sweep, and a recapture that yields no frame would leave the scheme blank for good.
    @MainActor
    @Test("Replacing a scheme keeps its identity, re-strips the display, and keeps its cover")
    func replaceKeepsIdentityAndKeepsCover() throws {
        let persistence = MemorySchemePersistence()
        let store = SchemeStore(persistence: persistence)
        let original = store.add(
            name: "Desk",
            configuration: configuration(),
            overlay: .default,
            sourceDisplayName: "Studio"
        )
        store.setCover("old.png", for: original.id)

        let replaced = try #require(
            store.replace(
                original.id,
                configuration: configuration(screenID: 999),
                overlay: .default,
                sourceDisplayName: "Desk Panel"
            )
        )

        #expect(replaced.id == original.id)
        #expect(replaced.name == original.name)
        #expect(replaced.createdAt == original.createdAt)
        #expect(replaced.updatedAt >= original.updatedAt)
        #expect(replaced.sourceDisplayName == "Desk Panel")
        #expect(replaced.configuration.screenID == ScreenScheme.unboundScreenID)
        #expect(replaced.configuration.displayFingerprint == nil)
        #expect(replaced.configuration.playbackSpeed == 1.5)
        #expect(replaced.coverFileName == "old.png")
        #expect(store.schemes.count == 1)
    }
}
