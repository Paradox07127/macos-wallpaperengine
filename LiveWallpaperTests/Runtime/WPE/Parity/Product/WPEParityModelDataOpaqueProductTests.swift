#if !LITE_BUILD && DEBUG
import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperProWPE
import Metal
import QuartzCore
import XCTest

extension WPEParitySceneDriverTests {
    /// Uses only the pre-ModelData Driver/Renderer/State surface so the identical source can exercise 2287affc.
    /// A narrow-index truncation addresses only degenerate vertices and cannot produce the required white pixel.
    func testOpaqueRegisteredModelDataDrawsWideIndicesWithOriginalShader() async throws {
        let original: WPEParityProgramAssets
        do {
            original = try sceneInputs().1
        } catch {
            throw TestScratch.requiredInputError(error, failure: NSError(
                domain: "OpaqueModelData.RequiredOriginal", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Required original inputs unavailable: \(error)"]
            ))
        }
        let compiler: WPEParityHelperShaderCompiler
        switch WPEParityShaderToolchain.makeCompiler() {
        case let .success(value): compiler = value
        case let .failure(error): throw NSError(domain: "OpaqueModelData.RequiredBundleCompiler", code: 1,
                                                userInfo: [NSLocalizedDescriptionKey: "\(error)"])
        }
        let source = #"""
        const material = engine.registerAsset('materials/opaque-model-data.json\u0000suffix', true);
        if (material !== 'materials/opaque-model-data.json') throw Error('registered path was not canonical');
        if (engine.registerAsset('materials/opaque-model-data.json\u0000other', false) !== null)
          throw Error('canonical path duplicate changed its first declaration');
        let layer;
        export function init(value) {
          const vertices = new Float32Array(65539 * 5);
          vertices.set([-4,-4,0,.5,.5],65536*5);
          vertices.set([4,-4,0,.5,.5],65537*5);
          vertices.set([0,4,0,.5,.5],65538*5);
          const model = thisScene.createModelData({vertexBuffer:vertices,
            indexBuffer:new Uint32Array([65536,65537,65538]),
            vertexFormat:[IModelData.POSITION,IModelData.UV],material:material,
            boundingBoxMins:new Vec3(-4,-4,0),boundingBoxMaxs:new Vec3(4,4,0)});
          if (!model) throw Error('opaque ModelData creation did not publish its wrapper');
          layer = thisScene.createLayer({id:700101,name:'opaque wide model',model:model,origin:'24 16 0'});
          if (!layer || thisScene.getLayer('opaque wide model') !== layer)
            throw Error('opaque numeric layer creation did not publish the common layer');
          thisLayer.brightness = 7;
          return 0;
        }
        export function update(value) {
          if (thisScene.getLayer('opaque wide model') !== layer) throw Error('opaque layer lost before its draw');
          thisLayer.brightness = 8;
          return 0;
        }
        """#
        let material = try JSONSerialization.data(withJSONObject: ["passes": [["shader": "genericimage2",
                                                                               "textures": ["util/white"], "blending": "normal", "cullmode": "nocull",
                                                                               "depthtest": "disabled", "depthwrite": "disabled"]]], options: [.sortedKeys])
        let assets = WPEParityProgramAssets(sources: [.lookup(scratch) { path in
            path == "materials/opaque-model-data.json" ? material : nil
        }] + original.sources)
        let scene = try JSONSerialization.data(withJSONObject: [
            "camera": ["eye": "0 0 0", "center": "0 0 -1", "up": "0 1 0"],
            "general": ["orthogonalprojection": ["width": 48, "height": 32, "auto": false],
                        "clearcolor": "0 0 0", "bloom": false, "precache": ["materials/opaque-model-data.json"]],
            "objects": [["id": 1, "name": "opaque controller", "image": "models/util/solidlayer.json", "size": "1 1",
                         "brightness": 0, "alpha": ["value": 0, "script": source]]],
        ], options: [.sortedKeys])
        let document = try WPESceneDocumentParser.parse(data: scene, userValues: [:])
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let driver = try WPEParitySceneDriver(device: device)
        defer { driver.cleanup() }
        try await driver.load(document: document, assets: assets, settings: .init(bloom: false),
                              drawableSize: CGSize(width: 48, height: 32), pixelFormat: .bgra8Unorm_srgb,
                              compiler: compiler, diskCache: .init(cachesURL: scratch.appending(path: "opaque-model-cache")))
        XCTAssertTrue(driver.didLoad)
        XCTAssertNil(driver.loadDiagnostics)
        XCTAssertEqual(driver.shaderErrorSummary.count, 0, "\(driver.shaderErrorSummary.entries)")
        let renderer = try XCTUnwrap(driver.renderer)
        XCTAssertEqual(renderer.pathCamera.size, SIMD2<Float>(48, 32), "explicit camera qualifies the pixel coordinates")
        let script = try XCTUnwrap(renderer.instance.script)
        XCTAssertEqual(script.engine.exceptionCount, 0, script.engine.exceptions.joined(separator: "\n"))
        XCTAssertEqual(try XCTUnwrap(renderer.instance.state.object("1")).brightness, 7)
        let layer = RecordingLayer()
        layer.device = device
        layer.pixelFormat = .bgra8Unorm_srgb
        layer.drawableSize = CGSize(width: 48, height: 32)
        layer.framebufferOnly = false
        let submitted = try XCTUnwrap(driver.renderAndPresentFrame(layer: layer, timestamp: 100, pointer: .zero))
        await submitted.completed()
        try await settle(driver, label: "opaque registered wide-index model")
        XCTAssertNil(submitted.error)
        XCTAssertEqual(script.engine.exceptionCount, 0, script.engine.exceptions.joined(separator: "\n"))
        XCTAssertEqual(try XCTUnwrap(renderer.instance.state.object("1")).brightness, 8)
        let pixels = try readBack(renderer.backbuffer, device: device)
        for (x, expected) in [(24, 255), (8, 0), (40, 0)] {
            for lane in 0 ..< 3 {
                XCTAssertLessThanOrEqual(abs(Int(pixels[(16 * 48 + x) * 4 + lane]) - expected), 1,
                                         "original shader wide-index pixel \(x),16 lane\(lane)")
            }
        }
    }
}
#endif
