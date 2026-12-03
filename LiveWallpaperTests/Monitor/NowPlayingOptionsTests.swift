import XCTest
@testable import LiveWallpaper
import LiveWallpaperCore

final class NowPlayingOptionsTests: XCTestCase {
    private typealias Options = NowPlayingOptions
    private typealias Key = NowPlayingOptions.Key

    func testEveryFieldPersistsRoundTripsAndDropsAtDefault() {
        var options = Options()
        options.style = .vinyl
        options.accentSource = .custom
        options.customAccentHex = "#123456"
        options.opacity = 0.4
        options.textBrightness = 0.6
        options.titleFont = .monospaced
        options.alignment = .trailing
        options.titleScale = 1.3
        options.marquee = false
        options.showArtwork = false
        options.showArtist = false
        options.showAlbum = false
        options.showProgress = false
        options.showLyrics = true
        options.lyricsLines = 1
        options.showControls = false
        options.seekOnProgressDrag = false
        options.artworkShape = .circle
        options.artworkShadow = 0.2
        options.artworkScale = 1.5
        options.audioReactive = false
        options.audioIntensity = 1.8
        options.effectPulse = false
        options.effectChromatic = true
        options.effectShake = true
        options.effectRipple = true
        options.beatSensitivity = 2.2

        var alternate = options
        alternate.style = .aurora
        alternate.customAccentHex = "#FF8800"
        alternate.opacity = 0.35
        alternate.textBrightness = 0.75
        alternate.titleScale = 1.25
        alternate.artworkShape = .square
        alternate.artworkShadow = 0.8
        alternate.artworkScale = 0.75
        alternate.audioIntensity = 0.45
        alternate.beatSensitivity = 0.9

        for variant in [options, alternate] {
            let written = variant.applied(to: [:])
            XCTAssertEqual(written.count, 27, "a field stopped persisting: \(written.keys.sorted())")
            XCTAssertEqual(Options(written), variant)
            XCTAssertTrue(Options().applied(to: written).isEmpty)
        }
    }

    func testAppliedKeepsForeignKeys() {
        let existing: [String: MonitorWidgetOptionValue] = [
            "maxRows": .number(3),
            "columns": .stringList(["a", "b"]),
        ]
        var options = Options()
        options.opacity = 0.5

        let written = options.applied(to: existing)
        XCTAssertEqual(written["maxRows"]?.numberValue, 3)
        XCTAssertEqual(written["columns"], .stringList(["a", "b"]))
        XCTAssertEqual(written[Key.opacity]?.numberValue, 0.5)
    }

    func testNonFiniteNumbersFallBackToDefaults() {
        let options = Options([
            Key.opacity: .number(.nan),
            Key.titleScale: .number(.infinity),
            Key.artworkScale: .number(-.infinity),
        ])
        XCTAssertEqual(options.opacity, 1.0)
        XCTAssertEqual(options.titleScale, 1.0)
        XCTAssertEqual(options.artworkScale, 1.0)
    }
}
