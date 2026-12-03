import Foundation
import Testing
@testable import LiveWallpaperCore

@Suite("Scene preset persistence")
struct ScenePresetPersistenceTests {
    @Test("A preset stored before the rename flag existed still decodes")
    func decodesRecordWithoutRenameFlag() throws {
        let json = """
        { "id": "3471679253", "name": "Sunset", "baseWorkshopID": "3448877775",
          "values": {"a": 1}, "source": {"kind": "workshop", "workshopID": "3471679253"},
          "createdAt": 0 }
        """
        let decoded = try JSONDecoder().decode(ScenePreset.self, from: Data(json.utf8))

        #expect(decoded.name == "Sunset")
        #expect(decoded.hasUserAssignedName == false)
    }

    @Test("One unreadable preset does not drop the rest of the library")
    func libraryDecodeIsLossy() throws {
        let json = """
        { "scenePresets": {
            "good": { "id": "good", "name": "Good", "baseWorkshopID": "3448877775",
                      "values": {"a": 1}, "source": {"kind": "local"},
                      "createdAt": 0 },
            "bad":  { "id": "bad" }
        } }
        """

        let decoded = try JSONDecoder().decode(GlobalSettings.self, from: Data(json.utf8))

        #expect(decoded.scenePresets.count == 1)
        #expect(decoded.scenePresets["good"]?.name == "Good")
        #expect(decoded.scenePresets["bad"] == nil)
    }
}

@Suite("Scene descriptor preset pointer")
struct SceneDescriptorPresetTests {
    private let descriptor = SceneDescriptor(
        workshopID: "3448877775",
        cacheRelativePath: "wpe-cache/3448877775",
        entryFile: "scene.pkg",
        capabilityTier: .imageOnly,
        propertyOverrides: ["windspeed": .number(0.9)]
    )

    @Test("Preset pointer survives an overrides edit and a descriptor round-trip")
    func presetIDSurvivesOverrideEditsAndCoding() throws {
        let edited = descriptor
            .withPresetLayer(id: "calm", snapshot: ["windspeed": .number(0.1)])
            .withPropertyOverrides(["windspeed": .number(0.5)])

        #expect(edited.presetID == "calm")

        let decoded = try JSONDecoder().decode(
            SceneDescriptor.self,
            from: JSONEncoder().encode(edited)
        )
        #expect(decoded.presetID == "calm")
        #expect(decoded.propertyOverrides == ["windspeed": .number(0.5)])
    }
}

@Suite("Scene preset identity guards")
struct ScenePresetIdentityTests {
    private let descriptor = SceneDescriptor(
        workshopID: "3448877775",
        cacheRelativePath: "wpe-cache/3448877775",
        entryFile: "scene.pkg",
        capabilityTier: .imageOnly,
        propertyOverrides: ["windspeed": .number(0.9)],
        presetID: "calm"
    )

    private let calm = ScenePreset.local(
        name: "Calm", baseWorkshopID: "3448877775",
        values: ["windspeed": .number(0.1), "rain": .bool(false)], id: "calm"
    )

    @Test("A preset id reused by another wallpaper's preset is refused")
    func wrongBaseWorkshopIDIsRefused() {
        let impostor = ScenePreset.local(
            name: "Other scene", baseWorkshopID: "9999999999",
            values: ["unrelated": .bool(true)], id: "calm"
        )
        #expect(descriptor.resolvedPreset(in: ["calm": impostor]) == nil)
        #expect(descriptor.refreshingPresetSnapshot(in: ["calm": impostor])
            .layeredPropertyValues()["unrelated"] == nil)
    }

    @Test("A preset belonging to a different wallpaper cannot be applied")
    func applyingForeignPresetIsRefused() {
        let foreign = ScenePreset.local(
            name: "Foreign", baseWorkshopID: "1111111111", values: [:], id: "foreign"
        )
        #expect(descriptor.applyingPreset(foreign).presetID == "calm")
    }
}

