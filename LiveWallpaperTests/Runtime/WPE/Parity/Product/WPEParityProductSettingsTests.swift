#if !LITE_BUILD && DEBUG
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Metal
import XCTest

final class WPEParityProductSettingsTests: XCTestCase {
    func testFactoryCombinesMacDefaultAuthorHDRAndRawPresetWithDeviceLimit() throws {
        let suite = try TestScratch.defaultsSuite(prefix: "WPEParityProductSettingsTests")
        defer { suite.discard() }
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let descriptor = descriptor(preset: [
            "wec_e": .bool(true), "wec_brs": .number(25),
            "wcc_v": .string("Looks/Warm"), "wcc_amt": .number(25),
        ])
        let initial = try WPEParityProductSettings.make(descriptor: descriptor, device: device, defaults: suite.defaults)
        XCTAssertEqual(initial.msaaSampleCount, 1, "Off is the Mac resource default")
        XCTAssertTrue(initial.hdrPostProcessing)
        XCTAssertTrue(initial.bloom)
        XCTAssertEqual(initial.colorCorrection.params[0], 0.25, accuracy: 1e-6)
        XCTAssertEqual(initial.colorCorrection.lut, "Looks/Warm")
        XCTAssertEqual(initial.colorCorrection.lutAmount, 0.25)

        suite.defaults.set(8, forKey: "loomscreen.wallpapers.parityMSAASampleCount.v1")
        let resolved = try WPEParityProductSettings.make(descriptor: descriptor, device: device,
                                                         defaults: suite.defaults, bloomEnabled: false)
        XCTAssertFalse(resolved.bloom)
        XCTAssertTrue(resolved.hdrPostProcessing)
        XCTAssertEqual(resolved.colorCorrection, initial.colorCorrection)
        XCTAssertEqual(resolved.msaaSampleCount, 1, "a sample count saved by the removed picker is ignored")
    }

    func testFactoryCarriesTheOffscreenScaleTierPreference() throws {
        let suite = try TestScratch.defaultsSuite(prefix: "WPEParityProductSettingsTests")
        defer { suite.discard() }
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        XCTAssertEqual(try WPEParityProductSettings.make(descriptor: descriptor(), device: device,
                                                         defaults: suite.defaults).offscreenScaleTier, 0)
        suite.defaults.set(2, forKey: WPEParityResourceSaverFlags.offscreenScaleTierDefaultsKey)
        XCTAssertEqual(try WPEParityProductSettings.make(descriptor: descriptor(), device: device,
                                                         defaults: suite.defaults).offscreenScaleTier, 2)
    }

    func testFactoryCarriesTheRenderTargetAliasingPreference() throws {
        let suite = try TestScratch.defaultsSuite(prefix: "WPEParityProductSettingsTests")
        defer { suite.discard() }
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        XCTAssertFalse(try WPEParityProductSettings.make(descriptor: descriptor(), device: device,
                                                         defaults: suite.defaults).renderTargetAliasing)
        suite.defaults.set(true, forKey: WPEParityResourceSaverFlags.renderTargetAliasingDefaultsKey)
        XCTAssertTrue(try WPEParityProductSettings.make(descriptor: descriptor(), device: device,
                                                        defaults: suite.defaults).renderTargetAliasing)
    }

    func testFactoryPropagatesTypedPresetFailureEvenWithBloomDisabled() throws {
        let suite = try TestScratch.defaultsSuite(prefix: "WPEParityProductSettingsTests")
        defer { suite.discard() }
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        XCTAssertThrowsError(try WPEParityProductSettings.make(
            descriptor: descriptor(preset: ["wec_brs": .string("25")]), device: device,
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
