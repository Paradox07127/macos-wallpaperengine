#if !LITE_BUILD && DEBUG
import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperProWPE
import Metal
import QuartzCore
import XCTest

final class WPEParityVolumetricsProductTests: XCTestCase {
    private var scratch: URL!
    private var timestamp: CFTimeInterval = 100

    override func setUp() {
        super.setUp()
        scratch = FileManager.default.temporaryDirectory.appending(path: "parity-volumetrics-\(UUID().uuidString)",
                                                                   directoryHint: .isDirectory)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: scratch)
        super.tearDown()
    }

    func testVolumetricPointLightBrightensTheAirAroundIt() async throws {
        let off = try await render(volumetricsQuality: 0, eye: "0 0 100")
        XCTAssertNil(off.renderer.renderTarget(WPEParitySceneResource.volumetricsLightBuffer))
        let on = try await render(volumetricsQuality: 2, eye: "0 0 100")
        let buffer = try XCTUnwrap(on.renderer.renderTarget(WPEParitySceneResource.volumetricsLightBuffer))
        XCTAssertEqual(buffer.pixelFormat, .rgba16Float)
        XCTAssertEqual([buffer.width, buffer.height], [16, 16])
        XCTAssertGreaterThan(on.centre, off.centre + 8, "volumetrics on \(on.centre), off \(off.centre)")
    }

    func testCameraInsideTheLightDrawsTheFullscreenPass() async throws {
        let off = try await render(volumetricsQuality: 0, eye: "0 0 20")
        let on = try await render(volumetricsQuality: 4, eye: "0 0 20")
        let frame = try XCTUnwrap(on.renderer.frames.first)
        let passes = on.renderer.lastFrameDraws.compactMap { operation, _ -> String? in
            guard case let .scene(description)? = frame.draws[operation] else { return nil }
            return description.pass.rawValue
        }
        XCTAssertTrue(passes.contains("volumetrics/3/fullscreen"), "\(passes)")
        XCTAssertFalse(passes.contains("volumetrics/3/front"), "\(passes)")
        XCTAssertGreaterThan(on.centre, off.centre + 8, "volumetrics on \(on.centre), off \(off.centre)")
    }

    func testAllHiddenGroupDrawsNothingAndMatchesRemovingItsLight() async throws {
        let backdrop: [String: Any] = ["id": 1, "name": "backdrop", "image": "models/backdrop.mdl", "origin": "0 0 -60"]
        let divider: [String: Any] = ["id": 2, "name": "divider", "image": "models/backdrop.mdl", "origin": "1000 0 -60"]
        func light(_ id: Int, x: Int, visible: Bool = true) -> [String: Any] {
            ["id": id, "name": "light\(id)", "light": "lpoint", "origin": "\(x) 0 0", "radius": 40, "intensity": 4,
             "color": "1 1 1", "castvolumetrics": true, "visible": visible]
        }
        let hidden = try await render(volumetricsQuality: 2, eye: "0 0 100",
                                      objects: [backdrop, light(3, x: -20, visible: false), divider, light(4, x: 0)])
        let removed = try await render(volumetricsQuality: 2, eye: "0 0 100", objects: [backdrop, divider, light(4, x: 0)])
        let frame = try XCTUnwrap(hidden.renderer.frames.first)
        XCTAssertEqual(frame.volumetricGroups["volumetrics/group0/combine"], ["3"])
        XCTAssertEqual(hidden.renderer.lastFrameDrawCount, removed.renderer.lastFrameDrawCount)
        XCTAssertEqual(hidden.pixels, removed.pixels)
        XCTAssertGreaterThan(removed.centre, 8)
    }

    func testCookieSpotBeamTakesItsCookieInsideAndOutsideTheBox() async throws {
        for (eye, inside) in [("0 0 100", false), ("0 0 20", true)] {
            let off = try await render(volumetricsQuality: 0, eye: eye, objects: cookieSpot(cookie: nil))
            let white = try await render(volumetricsQuality: 2, eye: eye, objects: cookieSpot(cookie: "util/white"))
            let black = try await render(volumetricsQuality: 2, eye: eye, objects: cookieSpot(cookie: "util/black"))
            XCTAssertGreaterThan(white.centre, off.centre + 8, "eye \(eye): white cookie \(white.centre), off \(off.centre)")
            XCTAssertLessThanOrEqual(black.centre, off.centre + 1, "eye \(eye): black cookie \(black.centre), off \(off.centre)")
            let drawn = try drawnScene(white.renderer)
            let passes = drawn.map(\.pass.rawValue)
            XCTAssertEqual(drawn.first { $0.pass.rawValue == "volumetrics/3/back" }?.geometry, .lightVolume(.box, back: true))
            XCTAssertEqual(passes.contains("volumetrics/3/fullscreen"), inside, "eye \(eye): \(passes)")
            XCTAssertEqual(passes.contains("volumetrics/3/front"), !inside, "eye \(eye): \(passes)")
        }
    }

    func testAScriptClearingUseCookieDrawsTheConeWithoutTheCookieInThatFrame() async throws {
        let script: [String: Any] = ["value": 16,
                                     "script": "export function update(v) { thisObject.usecookie = false; return v; }"]
        let off = try await render(volumetricsQuality: 0, eye: "0 0 100", objects: cookieSpot(cookie: nil), frames: 1)
        let cleared = try await render(volumetricsQuality: 2, eye: "0 0 100",
                                       objects: cookieSpot(cookie: "util/black", intensity: script), frames: 1)
        let drawn = try drawnScene(cleared.renderer)
        XCTAssertEqual(drawn.first { $0.pass.rawValue == "volumetrics/3/back" }?.geometry, .lightVolume(.cone, back: true))
        let front = try XCTUnwrap(drawn.first { $0.pass.rawValue == "volumetrics/3/front" })
        XCTAssertNil(front.source?.combos["COOKIE"])
        XCTAssertNil(front.source?.textures[2])
        XCTAssertGreaterThan(cleared.centre, off.centre + 8, "cleared cookie \(cleared.centre), off \(off.centre)")
    }

    func testAScriptSettingUseCookieDrawsTheBoxWithTheErrorCookieInThatFrame() async throws {
        let script: [String: Any] = ["value": 16,
                                     "script": "export function update(v) { thisObject.usecookie = true; return v; }"]
        let set = try await render(volumetricsQuality: 2, eye: "0 0 100",
                                   objects: cookieSpot(cookie: nil, intensity: script), frames: 1)
        let drawn = try drawnScene(set.renderer)
        XCTAssertEqual(drawn.first { $0.pass.rawValue == "volumetrics/3/back" }?.geometry, .lightVolume(.box, back: true))
        let front = try XCTUnwrap(drawn.first { $0.pass.rawValue == "volumetrics/3/front" })
        XCTAssertEqual(front.source?.combos["COOKIE"], 1)
        XCTAssertEqual(front.source?.textures[2], "error")
    }

    private func cookieSpot(cookie: String?, intensity: Any = 16) -> [[String: Any]] {
        var spot: [String: Any] = ["id": 3, "name": "spot", "light": "lspot", "origin": "0 0 30", "angles": "0 1.5708 0",
                                   "radius": 120, "intensity": intensity, "color": "1 1 1", "innercone": 20,
                                   "outercone": 30, "castvolumetrics": true]
        if let cookie {
            spot["usecookie"] = true
            spot["cookie"] = cookie
        }
        return [["id": 1, "name": "backdrop", "image": "models/backdrop.mdl", "origin": "0 0 -60"], spot]
    }

    private func drawnScene(_ renderer: WPEParityFrameRenderer) throws -> [WPEParitySceneDraw] {
        let frame = try XCTUnwrap(renderer.frames.first)
        return renderer.lastFrameDraws.compactMap { operation, _ -> WPEParitySceneDraw? in
            guard case let .scene(description)? = frame.draws[operation] else { return nil }
            return description
        }
    }

    private func render(volumetricsQuality: Int32, eye: String, objects: [[String: Any]]? = nil, frames: Int = 2)
        async throws -> (renderer: WPEParityFrameRenderer, centre: Double, pixels: [UInt8]) {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice(), "required product GPU")
        let engine = try WPEParityExternalFixtures.directory("WPE_ASSETS_DIR")
        let contents = Bundle.main.bundleURL.appending(path: "Contents").resolvingSymlinksInPath().standardizedFileURL
        let tools = ["MacOS/wpe-shaderc", "Frameworks/libdxcompiler.dylib", "Frameworks/libmetalirconverter.dylib"].map {
            contents.appending(path: $0).resolvingSymlinksInPath().standardizedFileURL
        }
        let compiler = try WPEParityHelperShaderCompiler(helper: tools[0], dxcompiler: tools[1], metalIRConverter: tools[2],
                                                         workDirectory: scratch.appending(path: "shaderc"))
        let assets = WPEParityProgramAssets(sources: [.directory(scratch), .engine(.directory(engine))])
        let document = try writeScene(eye: eye, objects: objects)
        let defaults = UserDefaults.appScoped()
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
        try await driver.load(document: document, assets: assets,
                              settings: .init(bloom: false, shadowQuality: 0, volumetricsQuality: volumetricsQuality),
                              drawableSize: CGSize(width: 128, height: 128), pixelFormat: .rgba8Unorm,
                              compiler: compiler, diskCache: WPEParityShaderDiskCache(cachesURL: scratch))
        XCTAssertNil(driver.loadDiagnostics)
        let layer = WPEParitySceneDriverTests.RecordingLayer()
        layer.device = device
        layer.pixelFormat = .rgba8Unorm
        layer.framebufferOnly = false
        layer.drawableSize = CGSize(width: 128, height: 128)
        for frame in 1 ... frames {
            timestamp += 1.0 / 60
            let commandBuffer = try XCTUnwrap(driver.renderAndPresentFrame(layer: layer, timestamp: timestamp,
                                                                           pointer: SIMD2(0.5, 0.5)), "frame \(frame)")
            await commandBuffer.completed()
            XCTAssertNil(commandBuffer.error, "frame \(frame)")
        }
        let renderer = try XCTUnwrap(driver.renderer)
        XCTAssertTrue(renderer.skipped.isEmpty, "\(renderer.skipped)")
        let texture = try XCTUnwrap(layer.lastTexture)
        let readback = try XCTUnwrap(device.makeBuffer(length: 128 * 128 * 4, options: .storageModeShared))
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let command = try XCTUnwrap(queue.makeCommandBuffer())
        let blit = try XCTUnwrap(command.makeBlitCommandEncoder())
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: 128, height: 128, depth: 1), to: readback, destinationOffset: 0,
                  destinationBytesPerRow: 128 * 4, destinationBytesPerImage: 128 * 128 * 4)
        blit.endEncoding()
        command.commit()
        await command.completed()
        let pixels = readback.contents().bindMemory(to: UInt8.self, capacity: 128 * 128 * 4)
        var sum = 0
        for y in 48 ..< 80 {
            for x in 48 ..< 80 {
                sum += Int(pixels[(y * 128 + x) * 4])
            }
        }
        return (renderer, Double(sum) / Double(32 * 32), Array(UnsafeBufferPointer(start: pixels, count: 128 * 128 * 4)))
    }

    private func writeScene(eye: String, objects: [[String: Any]]?) throws -> WPESceneDocument {
        for directory in ["models", "materials"] {
            try FileManager.default.createDirectory(at: scratch.appending(path: directory), withIntermediateDirectories: true)
        }
        let material: [String: Any] = ["passes": [["shader": "generic4", "blending": "normal", "textures": ["util/black"]]]]
        try JSONSerialization.data(withJSONObject: material).write(to: scratch.appending(path: "materials/backdrop.json"))
        try Self.quad(halfSize: 200).write(to: scratch.appending(path: "models/backdrop.mdl"))
        let scene: [String: Any] = [
            "camera": ["eye": eye, "center": "0 0 0", "up": "0 1 0"],
            "general": ["orthogonalprojection": NSNull(), "fov": 50, "nearz": 1, "farz": 1000,
                        "ambientcolor": "0 0 0", "skylightcolor": "0 0 0", "clearenabled": true,
                        "clearcolor": "0 0 0", "camerashake": false, "cameraparallax": false],
            "objects": objects ?? [
                ["id": 1, "name": "backdrop", "image": "models/backdrop.mdl", "origin": "0 0 -60"],
                ["id": 3, "name": "light", "light": "lpoint", "origin": "0 0 0", "radius": 40, "intensity": 4,
                 "color": "1 1 1", "castvolumetrics": true],
            ],
        ]
        return try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: scene), userValues: [:])
    }

    private static func quad(halfSize s: Float) -> Data {
        var data = Data("MDLV0016".utf8)
        func append(_ words: [UInt32]) {
            for word in words {
                withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) }
            }
        }
        append([0x0F00])
        data.append(0)
        append([1, 1])
        data.append(contentsOf: Array("materials/backdrop.json".utf8) + [0])
        append([0, 0x0F])
        let corners: [(Float, Float, Float, Float)] = [(-s, -s, 0, 1), (s, -s, 1, 1), (-s, s, 0, 0), (s, s, 1, 0)]
        append([UInt32(corners.count * 12 * 4)])
        for (x, y, u, v) in corners {
            append([x, y, 0, 0, 0, 1, 1, 0, 0, 1, u, v].map(\.bitPattern))
        }
        let indices: [UInt16] = [0, 1, 2, 2, 1, 3]
        append([UInt32(indices.count * 2)])
        for index in indices {
            withUnsafeBytes(of: index.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }
}
#endif
