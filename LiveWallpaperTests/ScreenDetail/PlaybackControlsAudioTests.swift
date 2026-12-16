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
}
