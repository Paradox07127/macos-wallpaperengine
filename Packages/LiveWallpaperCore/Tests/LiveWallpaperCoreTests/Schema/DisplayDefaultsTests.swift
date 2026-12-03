import Foundation
import Testing
@testable import LiveWallpaperCore

@Suite("DisplayDefaults")
struct DisplayDefaultsTests {
    @Test("Reset playback applies only playback defaults and preserves content")
    func resetPlaybackPreservesContent() {
        var defaults = DisplayDefaults()
        defaults.scene.muted = false
        defaults.scene.videoVolume = 0.35
        defaults.scene.frameRateLimit = .fps15
        defaults.scene.fitMode = .aspectFit
        defaults.scene.sceneMouseInteractionEnabled = false
        defaults.scene.sceneClickCaptureEnabled = true

        let descriptor = SceneDescriptor(
            workshopID: "123",
            cacheRelativePath: "wpe-cache/123",
            entryFile: "scene.json",
            capabilityTier: .imageOnly
        )
        var configuration = ScreenConfiguration(
            screenID: 9,
            wallpaper: .scene(descriptor),
            frameRateLimit: .matchDisplay,
            particleEffect: .rain,
            scheduleSlots: [
                ScheduleSlot(
                    id: UUID(uuidString: "00000000-0000-0000-0000-000000000101")!,
                    startHour: 8,
                    endHour: 17,
                    videoBookmarkData: Data([0x01]),
                    label: "Work"
                )
            ],
            playlistBookmarks: [Data([0x02])],
            shufflePlaylist: true,
            playlistRotationMinutes: 20,
            setAsLockScreen: true
        )
        configuration.muted = true
        configuration.videoVolume = 1.0
        configuration.sceneMouseInteractionEnabled = true
        configuration.sceneClickCaptureEnabled = false

        configuration.resetPlayback(to: defaults)

        #expect(configuration.activeWallpaper == .scene(descriptor))
        #expect(configuration.frameRateLimit == .fps15)
        #expect(configuration.fitMode == .aspectFit)
        #expect(configuration.muted == false)
        #expect(configuration.videoVolume == 0.35)
        #expect(configuration.sceneMouseInteractionEnabled == false)
        #expect(configuration.sceneClickCaptureEnabled == true)
        #expect(configuration.particleEffect == .rain)
        #expect(configuration.scheduleSlots?.count == 1)
        #expect(configuration.playlistBookmarks == [Data([0x02])])
        #expect(configuration.shufflePlaylist == true)
        #expect(configuration.playlistRotationMinutes == 20)
        #expect(configuration.setAsLockScreen == true)
    }

    @Test("Legacy blobs without the migration marker decode scene interaction as on")
    func legacyBlobTurnsSceneInteractionOn() throws {
        let legacy = Data("""
        {
          "video": {"interactiveInputEnabled": false},
          "html": {"interactiveInputEnabled": false},
          "scene": {"interactiveInputEnabled": false}
        }
        """.utf8)

        let decoded = try JSONDecoder().decode(DisplayDefaults.self, from: legacy)

        #expect(decoded.scene.interactiveInputEnabled == true)
        #expect(decoded.html.interactiveInputEnabled == false)
        #expect(decoded.video.interactiveInputEnabled == false)
    }

    @Test("Scene interaction turned off after migration survives a round-trip")
    func sceneInteractionOffSurvivesRoundTrip() throws {
        var defaults = DisplayDefaults()
        defaults.scene.interactiveInputEnabled = false

        let encoded = try JSONEncoder().encode(defaults)
        let decoded = try JSONDecoder().decode(DisplayDefaults.self, from: encoded)

        #expect(decoded == defaults)
    }
}
