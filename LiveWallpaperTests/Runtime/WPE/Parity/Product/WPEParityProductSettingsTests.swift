#if !LITE_BUILD && DEBUG
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Metal
import XCTest

final class WPEParityProductSettingsTests: XCTestCase {
    func testResolverDownshiftsAndNeverUpsamplesOrEnablesInvalidInput() {
        XCTAssertEqual(WPEParityProductSettings.resolveMSAASampleCount(requested: 8, supports: { $0 == 4 }), 4)
        XCTAssertEqual(WPEParityProductSettings.resolveMSAASampleCount(requested: 2, supports: { $0 == 4 }), 1)
        XCTAssertEqual(WPEParityProductSettings.resolveMSAASampleCount(requested: 8, supports: { _ in false }), 1)
        XCTAssertEqual(WPEParityProductSettings.resolveMSAASampleCount(requested: 3, supports: { _ in true }), 1)
        XCTAssertEqual(WPEParityProductSettings.resolveMSAASampleCount(requested: 1, supports: { _ in true }), 1)
    }

    func testFactoryCombinesMacDefaultAuthorHDRAndRawPresetWithDeviceLimit() throws {
        let suite = try TestScratch.defaultsSuite(prefix: "WPEParityProductSettingsTests")
        defer { suite.discard() }
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let descriptor = descriptor(preset: [
            "wec_e": .bool(true), "wec_brs": .number(25),
            "wcc_v": .string("Looks/Warm"), "wcc_amt": .number(25),
        ])
        let initial = try WPEParityProductSettings.make(descriptor: descriptor, defaults: suite.defaults)
        XCTAssertEqual(initial.msaaSampleCount, 1, "Off is the Mac resource default")
        XCTAssertTrue(initial.hdrPostProcessing)
        XCTAssertTrue(initial.bloom)
        XCTAssertEqual(initial.colorCorrection.params[0], 0.25, accuracy: 1e-6)
        XCTAssertEqual(initial.colorCorrection.lut, "Looks/Warm")
        XCTAssertEqual(initial.colorCorrection.lutAmount, 0.25)

        suite.defaults.set(NSNumber(value: 8.0), forKey: WPEParityProductSettings.msaaSampleCountDefaultsKey)
        let resolved = try WPEParityProductSettings.make(descriptor: descriptor,
                                                         defaults: suite.defaults, bloomEnabled: false)
        XCTAssertFalse(resolved.bloom)
        XCTAssertTrue(resolved.hdrPostProcessing)
        XCTAssertEqual(resolved.colorCorrection, initial.colorCorrection)
        XCTAssertTrue([1, 2, 4, 8].contains(resolved.msaaSampleCount))
        XCTAssertTrue(device.supportsTextureSampleCount(resolved.msaaSampleCount))
        XCTAssertFalse([2, 4, 8].contains { $0 > resolved.msaaSampleCount && device.supportsTextureSampleCount($0) },
                       "the highest supported count at or below the request must be selected")
    }

    func testMalformedMacPreferenceFallsBackWithoutCoercion() throws {
        let suite = try TestScratch.defaultsSuite(prefix: "WPEParityProductSettingsTests")
        defer { suite.discard() }
        suite.defaults.set(4.5, forKey: WPEParityProductSettings.msaaSampleCountDefaultsKey)
        XCTAssertEqual(try WPEParityProductSettings.make(descriptor: descriptor(),
                                                         defaults: suite.defaults).msaaSampleCount, 1)
        suite.defaults.set("4", forKey: WPEParityProductSettings.msaaSampleCountDefaultsKey)
        XCTAssertEqual(try WPEParityProductSettings.make(descriptor: descriptor(),
                                                         defaults: suite.defaults).msaaSampleCount, 1)
    }

    func testFactoryCarriesTheOffscreenScaleTierPreference() throws {
        let suite = try TestScratch.defaultsSuite(prefix: "WPEParityProductSettingsTests")
        defer { suite.discard() }
        XCTAssertEqual(try WPEParityProductSettings.make(descriptor: descriptor(),
                                                         defaults: suite.defaults).offscreenScaleTier, 0)
        suite.defaults.set(2, forKey: WPEParityResourceSaverFlags.offscreenScaleTierDefaultsKey)
        XCTAssertEqual(try WPEParityProductSettings.make(descriptor: descriptor(),
                                                         defaults: suite.defaults).offscreenScaleTier, 2)
    }

    func testFactoryCarriesTheRenderTargetAliasingPreference() throws {
        let suite = try TestScratch.defaultsSuite(prefix: "WPEParityProductSettingsTests")
        defer { suite.discard() }
        XCTAssertFalse(try WPEParityProductSettings.make(descriptor: descriptor(),
                                                         defaults: suite.defaults).renderTargetAliasing)
        suite.defaults.set(true, forKey: WPEParityResourceSaverFlags.renderTargetAliasingDefaultsKey)
        XCTAssertTrue(try WPEParityProductSettings.make(descriptor: descriptor(),
                                                        defaults: suite.defaults).renderTargetAliasing)
    }

    func testSceneQualityDefaultsMatchWindowsWhenUnset() throws {
        let suite = try TestScratch.defaultsSuite(prefix: "WPEParityProductSettingsTests")
        defer { suite.discard() }
        let settings = try WPEParityProductSettings.make(descriptor: descriptor(), defaults: suite.defaults)
        XCTAssertEqual(settings.shadowQuality, 2)
        XCTAssertEqual(settings.volumetricsQuality, 2)
        XCTAssertEqual(settings.ssaoQuality, 0)
        XCTAssertFalse(settings.pcss)
    }

