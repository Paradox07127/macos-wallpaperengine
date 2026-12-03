import Foundation
import Testing
@testable import LiveWallpaperCore

@Suite("Monitor overlay configuration")
struct MonitorOverlayConfigurationTests {
    @Test("An unknown music level or size falls back to the defaults")
    func unknownMusicEnumsFallBack() throws {
        let json = #"{ "music": { "enabled": true, "level": "middle", "size": "xl" } }"#
        let decoded = try JSONDecoder().decode(
            MonitorOverlayConfiguration.self, from: Data(json.utf8)
        )
        #expect(decoded.music.enabled == true)
        #expect(decoded.music.level == .desktop)
        #expect(decoded.music.size == .medium)
    }

    @Test("A malformed board field makes the whole display entry undecodable")
    func malformedBoardFailsTheEntry() throws {
        let json = #"{ "enabled": true, "level": "front", "board": {"refreshHz": "bad"} }"#
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(MonitorOverlayConfiguration.self, from: Data(json.utf8))
        }
    }

    @Test("A board written while the layer was a widget drops it at decode")
    func legacyMusicWidgetIsNotABoardWidget() throws {
        let json = """
        {"enabled":true,"board":{"widgets":[
        {"kind":"gpu","size":"m","x":0,"y":0},
        {"kind":"nowPlaying","size":"m","x":0.5,"y":0.5}
        ]}}
        """
        let decoded = try JSONDecoder().decode(
            MonitorOverlayConfiguration.self, from: Data(json.utf8)
        )
        #expect(decoded.board.widgets.map(\.kind) == [.gpu])
        #expect(decoded.music == .default)
    }

    // MARK: - GlobalSettings carries the overlays

    @Test("GlobalSettings round-trips its per-display overlays")
    func globalSettingsRoundTripsOverlays() throws {
        var settings = GlobalSettings()
        settings.monitorOverlays = ["1552:16843:0": MonitorOverlayConfiguration(enabled: true, level: .front)]

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(GlobalSettings.self, from: data)
        #expect(decoded.monitorOverlays["1552:16843:0"]?.enabled == true)
        #expect(decoded.monitorOverlays["1552:16843:0"]?.level == .front)
    }
}