@Suite("Scene preset clearing")
struct ScenePresetClearingTests {
    private func configuration() -> ScreenConfiguration {
        let styled = SceneDescriptor(
            workshopID: "3448877775",
            cacheRelativePath: "wpe-cache/3448877775",
            entryFile: "scene.pkg",
            capabilityTier: .imageOnly,
            propertyOverrides: ["windspeed": .number(0.9)],
            presetID: "calm"
        )
        var config = ScreenConfiguration(screenID: 1, wallpaper: .scene(styled))
        config.setSceneWallpaper(styled, origin: nil)
        return config
    }

    private var bare: SceneDescriptor {
        SceneDescriptor(
            workshopID: "3448877775",
            cacheRelativePath: "wpe-cache/3448877775",
            entryFile: "scene.pkg",
            capabilityTier: .imageOnly
        )
    }

    @Test("Control: a plain re-pick still restores the last look")
    func repickRestoresBothLayers() {
        var config = configuration()
        config.setSceneWallpaper(bare, origin: nil)

        guard case .scene(let descriptor) = config.activeWallpaper else {
            Issue.record("expected a scene wallpaper")
            return
        }
        #expect(descriptor.presetID == "calm")
        #expect(descriptor.propertyOverrides == ["windspeed": .number(0.9)])
    }
}


@Suite("Scene preset snapshot travels with the descriptor")
struct ScenePresetSnapshotTests {
    private let calm = ScenePreset.local(
        name: "Calm", baseWorkshopID: "3448877775",
        values: ["windspeed": .number(0.1), "rain": .bool(false)], id: "calm"
    )

    private var descriptor: SceneDescriptor {
        SceneDescriptor(
            workshopID: "3448877775",
            cacheRelativePath: "wpe-cache/3448877775",
            entryFile: "scene.pkg",
            capabilityTier: .imageOnly
        )
    }

    @Test("Refreshing drops the layer when the preset is gone")
    func refreshDropsDeletedPreset() {
        let orphan = descriptor.applyingPreset(calm).refreshingPresetSnapshot(in: [:])
        #expect(orphan.presetID == nil)
        #expect(orphan.presetSnapshot.isEmpty)
    }
}

@Suite("Legacy weather migration")
struct WeatherOverlayMigrationTests {
    private func legacy(screenID: UInt32, fingerprint: String?) -> ScreenConfiguration {
        var configuration = ScreenConfiguration(screenID: screenID, wallpaper: .video(bookmarkData: Data([1])))
        configuration.displayFingerprint = fingerprint
        configuration.particleEffect = .rain
        configuration.effectConfig.weatherReactive = true
        configuration.effectConfig.particleDensity = 1.8
        configuration.effectConfig.weatherWind = true
        configuration.effectConfig.weatherIntensity = false
        configuration.effectConfig.warmth = 5000
        return configuration
    }

    @Test("An existing layer wins, a display without a fingerprint waits, and a second pass changes nothing")
    func idempotentAndNonDestructive() throws {
        let kept = WeatherOverlayConfiguration(particleEffect: .sakura)
        let configurations = [
            legacy(screenID: 1, fingerprint: "fp"),
            legacy(screenID: 2, fingerprint: nil),
            legacy(screenID: 3, fingerprint: "fp-3"),
        ]
        let migrated = try #require(WeatherOverlayConfiguration.migratingLegacy(
            configurations: configurations, into: ["fp": kept]
        ))
        #expect(migrated["fp"] == kept)
        #expect(migrated["fp-3"]?.particleEffect == .rain)
        #expect(migrated.count == 2)
        #expect(WeatherOverlayConfiguration.migratingLegacy(configurations: configurations, into: migrated) == nil)
        #expect(WeatherOverlayConfiguration.migratingLegacy(
            configurations: [legacy(screenID: 1, fingerprint: "fp")], into: ["fp": kept]
        ) == nil)
    }
}