    func testSceneQualityPreferencesAreCarriedIntoProgramSettings() throws {
        let suite = try TestScratch.defaultsSuite(prefix: "WPEParityProductSettingsTests")
        defer { suite.discard() }
        suite.defaults.set(4, forKey: WPEParityProductSettings.shadowQualityDefaultsKey)
        suite.defaults.set(1, forKey: WPEParityProductSettings.volumetricsQualityDefaultsKey)
        suite.defaults.set(3, forKey: WPEParityProductSettings.ssaoQualityDefaultsKey)
        suite.defaults.set(true, forKey: WPEParityProductSettings.pcssDefaultsKey)
        let settings = try WPEParityProductSettings.make(descriptor: descriptor(), defaults: suite.defaults)
        XCTAssertEqual(settings.shadowQuality, 4)
        XCTAssertEqual(settings.volumetricsQuality, 1)
        XCTAssertEqual(settings.ssaoQuality, 3)
        XCTAssertTrue(settings.pcss)
    }

    func testInvalidSceneQualityPreferencesFallBackToDefaults() throws {
        let suite = try TestScratch.defaultsSuite(prefix: "WPEParityProductSettingsTests")
        defer { suite.discard() }
        suite.defaults.set(5, forKey: WPEParityProductSettings.shadowQualityDefaultsKey)
        suite.defaults.set("3", forKey: WPEParityProductSettings.volumetricsQualityDefaultsKey)
        suite.defaults.set(1, forKey: WPEParityProductSettings.ssaoQualityDefaultsKey)
        suite.defaults.set(1, forKey: WPEParityProductSettings.pcssDefaultsKey)
        let settings = try WPEParityProductSettings.make(descriptor: descriptor(), defaults: suite.defaults)
        XCTAssertEqual(settings.shadowQuality, 2)
        XCTAssertEqual(settings.volumetricsQuality, 2)
        XCTAssertEqual(settings.ssaoQuality, 0, "SSAO has no low level")
        XCTAssertFalse(settings.pcss)

        suite.defaults.set(true, forKey: WPEParityProductSettings.shadowQualityDefaultsKey)
        suite.defaults.set(2.5, forKey: WPEParityProductSettings.volumetricsQualityDefaultsKey)
        let coerced = try WPEParityProductSettings.make(descriptor: descriptor(), defaults: suite.defaults)
        XCTAssertEqual(coerced.shadowQuality, 2)
        XCTAssertEqual(coerced.volumetricsQuality, 2)
    }

    func testPCSSHasNoEffectBelowHighShadows() throws {
        let suite = try TestScratch.defaultsSuite(prefix: "WPEParityProductSettingsTests")
        defer { suite.discard() }
        suite.defaults.set(true, forKey: WPEParityProductSettings.pcssDefaultsKey)
        suite.defaults.set(2, forKey: WPEParityProductSettings.shadowQualityDefaultsKey)
        XCTAssertFalse(try WPEParityProductSettings.make(descriptor: descriptor(), defaults: suite.defaults).pcss)
        suite.defaults.set(3, forKey: WPEParityProductSettings.shadowQualityDefaultsKey)
        XCTAssertTrue(try WPEParityProductSettings.make(descriptor: descriptor(), defaults: suite.defaults).pcss)
    }

    func testQualityPresetsExpandToTheWindowsLevels() {
        typealias Quality = WPEParityProductSettings.SceneQuality
        XCTAssertEqual(WPEParityProductSettings.QualityPreset.low.quality,
                       Quality(shadows: 1, volumetrics: 1, ssao: 0, pcss: false))
        XCTAssertEqual(WPEParityProductSettings.QualityPreset.medium.quality,
                       Quality(shadows: 2, volumetrics: 2, ssao: 0, pcss: false))
        XCTAssertEqual(WPEParityProductSettings.QualityPreset.high.quality,
                       Quality(shadows: 3, volumetrics: 3, ssao: 3, pcss: false))
        XCTAssertEqual(WPEParityProductSettings.QualityPreset.ultra.quality,
                       Quality(shadows: 4, volumetrics: 4, ssao: 4, pcss: true))
    }

    func testPresetMatchIgnoresPCSSThatLowShadowsDisable() {
        typealias Quality = WPEParityProductSettings.SceneQuality
        XCTAssertEqual(Quality(shadows: 2, volumetrics: 2, ssao: 0, pcss: true).preset, .medium)
        XCTAssertEqual(Quality(shadows: 4, volumetrics: 4, ssao: 4, pcss: true).preset, .ultra)
        XCTAssertNil(Quality(shadows: 3, volumetrics: 3, ssao: 3, pcss: true).preset)
        XCTAssertNil(Quality(shadows: 4, volumetrics: 2, ssao: 0, pcss: false).preset)
    }

    func testFactoryPropagatesTypedPresetFailureEvenWithBloomDisabled() throws {
        let suite = try TestScratch.defaultsSuite(prefix: "WPEParityProductSettingsTests")
        defer { suite.discard() }
        XCTAssertThrowsError(try WPEParityProductSettings.make(
            descriptor: descriptor(preset: ["wec_brs": .string("25")]),
            defaults: suite.defaults, bloomEnabled: false
        )) { error in
            XCTAssertEqual(error as? WPEParityColorCorrectionPresetError, .unsupportedType(field: "wec_brs"))
        }
    }

    private func descriptor(preset: [String: WallpaperEngineProjectPropertyValue] = [:]) -> SceneDescriptor {
        SceneDescriptor(workshopID: "product-settings", cacheRelativePath: "wpe-cache/product-settings",
                        entryFile: "scene.json", capabilityTier: .imageOnly, presetID: "preset",
                        presetSnapshot: preset)
    }
}
#endif
