import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Playback controls audio slider")
struct PlaybackControlsAudioTests {
    @Test("The bottom of the slider mutes and the rest maps onto the full volume range")
    func sliderDeadZoneMutesAndRemaps() {
        #expect(PlaybackControls.audioIsMuted(atSliderValue: 0.03))
        #expect(PlaybackControls.audioIsMuted(atSliderValue: PlaybackControls.audioDeadZone))
        #expect(!PlaybackControls.audioIsMuted(atSliderValue: 0.05))
        #expect(PlaybackControls.audioPercent(atSliderValue: 0.52) == 50)
        #expect(PlaybackControls.audioPercent(atSliderValue: 1) == 100)
        let slider = PlaybackControls.audioSliderValue(volume: 0.3, muted: false)
        #expect(abs(PlaybackControls.audioVolume(atSliderValue: slider) - 0.3) < 1e-9)
        #expect(PlaybackControls.audioSliderValue(volume: 0.3, muted: true) == 0)
    }

    @Test("The menu-bar volume row sits where the detail slider puts the same volume", arguments: [0.5, 0.02])
    func menuBarReadoutUsesDetailSliderMapping(volume: Double) throws {
        let url = try #require(URL(string: "https://shadertoy.com/view/abc"))
        let origin = try #require(TrustedHTMLOrigin(url: url))
        var html = HTMLConfig.default
        html.muteAudio = false
        html.audioVolume = volume
        let config = ScreenConfiguration(screenID: 1, wallpaper: .html(source: .url(url), config: html))

        let readout = try #require(MenuBarContent.audioReadout(for: config, trustedOrigins: [origin]))
        #expect(!PlaybackControls.audioIsMuted(atSliderValue: readout.level), "a playing page reads as muted")
        #expect(PlaybackControls.audioPercent(atSliderValue: readout.level) == Int((volume * 100).rounded()))
    }
}
