#if !LITE_BUILD && DEBUG
import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperProWPE
import Metal
import QuartzCore
import XCTest

extension WPEParitySceneDriverTests {
    /// Native1891a0 reads before tick;18aac0 consumes the new Bool/amount with the existing smoother.
    func testCameraParallaxUsesNativeReadPhasesOriginalPixelsAndLiveFrameActivity() async throws {
        let original: WPEParityProgramAssets
        do { original = try sceneInputs().1 } catch { throw TestScratch.requiredInputError(error, failure: NSError(domain: "Parallax.RequiredOriginal", code: 1)) }
        let compiler = try makeCompiler()
        var files = try [
            "models/parallax-witness.json": ["material": "materials/parallax-witness.json"] as [String: Any],
            "materials/parallax-witness.json": ["passes": [["shader": "genericimage2", "textures": ["parallax-red"],
                                                            "blending": "normal", "cullmode": "nocull"]]],
        ].mapValues { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
        files["materials/parallax-red.tex"] = cameraWitnessTexture([255, 0, 0, 255])
        let snapshot = files
        let assets = WPEParityProgramAssets(sources: [.lookup(scratch) { snapshot[$0] }] + original.sources)
        func document(enabled: Any = false, amount: Any = 0.5, delay: Any = 0, influence: Any = 1,
                      scripts: Bool = true, witness: Bool = true, visible: Bool = true) throws -> WPESceneDocument {
            var general: [String: Any] = ["orthogonalprojection": ["width": 16, "height": 16],
                                          "clearenabled": true, "clearcolor": "0 0 0", "bloom": false,
                                          "cameraparallax": enabled, "cameraparallaxamount": amount,
                                          "cameraparallaxdelay": delay, "cameraparallaxmouseinfluence": influence]
            if scripts {
                general["cameraparallax"] = ["value": enabled, "script": """
                shared.parallaxLoads = (shared.parallaxLoads || 0) + 1;
                export function update(value) {
                  if (shared.parallaxLoads !== 1) throw new Error('parallax module rerun');
                  if (!engine.userProperties.drive) return value;
                  thisScene.cameraparallaxamount = engine.userProperties.amount;
                  thisScene.cameraparallaxdelay = engine.userProperties.delay;
                  thisScene.cameraparallaxmouseinfluence = engine.userProperties.influence;
                  return engine.userProperties.enabled;
                }
                """]
                for (name, value) in [("cameraparallaxamount", amount), ("cameraparallaxdelay", delay),
                                      ("cameraparallaxmouseinfluence", influence)] {
                    general[name] = ["value": value, "script": "export function update(value) { return value; }"]
                }
            }
            let object: [String: Any] = witness
                ? ["id": 1, "image": "models/parallax-witness.json", "origin": "8 8 0", "size": "2 2",
                   "parallaxDepth": "1 0", "visible": visible]
                : ["id": 1, "camera": "activity witness", "origin": "0 0 0"]
            return try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: [
                "camera": ["center": "0 0 -1", "eye": "0 0 0", "up": "0 1 0"], "general": general, "objects": [object],
            ]), userValues: [:])
        }
        func host(drive: Bool, enabled: Bool = true, amount: Double = 0.5, delay: Double = 0,
                  influence: Double = 1) throws -> String {
            let values: [String: Any] = ["drive": ["type": "bool", "value": drive], "enabled": ["type": "bool", "value": enabled],
                                         "amount": ["type": "slider", "value": amount], "delay": ["type": "slider", "value": delay],
                                         "influence": ["type": "slider", "value": influence]]
            return try XCTUnwrap(String(data: JSONSerialization.data(withJSONObject: values), encoding: .utf8))
        }
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let driver = try WPEParitySceneDriver(device: device)
        defer { driver.cleanup() }
        let initial = try document()
        try await driver.load(document: initial, assets: assets, settings: .init(bloom: false),
                              drawableSize: CGSize(width: 16, height: 16), pixelFormat: .bgra8Unorm_srgb,
                              compiler: compiler, diskCache: .init(cachesURL: scratch.appending(path: "parallax-cache")),
                              scriptHost: .init(userPropertiesJSON: host(drive: false)))
        let renderer = try XCTUnwrap(driver.renderer)
        let layer = RecordingLayer()
        layer.device = device
        layer.pixelFormat = .bgra8Unorm_srgb
        layer.drawableSize = CGSize(width: 16, height: 16)
        layer.framebufferOnly = false
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        let unchanged = try XCTUnwrap(WPEParityUserPropertyUpdate(from: initial, to: initial))
        let backbuffer = renderer.backbuffer
        let targets = renderer.targets.mapValues(ObjectIdentifier.init)
        let pipelines = renderer.pipelineCreations
        func frame(_ index: Int, _ x: Int) async throws {
            let command = try XCTUnwrap(driver.renderAndPresentFrame(layer: layer, timestamp: 100 + Double(index) * 0.1,
                                                                     pointer: SIMD2(1, 0.5)))
            await command.completed()
            try await settle(driver, label: "parallax frame \(index)")
            XCTAssertNil(command.error)
            XCTAssertTrue(renderer.skipped.isEmpty, "\(renderer.skipped)")
            let entry = try XCTUnwrap(renderer.lastFrameDraws.first { $0.draw.values(for: .vertex)["g_ModelViewProjectionMatrix"] != nil })
            let mvp = try XCTUnwrap(renderer.uniforms(entry.operation)).matrices.modelViewProjection
            let clipX = Float(x) / 8 - 1
            XCTAssertEqual(mvp.columns.3.x, clipX, accuracy: 0.000001)
            guard case let .matrix(encoded)? = entry.draw.values(for: .vertex)["g_ModelViewProjectionMatrix"] else {
                return XCTFail("original shader must receive the actual MVP")
            }
            XCTAssertEqual(encoded.columns[0][3], clipX, accuracy: 0.000001, "native register rows are uploaded explicitly")
            let pixels = try readBack(renderer.backbuffer, device: device)
            let offset = (8 * 16 + x) * 4
            XCTAssertLessThanOrEqual(abs(Int(pixels[offset]) - 255), 1)
            XCTAssertLessThanOrEqual(pixels[offset + 1], 1)
            XCTAssertLessThanOrEqual(pixels[offset + 2], 1)
            XCTAssertTrue(renderer.backbuffer === backbuffer)
            XCTAssertEqual(renderer.targets.mapValues(ObjectIdentifier.init), targets)
            XCTAssertEqual(renderer.pipelineCreations, pipelines)
        }
        // Independent native arithmetic for rootX8, pointerX1, ortho16, depthX1. Old smoother starts0.
        let steps: [(Bool, Double, Double, Double, Int)] = [
            (true, 0.5, 0, 1, 12), // old Booloff holds0; new amount shifts4 this frame
            (true, 0.25, 3, 0, 6), // old influence1/delay0 reaches16; new amount shifts-2
            (false, 0.75, 0, 0, 8), // old delay3 holds16; new Booloff removes the push
            (true, 0.5, 0, 1, 4), // old Booloff still holds16; new Boolon shifts-4
        ]
        for (index, step) in steps.enumerated() {
            let json = try host(drive: true, enabled: step.0, amount: step.1, delay: step.2, influence: step.3)
            try renderer.applyUserProperties(unchanged, changedJSON: json, mergedJSON: json)
            try await frame(index, step.4)
        }
        let invalid = try document(enabled: 1, amount: "0.5", delay: false, influence: [1], visible: false)
        // Invalid typed scene seeds preserve live values while a real unrelated visibility write commits.
        let invalidUpdate = try XCTUnwrap(WPEParityUserPropertyUpdate(from: initial, to: invalid))
        try renderer.applyUserProperties(invalidUpdate, changedJSON: host(drive: false), mergedJSON: host(drive: false))
        XCTAssertEqual(renderer.instance.state.scriptField("cameraparallax", of: ""), .vector(SIMD4(1, 0, 0, 0)))
        XCTAssertEqual(renderer.instance.state.scriptField("cameraparallaxamount", of: ""), .vector(SIMD4(0.5, 0, 0, 0)))
        XCTAssertEqual(renderer.instance.state.scriptField("cameraparallaxdelay", of: ""), .vector(.zero))
        XCTAssertEqual(renderer.instance.state.scriptField("cameraparallaxmouseinfluence", of: ""), .vector(SIMD4(1, 0, 0, 0)))
        XCTAssertEqual(renderer.instance.state.object("1")?.visible, false)
        // Restore only the unrelated visible bit; the same invalid scene seeds still preserve live values.
        let restored = try document(enabled: 1, amount: "0.5", delay: false, influence: [1])
        try renderer.applyUserProperties(XCTUnwrap(WPEParityUserPropertyUpdate(from: invalid, to: restored)))
        try await frame(4, 4)
        let recovered = try document(enabled: false, amount: 0.25)
        try renderer.applyUserProperties(XCTUnwrap(WPEParityUserPropertyUpdate(from: restored, to: recovered)))
        try await frame(5, 8)
        XCTAssertEqual(renderer.instance.state.scriptField("cameraparallax", of: ""), .vector(.zero))
        XCTAssertEqual(renderer.instance.state.scriptField("cameraparallaxamount", of: ""), .vector(SIMD4(0.25, 0, 0, 0)))
        let coldDriver = try WPEParitySceneDriver(device: device)
        defer { coldDriver.cleanup() }
        let cold = try document(amount: false, delay: "0.1", influence: [1], scripts: false, witness: false)
        try await coldDriver.load(document: cold, assets: assets, settings: .init(bloom: false),
                                  drawableSize: CGSize(width: 16, height: 16), pixelFormat: .bgra8Unorm_srgb,
                                  compiler: compiler, diskCache: .init(cachesURL: scratch.appending(path: "parallax-cold-cache")))
        let coldRenderer = try XCTUnwrap(coldDriver.renderer)
        XCTAssertTrue(coldRenderer.isStatic)
        XCTAssertFalse(coldDriver.needsContinuousFrames)
        for (name, value): (String, Float) in [("cameraparallaxamount", 0.5), ("cameraparallaxdelay", 0.1),
                                               ("cameraparallaxmouseinfluence", 0.5)] {
            XCTAssertEqual(coldRenderer.instance.state.scriptField(name, of: ""), .vector(SIMD4(value, 0, 0, 0)))
        }
        let enabled = try document(enabled: true, scripts: false, witness: false)
        try coldRenderer.applyUserProperties(XCTUnwrap(WPEParityUserPropertyUpdate(from: cold, to: enabled)))
        XCTAssertFalse(coldRenderer.isStatic)
        XCTAssertTrue(coldDriver.needsContinuousFrames)
        let disabled = try document(scripts: false, witness: false)
        try coldRenderer.applyUserProperties(XCTUnwrap(WPEParityUserPropertyUpdate(from: enabled, to: disabled)))
        XCTAssertTrue(coldRenderer.isStatic)
        XCTAssertFalse(coldDriver.needsContinuousFrames)
        XCTAssertTrue(coldDriver.renderer === coldRenderer)
    }

    /// Actual object queue -> local transform -> selected camera -> original shader pixels, continued at resize.
    func testCameraQueueMovesOriginalDrawAndContinuesAcrossResizeAndHiddenParent() async throws {
        let original: WPEParityProgramAssets
        do {
            original = try sceneInputs().1
        } catch {
            throw TestScratch.requiredInputError(error, failure: NSError(domain: "CameraQueue.RequiredOriginal", code: 1))
        }
        let compiler: WPEParityHelperShaderCompiler
        switch WPEParityShaderToolchain.makeCompiler() {
        case let .success(value): compiler = value
        case let .failure(error): throw NSError(domain: "CameraQueue.BundleToolchain", code: 1,
                                                userInfo: [NSLocalizedDescriptionKey: "\(error)"])
        }
        func item(_ x: Float, length: Int, zoom: Float) -> [String: Any] {
            let key: (Float) -> [[String: Any]] = { [["frame": 0, "value": $0], ["frame": length, "value": $0]] }
            return ["options": ["fps": 10, "length": length, "mode": "single"],
                    "eye": ["c0": key(x), "c1": key(0), "c2": key(0)],
                    "center": ["c0": key(x), "c1": key(0), "c2": key(-5)], "zoom": key(zoom)]
        }
        let resources: [String: Any] = [
            "models/queue-witness.json": ["material": "materials/queue-witness.json"],
            "materials/queue-witness.json": ["passes": [["shader": "genericimage2", "textures": ["queue-red"],
                                                         "blending": "normal", "cullmode": "nocull"]]],
            "models/queue-parent.json": ["material": "materials/queue-parent.json"],
            "materials/queue-parent.json": ["passes": [["shader": "genericimage2", "textures": ["queue-black"],
                                                        "blending": "normal", "cullmode": "nocull"]]],
            "cameras/queue.json": ["paths": [item(0, length: 1, zoom: 1), item(4, length: 4, zoom: 2)]],
        ]
        var files = try resources.mapValues { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
        files["materials/queue-red.tex"] = cameraWitnessTexture([255, 0, 0, 255])
        files["materials/queue-black.tex"] = cameraWitnessTexture([0, 0, 0, 255])
        let snapshot = files
        let assets = WPEParityProgramAssets(sources: [.lookup(scratch) { snapshot[$0] }] + original.sources)
        let json: [String: Any] = [
            "camera": ["center": "0 0 -1", "eye": "0 0 0", "up": "0 1 0"],
            "general": ["orthogonalprojection": ["width": 16, "height": 16], "clearcolor": "0 0 0"],
            "objects": [
                ["id": 1, "image": "models/queue-witness.json", "origin": "12 8 0", "size": "2 2"],
                ["id": 3, "image": "models/queue-parent.json", "origin": "0 0 0", "size": "1 1",
                 "visible": ["value": true, "script": "let ticks = 0; export function update(value) { return ++ticks !== 4; }"]],
                ["id": 2, "camera": "queue witness", "parent": 3, "path": "cameras/queue.json", "queuemode": "sequential"],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        let document = try WPESceneDocumentParser.parse(data: data, userValues: [:])
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let driver = try WPEParitySceneDriver(device: device)
        defer { driver.cleanup() }
        try await driver.load(document: document, assets: assets, settings: .init(bloom: false, hdrPostProcessing: false),
                              drawableSize: CGSize(width: 16, height: 16), pixelFormat: .bgra8Unorm_srgb,
                              compiler: compiler, diskCache: .init(cachesURL: scratch.appending(path: "queue-cache")))
        let layer = RecordingLayer()
        layer.device = device
        layer.pixelFormat = .bgra8Unorm_srgb
        layer.drawableSize = CGSize(width: 16, height: 16)
        layer.framebufferOnly = false
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        for frame in 0 ... 6 {
            if frame == 3 {
                weak let old = driver.renderer
                driver.updateSurfaceGeometry(drawableSize: CGSize(width: 32, height: 32))
                let replanned = await driver.replan()
                XCTAssertTrue(replanned)
                layer.drawableSize = CGSize(width: 32, height: 32)
                XCTAssertNil(old)
            }
            let command = try XCTUnwrap(driver.renderAndPresentFrame(layer: layer, timestamp: 100 + Double(frame) * 0.25,
                                                                     pointer: SIMD2(0.5, 0.5)))
            await command.completed()
            try await settle(driver, label: "camera queue frame \(frame)")
            let renderer = try XCTUnwrap(driver.renderer)
            XCTAssertTrue(renderer.skipped.isEmpty, "\(renderer.skipped)")
            let active = (2 ... 3).contains(frame) || frame >= 5
            XCTAssertEqual(renderer.pathCamera.eye.x, active ? 4 : 0, accuracy: 0.000001)
            XCTAssertEqual(renderer.pathCamera.zoom, active ? 2 : 1, accuracy: 0.000001)
            XCTAssertFalse(renderer.isStatic, "the authored visibility script must remain active")
            let draw = try XCTUnwrap(renderer.lastFrameDraws.first { $0.draw.values(for: .vertex)["g_ModelViewProjectionMatrix"] != nil }?.draw)
            XCTAssertGreaterThan(draw.indexCount + draw.vertexCount, 0)
            let pixels = try readBack(renderer.backbuffer, device: device)
            let scale = frame >= 3 ? 2 : 1
            let x = active ? 8 : 12
            let offset = ((8 * scale) * (16 * scale) + x * scale) * 4
            XCTAssertLessThanOrEqual(abs(Int(pixels[offset]) - 255), 1)
            XCTAssertLessThanOrEqual(pixels[offset + 1], 1)
            XCTAssertLessThanOrEqual(pixels[offset + 2], 1)
        }
    }

    func testScriptActiveCameraDrivesTheRenderedCameraAndCameraEvents() async throws {
        let original: WPEParityProgramAssets
        do { original = try sceneInputs().1 } catch { throw TestScratch.requiredInputError(error, failure: NSError(domain: "ActiveCamera.RequiredOriginal", code: 1)) }
        let compiler = try makeCompiler()
        let path: [String: Any] = ["paths": [[
            "options": ["fps": 10, "length": 1, "mode": "single"], "name": "orbit", "id": 9,
            "eye": ["c0": [["frame": 0, "value": 8]]], "center": ["c0": [["frame": 0, "value": 8]]],
        ]]]
        let pathData = try JSONSerialization.data(withJSONObject: path)
        let assets = WPEParityProgramAssets(sources: [.lookup(scratch) { $0 == "cameras/a.json" ? pathData : nil }] + original.sources)
        let recorderA = """
        const codes = { cameraactivated: 1, cameradeactivated: 2, pathstarted: 5, pathcompleted: 6, allpathscompleted: 7 };
        export function cameraEvent(e) {
          const ok = e.type.startsWith('path') ? e.path === 'orbit' && e.pathid === '9' : e.path === undefined;
          shared.seq = (shared.seq || 0) * 10 + (ok ? codes[e.type] : 9);
        }
        export function update(value) {
          const canvas = thisScene.getPerspectiveCanvas();
          return canvas === null ? -1 : canvas.distance;
        }
        """
        let recorderB = """
        const codes = { cameraactivated: 3, cameradeactivated: 4 };
        let ticks = 0;
        export function cameraEvent(e) { shared.seq = (shared.seq || 0) * 10 + codes[e.type]; }
        export function update(value) {
          if (++ticks === 2) thisScene.setActiveCamera('CamA');
          const seq = shared.seq || 0;
          shared.seq = 0;
          return seq;
        }
        """
        let json: [String: Any] = [
            "camera": ["center": "0 0 -1", "eye": "0 0 0", "up": "0 1 0"],
            "general": ["orthogonalprojection": ["width": 16, "height": 16], "clearcolor": "0 0 0"],
            "objects": [
                ["id": 2, "name": "CamA", "camera": "a", "origin": "0 0 0", "path": "cameras/a.json",
                 "queuemode": "sequential", "repeatsequence": false, "disableaftercompletion": true,
                 "backgroundplay": false, "fov": ["value": 50, "script": recorderA]],
                ["id": 3, "name": "CamB", "camera": "b", "origin": "4 0 0", "fov": ["value": 50, "script": recorderB]],
            ],
        ]
        let document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: json), userValues: [:])
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let driver = try WPEParitySceneDriver(device: device)
        defer { driver.cleanup() }
        try await driver.load(document: document, assets: assets, settings: .init(bloom: false, hdrPostProcessing: false),
                              drawableSize: CGSize(width: 16, height: 16), pixelFormat: .bgra8Unorm_srgb,
                              compiler: compiler, diskCache: .init(cachesURL: scratch.appending(path: "active-camera-cache")))
        let layer = RecordingLayer()
        layer.device = device
        layer.pixelFormat = .bgra8Unorm_srgb
        layer.drawableSize = CGSize(width: 16, height: 16)
        layer.framebufferOnly = false
        let expected: [(eye: Float, events: Float, active: String)] = [
            (4, 3, "3"), (4, 0, "3"), (8, 4156, "2"), (8, 7, "2"), (4, 23, "3"),
        ]
        for (frame, step) in expected.enumerated() {
            let command = try XCTUnwrap(driver.renderAndPresentFrame(layer: layer, timestamp: 100 + Double(frame) * 0.25,
                                                                     pointer: SIMD2(0.5, 0.5)))
            await command.completed()
            try await settle(driver, label: "active camera frame \(frame)")
            let renderer = try XCTUnwrap(driver.renderer)
            XCTAssertEqual(renderer.instance.activeCameraID, step.active, "frame \(frame)")
            XCTAssertEqual(renderer.pathCamera.eye.x, step.eye, accuracy: 1e-5, "frame \(frame)")
            XCTAssertEqual(renderer.instance.state.scriptField("fov", of: "3"), .vector(SIMD4(step.events, 0, 0, 0)),
                           "frame \(frame)")
            if frame == 0 {
                guard case let .vector(distance)? = renderer.instance.state.scriptField("fov", of: "2") else {
                    return XCTFail("getPerspectiveCanvas must return a canvas in an orthographic scene")
                }
                XCTAssertEqual(distance.x, 8 / tan(47.5 * Float.pi / 180), accuracy: 1e-3)
            }
        }
        let renderer = try XCTUnwrap(driver.renderer)
        XCTAssertFalse(renderer.instance.state.isVisible("2"), "disableaftercompletion hides the finished camera")
        XCTAssertEqual(renderer.instance.script?.engine.exceptionCount, 0)
    }

    func cameraWitnessTexture(_ pixel: [UInt8]) -> Data {
        var data = Data("TEXV0005\0TEXI0001\0".utf8)
        func word(_ value: UInt32) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        for value: UInt32 in [0, 0, 2, 2, 2, 2, 0] {
            word(value)
        }
        data.append(contentsOf: "TEXB0003\0".utf8)
        for value: UInt32 in [1, .max, 1, 2, 2, 0, 16, 16] {
            word(value)
        }
        for _ in 0 ..< 4 {
            data.append(contentsOf: pixel)
        }
        return data
    }
}
#endif
