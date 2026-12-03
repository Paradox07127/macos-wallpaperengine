import XCTest
@testable import LiveWallpaper
import LiveWallpaperCore

final class MusicOverlaySectionTests: XCTestCase {
    private typealias Layout = MusicOverlayLayout

    private func layer(
        size: MusicOverlaySize = .medium,
        x: Double = 0,
        y: Double = 0,
        options: [String: MonitorWidgetOptionValue] = [:]
    ) -> MusicOverlayConfiguration {
        MusicOverlayConfiguration(enabled: true, size: size, x: x, y: y, options: options)
    }

    func testLegacyBoardWidgetDoesNotDecodeIntoTheBoard() throws {
        let json = """
        {"enabled":true,"level":"desktop","board":{"schemaVersion":4,"widgets":[
        {"kind":"cpu","size":"s","x":0,"y":0},
        {"kind":"nowPlaying","size":"m","x":0.5,"y":0.5}
        ],"refreshHz":1,"mouseInteractionEnabled":false}}
        """
        let overlay = try JSONDecoder().decode(
            MonitorOverlayConfiguration.self, from: Data(json.utf8)
        )
        XCTAssertEqual(overlay.board.widgets.map(\.kind), [.cpu])
        XCTAssertEqual(overlay.music, .default)
    }

    func testSettingOptionsKeepsPositionSizeAndUnknownKeys() {
        let base = layer(size: .large, x: 0.2, y: 0.3, options: ["lyricsMode": .string("karaoke")])
        let next = Layout.settingOptions(on: base) {
            $0.opacity = 0.5
            $0.marquee = true
            $0.showAlbum = false
            $0.artworkShape = .circle
        }

        XCTAssertEqual(next.size, base.size)
        XCTAssertEqual(next.x, base.x)
        XCTAssertEqual(next.y, base.y)
        XCTAssertEqual(next.options["lyricsMode"]?.stringValue, "karaoke")
        XCTAssertEqual(next.options[NowPlayingOptions.Key.artworkShape]?.stringValue, "circle")

        let options = NowPlayingOptions(next.options)
        XCTAssertEqual(options.opacity, 0.5)
        XCTAssertTrue(options.marquee)
        XCTAssertFalse(options.showAlbum)
    }

    // MARK: Preview wiring (source contracts)

}
