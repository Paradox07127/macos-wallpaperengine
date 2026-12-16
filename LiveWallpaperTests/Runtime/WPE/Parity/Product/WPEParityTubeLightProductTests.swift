#if !LITE_BUILD && DEBUG
import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import LiveWallpaperProWPE
import Metal
import QuartzCore
import XCTest

extension WPEParitySceneDriverTests {
    /// The shipped genericimage3 fragment consumes both native tube endpoints through PointSegmentDelta.
    @objc func testTubeControlPointChangesOriginalLightingAndSurvivesResize() async throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice(), "required product GPU")
        let (assets, compiler) = try tubeLightInputs()
        let scene: [String: Any] = [
            "camera": ["eye": "0 0 0", "center": "0 0 -1", "up": "0 1 0"],
            "general": ["orthogonalprojection": ["width": 32, "height": 32], "lightconfig": ["tube": 1],
                        "ambientcolor": "0 0 0", "skylightcolor": "0 0 0", "clearenabled": true,
                        "clearcolor": "0 0 0", "camerashake": false, "cameraparallax": false],
            "objects": [
                ["id": 1, "image": "models/tube-test.json", "size": "32 32", "origin": "16 16 0"],
                // Native parent probe 9000810 uses an identity rendered image host at the canvas corner.
                ["id": 2, "name": "light parent", "image": "models/tube-test.json", "size": "2 2",
                 "origin": "0 0 0", "alpha": 1, "brightness": 1],
                ["id": 3, "light": "ltube", "parent": 2, "origin": "-64 16 16", "color": "1 0 0",
                 "intensity": 1, "radius": 16, "controlpoint": ["value": "0 0 0", "script": """
                 let frame = 0;
                 export function update(value) {
                   frame += 1;
                   if (frame === 2) return new Vec3(80, 0, 0);
                   if (frame === 3) thisScene.getLayer('light parent').visible = false;
                   if (frame === 4) thisScene.getLayer('light parent').visible = true;
                   return value;
                 }
                 """]],
            ],
        ]
        let document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: scene),
                                                        userValues: [:])
        let defaults = UserDefaults.appScoped()
        _ = try XCTUnwrap(defaults !== UserDefaults.standard ? true : nil, "required isolated product defaults")
        let key = WPEMetalFXSpatialUpscaler.renderScaleDefaultsKey
        let saved = defaults.object(forKey: key)
        defaults.set(1.0, forKey: key)
        defer {
            if let saved {
                defaults.set(saved, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        let driver = try WPEParitySceneDriver(device: device)
        defer { driver.cleanup() }
        try await driver.load(document: document, assets: assets, settings: .init(bloom: false),
                              drawableSize: CGSize(width: 32, height: 32), pixelFormat: .rgba8Unorm,
                              compiler: compiler, diskCache: WPEParityShaderDiskCache(cachesURL: scratch))
        XCTAssertTrue(driver.didLoad)
        XCTAssertNil(driver.loadDiagnostics)
        XCTAssertEqual(driver.shaderErrorSummary.count, 0, "\(driver.shaderErrorSummary.entries)")
        let layer = RecordingLayer()
        layer.device = device
        layer.pixelFormat = .rgba8Unorm
        layer.colorspace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        layer.framebufferOnly = false
        layer.drawableSize = CGSize(width: 32, height: 32)
        var red: [Int] = []
        weak var retiredRenderer: WPEParityFrameRenderer?
        for frame in 1 ... 4 {
            if frame == 4 {
                retiredRenderer = driver.renderer
                driver.updateSurfaceGeometry(drawableSize: CGSize(width: 64, height: 64))
                let replanned = await driver.replan()
                XCTAssertTrue(replanned)
                layer.drawableSize = CGSize(width: 64, height: 64)
                XCTAssertNil(retiredRenderer, "resize must release the old renderer rather than keeping its light owner")
            }
            try await present(driver, layer: layer, label: "tube original lighting frame \(frame)")
            let renderer = try XCTUnwrap(driver.renderer)
            let script = try XCTUnwrap(renderer.instance.script)
            XCTAssertEqual(script.engine.exceptionCount, 0, script.engine.exceptions.joined(separator: "\n"))
            XCTAssertTrue(renderer.skipped.isEmpty, "\(renderer.skipped)")
            XCTAssertTrue(renderer.fallbackTextures.isEmpty, "\(renderer.fallbackTextures)")
            XCTAssertTrue(driver.hasPresentedFrame)
            XCTAssertFalse(try XCTUnwrap(driver.executor.lastPresentPass).usedMetalFX)
            let sceneFrame = try XCTUnwrap(renderer.frames.first)
            let operation = try XCTUnwrap(sceneFrame.draws.first { entry in
                guard case let .scene(draw) = entry.value else { return false }
                return draw.objectID == "1" && draw.shader == "genericimage3"
            })
            let draw = try XCTUnwrap(renderer.lastFrameDraws.first { $0.operation == operation.key }?.draw)
            XCTAssertGreaterThan(draw.indexCount + draw.vertexCount, 0)
            _ = try XCTUnwrap(draw.textures["g_Texture0"], "actual original white TEX must bind")
            let constants = try XCTUnwrap(draw.values(for: .fragment))
            if frame == 1 || frame == 3 {
                XCTAssertNil(constants["g_LCluster_Color"], "frame \(frame): an offscreen or hidden tube is not listed")
                XCTAssertNil(constants["g_LCluster_Origin"])
                XCTAssertNil(constants["g_LCluster_Direction"])
                XCTAssertEqual(try tubeLightVectors(.array([XCTUnwrap(constants["g_LCluster_Counts"])])), [[0, 0, 0, 0]])
            } else {
                XCTAssertEqual(try tubeLightVectors(constants["g_LCluster_Color"]), [[1, 0, 0, 2]])
                XCTAssertEqual(try tubeLightVectors(constants["g_LCluster_Origin"]), [[-64, 16, 16, 16]])
                let endpoint = try XCTUnwrap(draw.pipeline.fragment.reflection.cbuffers.flatMap(\.variables)
                    .first { $0.name == "g_LCluster_Direction" })
                XCTAssertEqual(endpoint.class, .vector)
                XCTAssertEqual(endpoint.baseType, .float)
                XCTAssertEqual(endpoint.columns, 4)
                XCTAssertEqual(endpoint.elements, 256)
                XCTAssertTrue(endpoint.used)
                XCTAssertEqual(try tubeLightVectors(constants["g_LCluster_Direction"]), [[16, 16, 16, 0]])
                XCTAssertEqual(try tubeLightVectors(.array([XCTUnwrap(constants["g_LCluster_Counts"])])), [[0, 1, 0, 0]])
            }
            let texture = try XCTUnwrap(layer.lastTexture)
            let size = frame == 4 ? 64 : 32
            XCTAssertEqual([texture.width, texture.height], [size, size])
            let pixels = try readBack(texture, device: device)
            let offset = ((size / 2) * size + size / 2) * 4
            red.append(Int(pixels[offset]))
            XCTAssertLessThanOrEqual(pixels[offset + 1], 1)
            XCTAssertLessThanOrEqual(pixels[offset + 2], 1)
            XCTAssertEqual(pixels[offset + 3], 255)
            if frame == 3 {
                XCTAssertLessThanOrEqual(pixels[offset], 1, "hidden light must not leave stale packed values")
            }
            if frame == 4 {
                XCTAssertGreaterThan(pixels[offset], 16, "restored CP must reach the resized original draw")
            }
        }
        XCTAssertGreaterThan(red[1] - red[0], 16, "moving only B near the surface must brighten the actual original fragment")
    }

    private func tubeLightVectors(_ value: WPECBufferValue?) throws -> [[Float]] {
        let array: [WPECBufferValue]? = if case let .array(values)? = value {
            values
        } else {
            nil
        }
        return try XCTUnwrap(array, "required original tube array").map { entry in
            let vector: [Float]? = if case let .vector(values) = entry {
                values
            } else {
                nil
            }
            return try XCTUnwrap(vector, "required original tube vector")
        }
    }

    private func tubeLightInputs() throws -> (WPEParityProgramAssets, WPEParityHelperShaderCompiler) {
        let engine: URL
        do { engine = try WPEParityExternalFixtures.directory("WPE_ASSETS_DIR") } catch {
            throw TestScratch.requiredInputError(error, failure: NSError(
                domain: "WPEParityTubeLightProductTests.RequiredInputs", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "required Wallpaper Engine 2.9 asset sources: \(error)"]
            ))
        }
        let contents = Bundle.main.bundleURL.appending(path: "Contents")
        let compiler = try WPEParityHelperShaderCompiler(helper: contents.appending(path: "MacOS/wpe-shaderc"),
                                                         dxcompiler: contents.appending(path: "Frameworks/libdxcompiler.dylib"),
                                                         metalIRConverter: contents.appending(path: "Frameworks/libmetalirconverter.dylib"),
                                                         workDirectory: scratch.appending(path: "tube-shaderc"))
        let files: [String: Any] = [
            "models/tube-test.json": ["material": "materials/tube-test.json"],
            "materials/tube-test.json": ["passes": [["shader": "genericimage3", "blending": "normal",
                                                     "textures": ["util/white"], "combos": ["LIGHTING": 1, "REFLECTION": 0, "NORMALMAP": 0,
                                                                                            "PBRMASKS": 0],
                                                     "constants": ["roughness": 1, "metallic": 0]]]],
        ]
        let json = try files.mapValues { try JSONSerialization.data(withJSONObject: $0) }
        let assets = WPEParityProgramAssets(sources: [.lookup(scratch) { json[$0] }, .engine(.directory(engine))])
        return (assets, compiler)
    }
}
#endif
