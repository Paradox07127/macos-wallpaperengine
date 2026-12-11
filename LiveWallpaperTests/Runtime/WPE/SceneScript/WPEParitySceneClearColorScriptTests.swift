#if !LITE_BUILD && DEBUG
import Foundation
@testable import LiveWallpaper
import LiveWallpaperProWPE
import Metal
import XCTest

final class WPEParitySceneClearColorScriptTests: XCTestCase {
    func testScriptClearColorWriteChangesTheSceneClear() async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "parity-clearcolor-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let script = "let n = 0;\nexport function update(v) { if (++n === 2) thisScene.clearcolor = new Vec3(1, 0, 0); return v; }"
        let json: [String: Any] = [
            "camera": ["center": "0 0 -1", "eye": "0 0 0", "up": "0 1 0"],
            "general": ["orthogonalprojection": ["width": 4, "height": 2], "clearcolor": "0 0 1"],
            "objects": [["id": 1, "name": "holder", "origin": "0 0 0", "visible": ["value": true, "script": script]]],
        ]
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../Packages/LiveWallpaperProWPE/Tests/Fixtures/ParityScript/baseclasses.js")
            .standardizedFileURL
        let baseClasses = try Data(contentsOf: fixture)
        let assets = WPEParityProgramAssets(sources: [.engine(.lookup(fixture.deletingLastPathComponent()) { path in
            path == "scripts/jsclasses/baseclasses.js" ? baseClasses : nil
        })])
        let document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: json), userValues: [:])
        let plan = try WPEParityFramePlan(document: document, assets: assets, settings: .init(bloom: false), width: 4, height: 2)
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let compiler = try WPEParityHelperShaderCompiler.local(workDirectory: scratch.appending(path: "shaderc"))
        let store = WPEParityShaderStore(compiler: compiler, diskCache: .init(cachesURL: scratch.appending(path: "cache")))
        let renderer = try await WPEParityFrameRenderer(plan: plan, device: device, queue: queue,
                                                        shaders: .init(store: store, compilerIdentity: compiler.compilerIdentity,
                                                                       bindingABIVersion: 1))
        let sceneScript = try WPEParitySceneScript(document: document, state: renderer.instance.state, assets: assets,
                                                   canvasSize: renderer.pathCamera.size, screenResolution: SIMD2(4, 2),
                                                   host: .init())
        try renderer.attachScript(sceneScript)
        var firstPixels: [[UInt8]] = []
        for _ in 0 ..< 2 {
            guard case let .committed(buffer) = try renderer.encodeFrame(elapsed: 1.0 / 60) else {
                return XCTFail("frame skipped")
            }
            await buffer.completed()
            XCTAssertNil(buffer.error)
            try firstPixels.append(Array(pixels(renderer.backbuffer, queue: queue).prefix(4)))
        }
        XCTAssertEqual(sceneScript.engine.exceptionCount, 0, sceneScript.engine.exceptions.joined(separator: "\n"))
        XCTAssertEqual(firstPixels, [[0, 0, 255, 255], [255, 0, 0, 255]])
    }

    func testUnclearedSceneWithNothingVisibleStartsFromOpaqueBlack() async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "parity-noclear-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let json: [String: Any] = [
            "camera": ["center": "0 0 -1", "eye": "0 0 0", "up": "0 1 0"],
            "general": ["orthogonalprojection": ["width": 4, "height": 2], "clearenabled": false],
            "objects": [["id": 1, "name": "holder", "origin": "0 0 0", "solid": true]],
        ]
        let document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: json), userValues: [:])
        let assets = WPEParityProgramAssets(sources: [.engine(.lookup(scratch) { _ in nil })])
        let plan = try WPEParityFramePlan(document: document, assets: assets, settings: .init(bloom: false), width: 4, height: 2)
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let compiler = try WPEParityHelperShaderCompiler.local(workDirectory: scratch.appending(path: "shaderc"))
        let store = WPEParityShaderStore(compiler: compiler, diskCache: .init(cachesURL: scratch.appending(path: "cache")))
        let renderer = try await WPEParityFrameRenderer(plan: plan, device: device, queue: queue,
                                                        shaders: .init(store: store, compilerIdentity: compiler.compilerIdentity,
                                                                       bindingABIVersion: 1))
        guard case let .committed(buffer) = try renderer.encodeFrame(elapsed: 1.0 / 60) else {
            return XCTFail("frame skipped")
        }
        await buffer.completed()
        XCTAssertNil(buffer.error)
        XCTAssertEqual([renderer.backbuffer.width, renderer.backbuffer.height], [4, 2])
        XCTAssertEqual(try pixels(renderer.backbuffer, queue: queue), Array(repeating: [0, 0, 0, 255], count: 4).flatMap(\.self))
    }

    private func pixels(_ texture: MTLTexture, queue: MTLCommandQueue) throws -> [UInt8] {
        let output = try XCTUnwrap(queue.device.makeBuffer(length: 512, options: .storageModeShared))
        let buffer = try XCTUnwrap(queue.makeCommandBuffer())
        let blit = try XCTUnwrap(buffer.makeBlitCommandEncoder())
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: 4, height: 2, depth: 1), to: output, destinationOffset: 0,
                  destinationBytesPerRow: 256, destinationBytesPerImage: 512)
        blit.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        XCTAssertNil(buffer.error)
        return Array(UnsafeRawBufferPointer(start: output.contents(), count: 16))
    }
}

#endif
