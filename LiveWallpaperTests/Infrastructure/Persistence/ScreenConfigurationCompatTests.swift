import AppKit
import Foundation
import LiveWallpaperCore
import Testing
@testable import LiveWallpaper

@Suite("ScreenConfiguration / GlobalSettings persistence compatibility")
struct ScreenConfigurationCompatTests {
    @Test("sceneClickCaptureEnabled round-trips off and decodes legacy blobs as on")
    func sceneClickCaptureRoundTripAndLegacyBlobsTurnOn() throws {
        var config = ScreenConfiguration(
            screenID: 12_345,
            wallpaper: .video(bookmarkData: Data([0xAA, 0xBB])),
            savedVideoBookmarkData: Data([0xAA, 0xBB])
        )
        config.sceneClickCaptureEnabled = false

        let encoded = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(ScreenConfiguration.self, from: encoded)
        #expect(decoded.sceneClickCaptureEnabled == false)

        var dict = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        dict.removeValue(forKey: "sceneHotZoneInputEnabled")
        let missing = try JSONSerialization.data(withJSONObject: dict, options: .sortedKeys)
        #expect(try JSONDecoder().decode(ScreenConfiguration.self, from: missing).sceneClickCaptureEnabled == true)

        dict["sceneClickCaptureEnabled"] = false
        let legacy = try JSONSerialization.data(withJSONObject: dict, options: .sortedKeys)
        #expect(try JSONDecoder().decode(ScreenConfiguration.self, from: legacy).sceneClickCaptureEnabled == true)
    }

    @Test("Malformed wpeOrigin blob falls back to nil without invalidating the rest")
    func lossilyDecodesMalformedWPEOrigin() throws {
        let origin = WPEOrigin(
            workshopID: "x",
            title: "Lossy",
            originalType: .scene,
            sourceFolderBookmark: Data([0x00]),
            cacheRelativePath: nil,
            previewFileName: nil
        )
        var config = ScreenConfiguration(
            screenID: 1,
            wallpaper: .video(bookmarkData: Data([0x01]))
        )
        config.wpeOrigin = origin

        let baseline = try JSONEncoder().encode(config)
        var dict = try #require(JSONSerialization.jsonObject(with: baseline) as? [String: Any])
        dict["wpeOrigin"] = ["totally": "wrong"]
        let mutated = try JSONSerialization.data(withJSONObject: dict, options: .sortedKeys)

        let decoded = try JSONDecoder().decode(ScreenConfiguration.self, from: mutated)

        #expect(decoded.wpeOrigin == nil, "Malformed WPE blob must not invalidate the whole configuration")
        #expect(decoded.screenID == 1)
    }

    @Test("Malformed recentWPEImports falls back to empty array without losing other settings")
    func lossilyDecodesMalformedRecentImports() throws {
        let baseline = try JSONEncoder().encode(GlobalSettings(pauseOnFullScreen: true))
        var dict = try #require(JSONSerialization.jsonObject(with: baseline) as? [String: Any])
        dict["recentWPEImports"] = ["malformed-not-an-array-of-entries"]
        let mutated = try JSONSerialization.data(withJSONObject: dict, options: .sortedKeys)

        let settings = try JSONDecoder().decode(GlobalSettings.self, from: mutated)

        #expect(settings.recentWPEImports.isEmpty)
        #expect(settings.pauseOnFullScreen == true)
    }
}
