#if !LITE_BUILD && DEBUG
import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperProWPE
import Metal
import QuartzCore
import XCTest

extension WPEParitySceneDriverTests {
    /// 1401e6980.c:40: a solid layer without authored "alpha" draws its effect output at alpha 1, covering the clear.
    func testUnauthoredSolidLayerWithEffectDrawsOpaque() async throws {
        let (_, original) = try sceneInputs()
        let root = try XCTUnwrap(original.roots.last)
        let assets = WPEParityProgramAssets(sources: original.sources + [.directory(root.appending(path: "effects/tint"))])
        // Default BLENDMODE 30: mix(c, max(c) · color, alpha), so white at 0.5 lifts each zero channel to 0.5.
        let tint: [String: Any] = ["id": 11, "file": "effects/tint/effect.json", "visible": true,
                                   "passes": [["constantshadervalues": ["color": "1 1 1", "alpha": 0.5]]]]
        let objects: [[String: Any]] = [
            ["id": 1, "image": "models/util/solidlayer.json", "size": "8 8", "origin": "8 8 0", "color": "1 0 0",
             "effects": [tint]],
        ]
        let document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: [
            "camera": ["center": "0 0 -1", "eye": "0 0 0", "up": "0 1 0"],
            "general": ["orthogonalprojection": ["width": 16, "height": 16], "clearenabled": true,
                        "clearcolor": "0 0 0", "bloom": false, "camerashake": false, "cameraparallax": false],
            "objects": objects,
        ]), userValues: [:])
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let driver = try WPEParitySceneDriver(device: device)
        defer { driver.cleanup() }
        try await driver.load(document: document, assets: assets, settings: .init(bloom: false),
                              drawableSize: CGSize(width: 16, height: 16), pixelFormat: .rgba8Unorm,
                              compiler: makeCompiler(), diskCache: WPEParityShaderDiskCache(cachesURL: scratch))
        let renderer = try XCTUnwrap(driver.renderer)
        let layer = RecordingLayer()
        layer.device = device
        layer.pixelFormat = .rgba8Unorm
        layer.drawableSize = CGSize(width: 16, height: 16)
        layer.framebufferOnly = false
        try await present(driver, layer: layer, label: "solid layer tint")
        XCTAssertEqual(driver.shaderErrorSummary.count, 0)
        XCTAssertEqual(renderer.skipped, [:])
        let pixels = try readBack(renderer.backbuffer, device: device)
        let offset = (8 * 16 + 8) * 4
        let rgb = [255, 128, 128]
        XCTAssertLessThanOrEqual((0 ..< 3).map { abs(Int(pixels[offset + $0]) - rgb[$0]) }.max() ?? .max, 1,
                                 "\(Array(pixels[offset ..< offset + 4]))")
    }
}
#endif
