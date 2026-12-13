import Foundation
@testable import LiveWallpaperCore
import Testing

// MARK: - Fixtures

/// Every capturable field is off its default, so a round-trip that silently drops
/// one shows up as an inequality instead of matching by coincidence.
private func richConfiguration(
    screenID: UInt32 = 777,
    fingerprint: String? = "source-panel-fingerprint"
) -> ScreenConfiguration {
    var config = ScreenConfiguration(
        screenID: screenID,
        wallpaper: .video(bookmarkData: Data([0x11, 0x22, 0x33])),
        playbackSpeed: 1.75,
        fitMode: .aspectFit,
        videoDisplayMode: .spanAllDisplays,
        frameRateLimit: .fps30,
        particleEffect: .snow,
        playlistBookmarks: [Data([0xAA]), Data([0xBB])],
        shufflePlaylist: true,
        playlistRotationMinutes: 17,
        playlistCursorIndex: 1,
        setAsLockScreen: true
    )
    config.displayFingerprint = fingerprint
    config.playlistPrimaryIndex = 2
    config.wallpaperMode = .schedule
    config.muted = false
    config.videoVolume = 0.42
    config.videoColorSpace = .displayP3
    config.sceneMouseInteractionEnabled = false
    config.sceneClickCaptureEnabled = false
    config.savedVideoPackageEntryName = "scene.pkg/main.mp4"
    config.scheduleSettledUntil = Date(timeIntervalSinceReferenceDate: 800_000_000)
    return config
}

private func richOverlay() -> MonitorOverlayConfiguration {
    MonitorOverlayConfiguration(
        enabled: true,
        level: .front,
        music: MusicOverlayConfiguration(
            enabled: true,
            level: .front,
            size: .large,
            x: 0.1,
            y: 0.2
        ),
        board: MonitorBoardConfiguration(
            widgets: [
                MonitorWidgetPlacement(kind: .cpu, size: .large, x: 0.8, y: 0.9),
            ],
            refreshHz: 2.0,
            mouseInteractionEnabled: true
        )
    )
}

// MARK: - Schema

@Suite("ScreenScheme capture / apply")
struct ScreenSchemeTests {
    @Test("Applying a captured scheme reproduces every field but the display identity and the weather layer")
    func captureApplyRoundTripPreservesEveryOtherField() {
        let source = richConfiguration()
        // Held in a local: each `richOverlay()` call mints fresh widget UUIDs.
        let overlay = richOverlay()
        let scheme = ScreenScheme(
            name: "Desk setup",
            configuration: source,
            overlay: overlay,
            sourceDisplayName: "Studio Display"
        )

        let applied = scheme.rebound(to: 4242, fingerprint: "target-panel-fingerprint")

        // Whole-struct comparison on purpose: a field added to
        // ScreenConfiguration later is covered without editing this test.
        var expected = source
        expected.screenID = 4242
        expected.displayFingerprint = "target-panel-fingerprint"
        expected.clearLegacyWeatherOverlay()
        #expect(applied == expected)

        // Spot checks so a failure reads as something other than "structs differ".
        #expect(applied.screenID == 4242)
        #expect(applied.displayFingerprint == "target-panel-fingerprint")
        #expect(applied.playbackSpeed == source.playbackSpeed)
        #expect(applied.videoVolume == source.videoVolume)
        #expect(applied.effectConfig == source.effectConfig)
        #expect(applied.playlistBookmarks == source.playlistBookmarks)
        #expect(applied.videoDisplayMode == source.videoDisplayMode)
        #expect(scheme.overlay == overlay)
    }

    @Test("reboundToDisplay moves both identity fields together")
    func reboundMovesBothIdentityFields() {
        let rebound = richConfiguration().reboundToDisplay(9, fingerprint: nil)
        #expect(rebound.screenID == 9)
        #expect(rebound.displayFingerprint == nil)
    }
}

// MARK: - Store

@MainActor
private final class InMemorySchemePersistence: SchemePersisting {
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

@Suite("SchemeStore behavior")
@MainActor
struct SchemeStoreTests {
    private func makeStore(
        seed: [ScreenScheme] = []
    ) -> (SchemeStore, InMemorySchemePersistence) {
        let persistence = InMemorySchemePersistence()
        persistence.stored = seed
        return (SchemeStore(persistence: persistence), persistence)
    }

    @Test("A refreshed video grant reaches the scheme that archives it and leaves the others alone")
    func videoBookmarkRefreshReachesTheMatchingScheme() {
        let (store, persistence) = makeStore()
        let stale = Data([0x01])
        let refreshed = Data([0x02])
        let holder = store.add(
            name: "Holder", configuration: ScreenConfiguration(screenID: 1, videoBookmarkData: stale), overlay: .default
        )
        let other = store.add(
            name: "Other", configuration: ScreenConfiguration(screenID: 1, videoBookmarkData: Data([0x03])), overlay: .default
        )

        store.replaceVideoBookmark(matching: stale, with: refreshed)

        #expect(
            persistence.stored.first { $0.id == holder.id }?.configuration.videoBookmarkData == refreshed,
            "the scheme still archives the stale grant after the video was refreshed"
        )
        #expect(store.schemes.first { $0.id == other.id }?.configuration == other.configuration)
    }

    @Test("A change the archive refuses to save leaves the store showing what is saved")
    func refusedSaveRollsBack() {
        let saved = ScreenScheme(name: "Saved", configuration: ScreenConfiguration(screenID: 1, videoBookmarkData: Data([0x01])), overlay: .default)
        let store = SchemeStore(persistence: RefusingSchemePersistence(stored: [saved]))

        store.add(name: "Unsaved", configuration: ScreenConfiguration(screenID: 1, videoBookmarkData: Data([0x02])), overlay: .default)
        #expect(store.schemes.map(\.name) == ["Saved"], "the store shows an added scheme that was never saved")
        store.rename(saved.id, to: "Renamed")
        #expect(store.schemes.map(\.name) == ["Saved"], "the store shows a rename that was never saved")
        store.remove(saved.id)
        #expect(store.schemes.map(\.id) == [saved.id], "the store hides a scheme whose removal was never saved")
    }
}

@MainActor
private final class RefusingSchemePersistence: SchemePersisting {
    let stored: [ScreenScheme]

    init(stored: [ScreenScheme]) {
        self.stored = stored
    }

    func load() -> [ScreenScheme] {
        stored
    }

    func save(_: [ScreenScheme]) -> Bool {
        false
    }
}

@Suite("ScreenScheme decode resilience")
struct ScreenSchemeDecodeResilienceTests {
    @Test("A corrupt overlay costs that scheme its overlay, not the whole archive")
    func corruptOverlayKeepsTheArchive() throws {
        let good = ScreenScheme(
            name: "Good",
            configuration: ScreenConfiguration(screenID: 1, videoBookmarkData: Data([0x01])),
            overlay: MonitorOverlayConfiguration(enabled: true, level: .front)
        )
        let encoded = try JSONEncoder().encode([good, good])
        var json = try #require(
            try JSONSerialization.jsonObject(with: encoded) as? [[String: Any]]
        )
        json[1]["name"] = "Broken"
        json[1]["overlay"] = [
            "enabled": true,
            "board": ["widgets": "corrupt-not-an-array"],
        ] as [String: Any]

        let payload = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode([ScreenScheme].self, from: payload)

        #expect(decoded.count == 2)
        #expect(decoded[0].overlay.level == .front)
        #expect(decoded[1].name == "Broken")
        #expect(decoded[1].overlay == MonitorOverlayConfiguration.default)
    }
}
