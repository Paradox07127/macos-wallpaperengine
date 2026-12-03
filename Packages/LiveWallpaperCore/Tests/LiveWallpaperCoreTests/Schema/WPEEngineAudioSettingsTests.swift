import Foundation
import Testing
@testable import LiveWallpaperCore

@Suite("WPE engine audio settings")
struct WPEEngineAudioSettingsTests {
    @Test("Out-of-range values are clamped before they scale a gain")
    func clampsHostileValues() throws {
        #expect(try #require(WPEEngineAudioSettings.parse(["volume": .number(-40)])).volumeScale == 0)
        #expect(try #require(WPEEngineAudioSettings.parse(["volume": .number(1000)])).volumeScale == 1)
        // Non-finite is not an out-of-range number, it is not a number — it
        // reads as "no setting" rather than as full volume.
        #expect(WPEEngineAudioSettings.parse(["volume": .number(.infinity)]) == nil)
    }
}

/// Engine keys are bare names a wallpaper may also declare as its own property, so
/// the source matters: `presetSnapshot` is what the preset published, while the
/// layered map also carries the user's edits.
@Suite("Engine keys are read from the preset, not the user's edits")
struct WPEEngineKeySourceTests {
    private func descriptor(
        presetValues: [String: WallpaperEngineProjectPropertyValue],
        overrides: [String: WallpaperEngineProjectPropertyValue]
    ) -> SceneDescriptor {
        SceneDescriptor(
            workshopID: "1", cacheRelativePath: "wpe-cache/1", entryFile: "scene.pkg",
            capabilityTier: .imageOnly,
            propertyOverrides: overrides,
            presetID: presetValues.isEmpty ? nil : "p",
            presetSnapshot: presetValues
        )
    }

    @Test("A wallpaper's own `volume` slider is not mistaken for the engine's")
    func authorVolumeSliderIsNotEngineVolume() {
        // No preset at all — the layered map is exactly the user's edits, so
        // reading it would turn an author's slider into a master-gain scale.
        let d = descriptor(presetValues: [:], overrides: ["volume": .number(20)])
        #expect(WPEEngineAudioSettings.parse(d.presetSnapshot) == nil)
        // What the old source would have produced, for contrast: a 0.2 scale
        // applied to every sound in the scene.
        #expect(WPEEngineAudioSettings.parse(d.layeredPropertyValues())?.volumeScale == 0.2)
    }

    @Test("Saving a preset does not promote an author's slider into the engine's volume")
    func saveAsPresetDropsAuthorVolumeFromTheSnapshot() {
        let d = descriptor(presetValues: [:], overrides: ["volume": .number(20)])
        #expect(WPEEngineAudioSettings.parse(d.presetSnapshotForCurrentState()) == nil)
    }
}
