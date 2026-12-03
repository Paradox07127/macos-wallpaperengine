import Foundation
@testable import LiveWallpaperCore
import Testing

@Suite("Playlist clock alignment persistence")
struct PlaylistClockAlignmentDecodingTests {
    @Test("Clock alignment round-trips and older configurations decode with it off")
    func clockAlignmentRoundTripAndLegacyDefault() throws {
        var config = ScreenConfiguration(screenID: 1, videoBookmarkData: Data([1]), playlistBookmarks: [Data([2])])
        #expect(!config.playlistAlignsToClock)
        config.playlistAlignsToClock = true
        let data = try JSONEncoder().encode(config)
        #expect(try JSONDecoder().decode(ScreenConfiguration.self, from: data).playlistAlignsToClock)

        var legacy = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "playlistAlignsToClock")
        let decoded = try JSONDecoder().decode(ScreenConfiguration.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(!decoded.playlistAlignsToClock)
    }
}
