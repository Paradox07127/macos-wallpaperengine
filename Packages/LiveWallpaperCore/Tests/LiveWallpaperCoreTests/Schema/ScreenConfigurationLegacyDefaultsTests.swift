import Foundation
@testable import LiveWallpaperCore
import Testing

@Suite("ScreenConfiguration decode defaults")
struct ScreenConfigurationLegacyDefaultsTests {
    /// A config persisted before `frameRateLimit` existed. `encode(to:)` always writes the key,
    /// so this shape only reaches us from an older build's stored JSON.
    private func decodeWithoutFrameRateLimit(
        _ configuration: ScreenConfiguration
    ) throws -> ScreenConfiguration {
        let data = try JSONEncoder().encode(configuration)
        let json = try JSONSerialization.jsonObject(with: data)
        var object = try #require(json as? [String: Any])
        #expect(object["frameRateLimit"] != nil, "the key must exist before the test can drop it")
        object.removeValue(forKey: "frameRateLimit")
        let stripped = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(ScreenConfiguration.self, from: stripped)
    }

    private var sceneDescriptor: SceneDescriptor {
        SceneDescriptor(
            workshopID: "123",
            cacheRelativePath: "wpe-cache/123",
            entryFile: "scene.json",
            capabilityTier: .imageOnly
        )
    }

    @Test("A scene stored before the key existed is capped, not uncapped")
    func sceneWithoutKeyIsNotUncapped() throws {
        let built = ScreenConfiguration(screenID: 4, wallpaper: .scene(sceneDescriptor))
        let decoded = try decodeWithoutFrameRateLimit(built)
        #expect(decoded.frameRateLimit == .fps30)
        // Control: the two cases are genuinely different, so the assertion above is not
        // satisfied by whatever the decoder happens to fall back to for every type.
        let video = ScreenConfiguration(screenID: 4, wallpaper: .video(bookmarkData: Data([1])))
        let decodedVideo = try decodeWithoutFrameRateLimit(video)
        #expect(decodedVideo.frameRateLimit == .matchDisplay)
    }

    @Test("A stored playback speed outside the supported range decodes clamped", arguments: [
        (0.0, 0.25), (-3.0, 0.25), (9.0, 4.0), (1.5, 1.5),
    ])
    func storedPlaybackSpeedIsClamped(stored: Double, expected: Double) throws {
        let configuration = ScreenConfiguration(screenID: 4, wallpaper: .video(bookmarkData: Data([1])))
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(configuration)) as? [String: Any])
        object["playbackSpeed"] = stored
        let decoded = try JSONDecoder().decode(ScreenConfiguration.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.playbackSpeed == expected)
    }

    @Test("Library shuffle exclusions round-trip and an empty list writes no key")
    func libraryShuffleExclusionsRoundTrip() throws {
        var configuration = ScreenConfiguration(screenID: 4, wallpaper: .video(bookmarkData: Data([1])))
        let emptyJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(configuration))
        #expect((emptyJSON as? [String: Any])?["libraryShuffleExcludedIDs"] == nil)

        configuration.libraryShuffleExcludedIDs = ["workshop:1", "bookmark:2", "aerial:/a.mov"]
        let decoded = try JSONDecoder().decode(ScreenConfiguration.self, from: JSONEncoder().encode(configuration))
        #expect(decoded.libraryShuffleExcludedIDs == ["workshop:1", "bookmark:2", "aerial:/a.mov"])
    }
}
