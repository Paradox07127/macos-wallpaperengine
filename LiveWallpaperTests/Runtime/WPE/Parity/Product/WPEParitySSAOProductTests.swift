#if !LITE_BUILD && DEBUG
import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperProWPE
import Metal
import QuartzCore
import XCTest

final class WPEParitySSAOProductTests: XCTestCase {
    private var scratch: URL!
    private var timestamp: CFTimeInterval = 100

    override func setUp() {
        super.setUp()
        scratch = FileManager.default.temporaryDirectory.appending(path: "parity-ssao-\(UUID().uuidString)",
                                                                   directoryHint: .isDirectory)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: scratch)
        super.tearDown()
    }

    func testHighSSAOAllocatesTheOcclusionTargetAndBindsItToLitModels() async throws {
        let renderer = try await render(ssaoQuality: 3)
        let ssao = try XCTUnwrap(renderer.renderTarget(WPEParitySceneResource.ssao), "no live _rt_SSAO")
        XCTAssertEqual(ssao.pixelFormat, .rg16Float)
        XCTAssertEqual([ssao.width, ssao.height], [64, 64])
        XCTAssertEqual(renderer.renderTarget(WPEParitySceneResource.fullDepthBuffer)?.pixelFormat, .depth32Float)
        let frame = try XCTUnwrap(renderer.frames.first)
        var floor: WPEParityDraw?
        var aoDraws = 0
        for (operation, draw) in renderer.lastFrameDraws {
            guard case let .scene(description)? = frame.draws[operation] else { continue }
            if description.target == WPEParitySceneResource.ssaoRaw || description.target == WPEParitySceneResource.ssao {
                aoDraws += 1
                XCTAssertEqual(Self.lanes(draw.constants[.fragment]?["g_RenderVar1"]), [64, 64, 2, 2])
            } else if description.pass == WPEParitySceneModel.pass(objectID: "1", mesh: 0) {
                floor = draw
                XCTAssertEqual(draw.depthStencil.depthFunc, .equal)
            }
        }
        XCTAssertEqual(aoDraws, 2)
        let receiver = try XCTUnwrap(floor, "the floor has no scene draw")
        XCTAssertTrue(receiver.textures["g_TextureSSAO"] === ssao, "the floor must sample the live _rt_SSAO at t13")
        XCTAssertTrue(receiver.pipeline.fragment.reflection.resources.contains {
            $0.name == "g_TextureSSAO" && $0.kind == .texture && $0.register == 13
        })
        XCTAssertEqual(Self.lanes(receiver.values(for: .fragment)["g_TextureSSAOTexel"]), [64, 64, 2, 2])
    }

    func testDisabledSSAOAllocatesNoOcclusionTarget() async throws {
        let renderer = try await render(ssaoQuality: 0)
        for id in [WPEParitySceneResource.ssao, WPEParitySceneResource.ssaoRaw, WPEParitySceneResource.ssaoNormals,
                   WPEParitySceneResource.fullDepthBuffer] {
            XCTAssertNil(renderer.renderTarget(id), "\(id) allocated with SSAO off")
        }
    }

    private static func lanes(_ value: WPECBufferValue?) -> [Float]? {
        guard case let .vector(lanes)? = value else { return nil }
        return lanes
    }

    private func render(ssaoQuality: Int32) async throws -> WPEParityFrameRenderer {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice(), "required product GPU")
        let engine = try WPEParityExternalFixtures.directory("WPE_ASSETS_DIR")
        let contents = Bundle.main.bundleURL.appending(path: "Contents").resolvingSymlinksInPath().standardizedFileURL
        let tools = ["MacOS/wpe-shaderc", "Frameworks/libdxcompiler.dylib", "Frameworks/libmetalirconverter.dylib"].map {
            contents.appending(path: $0).resolvingSymlinksInPath().standardizedFileURL
        }
        let compiler = try WPEParityHelperShaderCompiler(helper: tools[0], dxcompiler: tools[1], metalIRConverter: tools[2],
                                                         workDirectory: scratch.appending(path: "shaderc"))
        let assets = WPEParityProgramAssets(sources: [.directory(scratch), .engine(.directory(engine))])
        let document = try writeScene()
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
                              settings: .init(bloom: false, shadowQuality: 0, ssaoQuality: ssaoQuality),
                              drawableSize: CGSize(width: 128, height: 128), pixelFormat: .rgba8Unorm,
                              compiler: compiler, diskCache: WPEParityShaderDiskCache(cachesURL: scratch))
        XCTAssertNil(driver.loadDiagnostics)
        let layer = WPEParitySceneDriverTests.RecordingLayer()
        layer.device = device
        layer.pixelFormat = .rgba8Unorm
        layer.drawableSize = CGSize(width: 128, height: 128)
        for frame in 1 ... 2 {
            timestamp += 1.0 / 60
            let commandBuffer = try XCTUnwrap(driver.renderAndPresentFrame(layer: layer, timestamp: timestamp,
                                                                           pointer: SIMD2(0.5, 0.5)), "frame \(frame)")
            await commandBuffer.completed()
            XCTAssertNil(commandBuffer.error, "frame \(frame)")
        }
        let renderer = try XCTUnwrap(driver.renderer)
        XCTAssertTrue(renderer.skipped.isEmpty, "\(renderer.skipped)")
        return renderer
    }

    private func writeScene() throws -> WPESceneDocument {
        for directory in ["models", "materials"] {
            try FileManager.default.createDirectory(at: scratch.appending(path: directory), withIntermediateDirectories: true)
        }
        let material: [String: Any] = ["passes": [["shader": "generic4", "blending": "normal",
                                                   "textures": ["util/white"], "combos": ["LIGHTING": 1]]]]
        try JSONSerialization.data(withJSONObject: material).write(to: scratch.appending(path: "materials/ssaotest.json"))
        try Self.quad(halfSize: 32).write(to: scratch.appending(path: "models/floor.mdl"))
        try Self.quad(halfSize: 4).write(to: scratch.appending(path: "models/blocker.mdl"))
        let scene: [String: Any] = [
            "camera": ["eye": "0 0 100", "center": "0 0 0", "up": "0 1 0"],
            "general": ["orthogonalprojection": NSNull(), "fov": 50, "nearz": 1, "farz": 1000,
                        "ambientcolor": "0.5 0.5 0.5", "skylightcolor": "0.5 0.5 0.5", "clearenabled": true,
                        "clearcolor": "0 0 0", "camerashake": false, "cameraparallax": false],
            "objects": [
                ["id": 1, "name": "floor", "image": "models/floor.mdl", "origin": "0 0 0"],
                ["id": 2, "name": "blocker", "image": "models/blocker.mdl", "origin": "0 0 3"],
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
        data.append(contentsOf: Array("materials/ssaotest.json".utf8) + [0])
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
