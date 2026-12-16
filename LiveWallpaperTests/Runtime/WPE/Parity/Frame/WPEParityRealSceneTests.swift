#if !LITE_BUILD && DEBUG
import Foundation
import ImageIO
@testable import LiveWallpaper
import LiveWallpaperProWPE
import Metal
import QuartzCore
import simd
import XCTest

/// Renders the two capture scenes whose programs match WPE byte for byte, through the real shader store.
final class WPEParityRealSceneTests: XCTestCase {
    private static let width = 1920
    private static let height = 1080
    /// The capture machine's settings, so programs carry the combos the captured shaders were compiled with.
    private static let settings = WPEParityProgramSettings(bloom: true, hdrPostProcessing: true, msaaSampleCount: 2)

    /// Workshop 3647999330, compiled by wpe-shaderc: object 545's puppet morphs its one target, driven by clip 749's
    /// additive layer (track 0, v[30] = 0.4798).
    func testScene3647999330PuppetMorphs() async throws {
        let home = try URL(fileURLWithPath: String(cString: XCTUnwrap(getpwuid(getuid())).pointee.pw_dir))
        let steam = home.appending(path: "Library/Application Support/Steam/steamapps")
        let folder = steam.appending(path: "workshop/content/431960/3647999330", directoryHint: .isDirectory)
        let package = folder.appending(path: "scene.pkg")
        let engineRoot = ProcessInfo.processInfo.environment["WPE_ASSETS_DIR"]
            .map { URL(fileURLWithPath: $0).deletingLastPathComponent() } ?? steam.appending(path: "common/wallpaper_engine")
        guard FileManager.default.fileExists(atPath: package.path),
              FileManager.default.fileExists(atPath: engineRoot.appending(path: "assets/materials/util").path) else {
            throw XCTSkip("Needs Workshop 3647999330 and WPE's assets (or WPE_ASSETS_DIR)")
        }
        let assets = try WPEParitySceneAssets.make(provider: WPEPackageSceneAssetProvider(packageURL: package),
                                                   projectRoot: folder, dependencyMounts: [],
                                                   engineAssetsRootURL: engineRoot)
        let document = try WPESceneDocumentParser.parse(
            data: XCTUnwrap(assets.data("scene.json")), userValues: [:]
        )
        let plan = try WPEParityFramePlan(document: document, assets: assets, settings: WPEParityProgramSettings(),
                                          width: Self.width, height: Self.height)
        let cache = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: cache) }
        let compiler = try WPEParityHelperShaderCompiler.local(workDirectory: cache.appending(path: "shaderc"))
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let renderer = try await WPEParityFrameRenderer(
            plan: plan, device: device, queue: XCTUnwrap(device.makeCommandQueue()),
            shaders: WPEParityFrameShaderSource(
                store: WPEParityShaderStore(compiler: compiler, diskCache: WPEParityShaderDiskCache(cachesURL: cache)),
                compilerIdentity: compiler.compilerIdentity, bindingABIVersion: 1
            )
        )
        XCTAssertEqual(renderer.skipped, [:])
        for frame in 0 ... 60 {
            guard case let .committed(commandBuffer) = try renderer.encodeFrame(elapsed: frame == 0 ? 0 : 1.0 / 60) else {
                return XCTFail("scene 3647999330 frame \(frame) was skipped")
            }
            await commandBuffer.completed()
            XCTAssertNil(commandBuffer.error)
        }
        let draw = try XCTUnwrap(renderer.lastFrameDraws.first { operation, _ in
            guard case let .scene(scene)? = plan.frames[0].draws[operation] else { return false }
            return scene.objectID == "545" && scene.source?.combos["MORPHING"] == 1
        }?.draw, "object 545 has no encoded MORPHING draw")
        guard case let .array(groups)? = draw.constants[.vertex]?["g_MorphWeights"],
              case let .vector(weights)? = groups.first else {
            return XCTFail("object 545 uploads no g_MorphWeights")
        }
        XCTAssertEqual(weights[0], 0.4798, accuracy: 0.01)
        XCTAssertNil(draw.textures["g_Texture5"])
        let morph = try XCTUnwrap(plan.scene.puppetModels["545"]?.meshes.first?.morph)
        let buffer = try XCTUnwrap(draw.buffers["g_MorphBuffer"])
        XCTAssertEqual(buffer.length, (morph.targets.count * morph.vertexCount + 1) * 8)
    }

    func testScene3647999330PuppetPhysicsReadsTheFramesTimelineMovedLayer() async throws {
        let home = try URL(fileURLWithPath: String(cString: XCTUnwrap(getpwuid(getuid())).pointee.pw_dir))
        let steam = home.appending(path: "Library/Application Support/Steam/steamapps")
        let folder = steam.appending(path: "workshop/content/431960/3647999330", directoryHint: .isDirectory)
        let package = folder.appending(path: "scene.pkg")
        let engineRoot = ProcessInfo.processInfo.environment["WPE_ASSETS_DIR"]
            .map { URL(fileURLWithPath: $0).deletingLastPathComponent() } ?? steam.appending(path: "common/wallpaper_engine")
        guard FileManager.default.fileExists(atPath: package.path),
              FileManager.default.fileExists(atPath: engineRoot.appending(path: "assets/materials/util").path) else {
            throw XCTSkip("Needs Workshop 3647999330 and WPE's assets (or WPE_ASSETS_DIR)")
        }
        let assets = try WPEParitySceneAssets.make(provider: WPEPackageSceneAssetProvider(packageURL: package),
                                                   projectRoot: folder, dependencyMounts: [],
                                                   engineAssetsRootURL: engineRoot)
        let data = try XCTUnwrap(assets.data("scene.json"))
        let authored = try WPEParityFramePlan(document: WPESceneDocumentParser.parse(data: data, userValues: [:]),
                                              assets: assets, settings: WPEParityProgramSettings(),
                                              width: Self.width, height: Self.height)
        let (id, bones) = try XCTUnwrap(authored.scene.puppetModels.keys.sorted().lazy.compactMap { id in
            authored.scene.puppetModels[id].map { model in
                (id, model.bones.indices.filter { model.bones[$0].physics?.simulates == true })
            }
        }.first { !$0.1.isEmpty })
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var objects = try XCTUnwrap(json["objects"] as? [[String: Any]])
        let index = try XCTUnwrap(objects.firstIndex { ($0["id"] as? Int).map(String.init) == id })
        let ramp: [[String: Any]] = [["frame": 0, "value": 0], ["frame": 30, "value": 600]]
        objects[index]["origin"] = [
            "value": objects[index]["origin"] as? String ?? "0 0 0",
            "animation": ["relative": true, "c0": ramp, "c1": ramp, "c2": [["frame": 0, "value": 0], ["frame": 30, "value": 0]],
                          "options": ["fps": 30, "length": 30, "mode": "loop"]],
        ]
        json["objects"] = objects
        let plan = try WPEParityFramePlan(
            document: WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: json), userValues: [:]),
            assets: assets, settings: WPEParityProgramSettings(), width: Self.width, height: Self.height
        )
        let cache = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: cache) }
        let compiler = try WPEParityHelperShaderCompiler.local(workDirectory: cache.appending(path: "shaderc"))
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let renderer = try await WPEParityFrameRenderer(
            plan: plan, device: device, queue: XCTUnwrap(device.makeCommandQueue()),
            shaders: WPEParityFrameShaderSource(
                store: WPEParityShaderStore(compiler: compiler, diskCache: WPEParityShaderDiskCache(cachesURL: cache)),
                compilerIdentity: compiler.compilerIdentity, bindingABIVersion: 1
            )
        )
        for frame in 1 ... 6 {
            let before = try XCTUnwrap(renderer.instance.puppets[id])
            guard case let .committed(commandBuffer) = try renderer.encodeFrame(elapsed: 1.0 / 60) else {
                return XCTFail("scene 3647999330 frame \(frame) was skipped")
            }
            await commandBuffer.completed()
            XCTAssertNil(commandBuffer.error)
            guard frame > 2 else { continue }
            var expected = before
            expected.advance(dt: Double(renderer.instance.clock.frametime), model: renderer.layers.model(id))
            let actual = try XCTUnwrap(renderer.instance.puppets[id]).boneWorld
            XCTAssertTrue(bones.allSatisfy { simd_almost_equal_elements(expected.boneWorld[$0], actual[$0], 1e-4) },
                          "frame \(frame): object \(id)'s bone physics stepped with another frame's layer matrix")
        }
    }

    /// Workshop 3798688689: objects[506] creates two ModelData layers per emitter (14 kv1 + 13 kv2 emitters) and
    /// objects[510] four trail layers on the first trail advance; each is reparented onto composelayer 92001 or 92002.
    func testScene3798688689ModelDataLayersDrawInsideTheirComposeLayers() async throws {
        let driver = try await loadWorkshopScene("3798688689")
        defer { driver.cleanup() }
        let renderer = try XCTUnwrap(driver.renderer)
        try await presentFrames(driver, count: 3, label: "scene 3798688689")
        let engine = try XCTUnwrap(renderer.instance.script?.engine)
        let created = engine.createdLayers.map(\.id)
        XCTAssertEqual(created.count, 27 * 2 + 4, "exceptions: \(engine.exceptions)")
        let encodedOperations = Set(renderer.lastFrameDraws.map(\.operation))
        var encoded = 0
        for id in created {
            let parent = renderer.instance.state.parentID(of: id)
            XCTAssertTrue(parent == "92001" || parent == "92002", "created layer \(id) has parent \(parent ?? "none")")
            let draws = sceneDraws(renderer, objectID: id)
            XCTAssertFalse(draws.isEmpty, "created layer \(id) has no planned draw")
            for (operation, draw) in draws {
                XCTAssertEqual(draw.compositeOwnerID, parent, "created layer \(id) draws outside its parent composite")
                XCTAssertNil(renderer.skipped[operation], "created layer \(id) operation \(operation)")
                encoded += encodedOperations.contains(operation) ? 1 : 0
            }
        }
        XCTAssertGreaterThan(encoded, 0, "no created layer was encoded in the last frame")
        // 1401ebf60.c:135-141: the unbound we2d_particle_buffer pass samples the pooled composite in slot 0 over the
        // authored `_b` name and writes the `_a` composite composelayer 92003 reads.
        for id in ["92001", "92002"] {
            let passes = sceneDraws(renderer, objectID: id).filter { $0.draw.effectID != nil }
            XCTAssertFalse(passes.isEmpty, "composelayer \(id) plans no effect pass")
            for (operation, draw) in passes {
                XCTAssertNil(renderer.skipped[operation], "composelayer \(id) effect pass \(operation)")
                XCTAssertTrue(draw.reads.first?.rawValue.hasPrefix("sc.") == true,
                              "composelayer \(id) effect pass reads \(draw.reads)")
                XCTAssertEqual(draw.target, WPEParitySceneResource.layerCompositeA(id))
            }
        }
    }

    /// Workshop 3646240766 and 3719111841: the audioline effect's helper indexes its float4[16] spectrum arrays per
    /// element, so each draw binds and reserves the cbuffer up to the last element index's register.
    func testAudiolineSpectrumCBufferBindsItsElementIndexedReach() async throws {
        for workshopID in ["3646240766", "3719111841"] {
            let driver = try await loadWorkshopScene(workshopID)
            defer { driver.cleanup() }
            try await presentFrames(driver, count: 120, label: "scene \(workshopID)")
            let renderer = try XCTUnwrap(driver.renderer)
            let audioline = renderer.lastFrameDraws.filter { _, draw in
                draw.pipeline.fragment.cbuffers.contains { $0["g_AudioSpectrum64Left"] != nil }
            }
            XCTAssertFalse(audioline.isEmpty, "scene \(workshopID) encoded no audioline draw")
            for (operation, draw) in audioline {
                let pipeline = draw.pipeline
                let layout = try XCTUnwrap(pipeline.fragment.cbuffers.first { $0["g_AudioSpectrum64Left"] != nil })
                XCTAssertEqual(layout.size, 528, "scene \(workshopID) operation \(operation)")
                XCTAssertGreaterThanOrEqual(layout.boundLength, 1296, "scene \(workshopID) operation \(operation)")
                let reserved = [pipeline.vertex, pipeline.geometry?.geometry, pipeline.fragment].compactMap(\.self)
                    .filter { $0.bindingPlan.totalSize > 0 }
                    .reduce(0) { total, stage in
                        stage.cbuffers.filter {
                            stage.bindingPlan.cbufferOffset(register: $0.reflection.register,
                                                            space: $0.reflection.space) != nil
                        }.reduce(total + WPEParityFrameArena.aligned(stage.bindingPlan.totalSize)) {
                            $0 + WPEParityFrameArena.aligned($1.boundLength)
                        }
                    }
                XCTAssertEqual(pipeline.argumentBytes, reserved, "scene \(workshopID) operation \(operation)")
            }
        }
    }

    /// Workshop 2468489223: skinned puppets 159, 247 and 417 have no normals in their MDLV, while genericimage4
    /// declares NORMAL0 without reading it.
    func testScene2468489223PuppetsWithoutNormalsDraw() async throws {
        try await assertPuppetsDraw("2468489223", objects: ["159", "247", "417"])
    }

    private func assertPuppetsDraw(_ workshopID: String, objects: [String]) async throws {
        let driver = try await loadWorkshopScene(workshopID)
        defer { driver.cleanup() }
        try await presentFrames(driver, count: 3, label: "scene \(workshopID)")
        let renderer = try XCTUnwrap(driver.renderer)
        let unbound = renderer.skipped.filter { "\($0.value)".contains("has 0 native elements") }
        XCTAssertEqual(unbound, [:], "scene \(workshopID)")
        let encoded = Set(renderer.lastFrameDraws.map(\.operation))
        for id in objects {
            let puppetDraws = sceneDraws(renderer, objectID: id).filter { $0.draw.geometry == .puppetMesh }
            XCTAssertFalse(puppetDraws.isEmpty, "scene \(workshopID) object \(id) plans no puppet draw")
            XCTAssertTrue(puppetDraws.contains { encoded.contains($0.operation) },
                          "scene \(workshopID) object \(id) encoded no puppet draw")
        }
    }

    /// Workshop 3330774573: event-spawned instances outgrow the initial particle share within 30 frames.
    func testScene3330774573GrowingEventInstancesDropNoParticleBatch() async throws {
        try await assertNoParticleBatchDropped("3330774573")
    }

    private func assertNoParticleBatchDropped(_ workshopID: String) async throws {
        let driver = try await loadWorkshopScene(workshopID)
        defer { driver.cleanup() }
        try await presentFrames(driver, count: 120, label: "scene \(workshopID)")
        let renderer = try XCTUnwrap(driver.renderer)
        print("scene \(workshopID): \(renderer.droppedParticleBatches) particle batches dropped over 120 frames, "
            + "share \(renderer.particleShare) bytes")
        XCTAssertEqual(renderer.droppedParticleBatches, 0)
    }

    /// Workshop 3749463715: a press near objects[16]'s puppet picks its nearest bone with getBoneCount and
    /// getBoneTransform, and each update while held moves it toward the cursor with setBoneTransform.
    func testScene3749463715ScriptDragMovesPuppetBones() async throws {
        let home = try URL(fileURLWithPath: String(cString: XCTUnwrap(getpwuid(getuid())).pointee.pw_dir))
        let samples = home.appending(path: "Developer/wpe-fixtures/workshop-samples-2026-10-17/steamapps",
                                     directoryHint: .isDirectory)
        let driver = try await loadWorkshopScene("3749463715", library: samples)
        defer { driver.cleanup() }
        let renderer = try XCTUnwrap(driver.renderer)
        let layer = CAMetalLayer()
        layer.device = renderer.backbuffer.device
        layer.pixelFormat = .bgra8Unorm_srgb
        layer.drawableSize = CGSize(width: Self.width, height: Self.height)
        var timestamp = 100.0
        func flattened(_ value: WPECBufferValue?) -> [Float] {
            guard case let .array(matrices)? = value else { return [] }
            return matrices.flatMap { value -> [Float] in
                guard case let .matrix(matrix) = value else { return [] }
                return matrix.columns.flatMap(\.self)
            }
        }
        func scriptOffset(pointer: SIMD2<Double>, buttonDown: Bool) async throws -> Float {
            timestamp += 1.0 / 60
            var stepped = try XCTUnwrap(renderer.instance.puppets["562"])
            let command = try XCTUnwrap(driver.renderAndPresentFrame(layer: layer, timestamp: timestamp, pointer: pointer,
                                                                     buttonDown: buttonDown))
            await command.completed()
            XCTAssertNil(command.error)
            stepped.advance(dt: Double(renderer.instance.clock.frametime), model: renderer.layers.model("562"))
            let uploaded = try XCTUnwrap(renderer.lastFrameDraws.lazy.compactMap { operation, draw -> [Float]? in
                guard case let .scene(scene)? = renderer.frames[0].draws[operation], scene.objectID == "562",
                      let bones = draw.constants[.vertex]?["g_Bones"] else { return nil }
                return flattened(bones)
            }.first, "objects[16] uploads no g_Bones")
            return zip(uploaded, flattened(stepped.values["g_Bones"])).map { abs($0 - $1) }.max() ?? 0
        }
        let first = try await scriptOffset(pointer: SIMD2(0.02, 0.02), buttonDown: false)
        let idle = try await scriptOffset(pointer: SIMD2(0.02, 0.02), buttonDown: false)
        let quad = try XCTUnwrap(renderer.cursorQuad("562", camera: renderer.pathCamera))
        let center = (quad.0 + quad.1 + quad.2 + quad.3) / 4 / renderer.logicalSize
        let press = SIMD2<Double>(Double(center.x), Double(center.y))
        _ = try await scriptOffset(pointer: press, buttonDown: true)
        let dragged = try await scriptOffset(pointer: press + SIMD2(30, 0) / SIMD2(Double(Self.width), Double(Self.height)),
                                             buttonDown: true)
        let engine = try XCTUnwrap(renderer.instance.script?.engine)
        XCTAssertFalse(engine.exceptions.contains { $0.contains("TypeError") }, engine.exceptions.joined(separator: "\n"))
        XCTAssertLessThan(max(first, idle), 0.01, "idle bones left the animator's own step with the frame's layer matrix")
        XCTAssertGreaterThan(dragged, 0.01, "the dragged bone did not reach g_Bones")
    }

    /// Workshop 1979606285: the crystal material samples `_rt_Reflection`, which the scene never creates; WPE loads it
    /// as a missing texture (1400ec220.c:223-234), so the crystal draws still run.
    func testScene1979606285CrystalDrawsSampleTheUncreatedReflectionTarget() async throws {
        let home = try URL(fileURLWithPath: String(cString: XCTUnwrap(getpwuid(getuid())).pointee.pw_dir))
        let samples = home.appending(path: "Developer/wpe-fixtures/workshop-samples-2026-10-17/steamapps",
                                     directoryHint: .isDirectory)
        let driver = try await loadWorkshopScene("1979606285", library: samples)
        defer { driver.cleanup() }
        try await presentFrames(driver, count: 1, label: "scene 1979606285")
        let renderer = try XCTUnwrap(driver.renderer)
        let crystal = renderer.frames[0].draws.compactMap { operation, draw -> Int? in
            guard case let .scene(scene) = draw, scene.shader.contains("crystal") else { return nil }
            return operation
        }
        XCTAssertFalse(crystal.isEmpty, "no crystal draw planned")
        XCTAssertEqual(crystal.compactMap { renderer.skipped[$0].map { "\($0)" } }, [])
    }

    /// Loads a Workshop scene through the product driver, scripts included, from `library` (default: the Steam
    /// library's steamapps); WPE's own assets always come from the Steam library or WPE_ASSETS_DIR.
    private func loadWorkshopScene(_ workshopID: String, library: URL? = nil) async throws -> WPEParitySceneDriver {
        let home = try URL(fileURLWithPath: String(cString: XCTUnwrap(getpwuid(getuid())).pointee.pw_dir))
        let steam = home.appending(path: "Library/Application Support/Steam/steamapps")
        let folder = (library ?? steam).appending(path: "workshop/content/431960/\(workshopID)", directoryHint: .isDirectory)
        let package = folder.appending(path: "scene.pkg")
        let engineRoot = ProcessInfo.processInfo.environment["WPE_ASSETS_DIR"]
            .map { URL(fileURLWithPath: $0).deletingLastPathComponent() } ?? steam.appending(path: "common/wallpaper_engine")
        guard FileManager.default.fileExists(atPath: package.path),
              FileManager.default.fileExists(atPath: engineRoot.appending(path: "assets/materials/util").path) else {
            throw XCTSkip("Needs Workshop \(workshopID) and WPE's assets (or WPE_ASSETS_DIR)")
        }
        let assets = try WPEParitySceneAssets.make(provider: WPEPackageSceneAssetProvider(packageURL: package),
                                                   projectRoot: folder, dependencyMounts: [],
                                                   engineAssetsRootURL: engineRoot)
        let document = try WPESceneDocumentParser.parse(data: XCTUnwrap(assets.data("scene.json")), userValues: [:])
        // Kept across runs: the shader cache is keyed by compiler identity.
        let cache = FileManager.default.temporaryDirectory.appending(path: "wpe-parity-workshop-\(workshopID)",
                                                                     directoryHint: .isDirectory)
        let compiler = try WPEParityHelperShaderCompiler.local(workDirectory: cache.appending(path: "shaderc"))
        let driver = try WPEParitySceneDriver(device: XCTUnwrap(MTLCreateSystemDefaultDevice()))
        let host = WPEParitySceneScript.Host(
            userPropertiesJSON: WPEParitySceneScript.userPropertiesJSON(projectRoot: folder, values: [:])
        )
        try await driver.load(document: document, assets: assets, settings: WPEParityProgramSettings(),
                              drawableSize: CGSize(width: Self.width, height: Self.height),
                              pixelFormat: .bgra8Unorm_srgb, compiler: compiler,
                              diskCache: WPEParityShaderDiskCache(cachesURL: cache.appending(path: "shaders")),
                              workshopID: workshopID, scriptHost: host, particleSeed: 1)
        XCTAssertNil(driver.loadDiagnostics)
        return driver
    }

    private func presentFrames(_ driver: WPEParitySceneDriver, count: Int, label: String) async throws {
        let layer = CAMetalLayer()
        layer.device = try XCTUnwrap(driver.renderer).backbuffer.device
        layer.pixelFormat = .bgra8Unorm_srgb
        layer.drawableSize = CGSize(width: Self.width, height: Self.height)
        for frame in 1 ... count {
            let command = try XCTUnwrap(driver.renderAndPresentFrame(layer: layer, timestamp: 100 + Double(frame) / 60,
                                                                     pointer: SIMD2(0.5, 0.5)),
                                        "\(label) frame \(frame) was not presented")
            await command.completed()
            XCTAssertNil(command.error, "\(label) frame \(frame)")
        }
    }

    private func sceneDraws(_ renderer: WPEParityFrameRenderer,
                            objectID: String) -> [(operation: Int, draw: WPEParitySceneDraw)] {
        renderer.frames[0].draws.compactMap { operation, draw in
            guard case let .scene(scene) = draw, scene.objectID == objectID else { return nil }
            return (operation, scene)
        }
    }

    /// Two runs without aliasing must already agree, or a difference with it says nothing about aliasing.
    func testRenderTargetAliasingKeepsEveryBackbufferWithinGPUNoiseOver120Frames() async throws {
        for sceneID in ["3509243656", "3815666789"] {
            var runs: [(renderer: WPEParityFrameRenderer, device: MTLDevice, queue: MTLCommandQueue)] = []
            for aliasing in [false, false, true] {
                var settings = Self.settings
                settings.renderTargetAliasing = aliasing
                let (_, renderer, device, queue) = try await makeRenderer(sceneID, settings: settings)
                runs.append((renderer, device, queue))
            }
            let format = runs[0].renderer.backbuffer.pixelFormat
            var repeated = BackbufferDifference(format: format), aliased = BackbufferDifference(format: format)
            for frame in 1 ... 120 {
                var pixels: [[UInt8]] = []
                for (index, run) in runs.enumerated() {
                    try await renderFrame(run.renderer, label: "scene \(sceneID) run \(index) frame \(frame)")
                    try pixels.append(readBack(run.renderer.backbuffer, device: run.device, queue: run.queue))
                }
                repeated.keepWorse(BackbufferDifference(pixels[0], pixels[1], format: format, frame: frame))
                aliased.keepWorse(BackbufferDifference(pixels[0], pixels[2], format: format, frame: frame))
            }
            print("scene \(sceneID): repeat \(repeated); aliasing \(aliased)")
            guard repeated.isWithinGPUNoise else {
                return XCTFail("scene \(sceneID): two runs without aliasing differ beyond GPU noise: \(repeated)")
            }
            print("scene \(sceneID): aliased \(runs[2].renderer.aliasedRenderTargets.sorted())")
            XCTAssertFalse(runs[2].renderer.aliasedRenderTargets.isEmpty, "scene \(sceneID) aliases nothing")
            XCTAssertTrue(aliased.isWithinGPUNoise, "scene \(sceneID): aliasing changes the backbuffer: \(aliased)")
        }
    }

    /// Only the capture's settings draw every pass; with others the fixture lacks programs and the graph is smaller.
    func testScene3509243656RenderTargetAliasingSavesTargetMemoryAt4K() async throws {
        var bytes: [Int] = []
        for aliasing in [false, true] {
            var settings = Self.settings
            settings.renderTargetAliasing = aliasing
            let (_, renderer, _, _) = try await makeRenderer("3509243656", settings: settings, width: 3840, height: 2160)
            for frame in 1 ... 3 {
                try await renderFrame(renderer, label: "scene 3509243656 4K aliasing \(aliasing) frame \(frame)")
            }
            bytes.append(renderer.heapBytes + renderer.dedicatedTextureBytes)
            print("scene 3509243656 4K aliasing \(aliasing): heap \(renderer.heapBytes) bytes, dedicated textures "
                + "\(renderer.dedicatedTextureBytes) bytes, aliased \(renderer.aliasedRenderTargets.sorted())")
        }
        XCTAssertLessThan(bytes[1], bytes[0])
    }

    private func makeRenderer(
        _ sceneID: String, settings: WPEParityProgramSettings = WPEParityRealSceneTests.settings,
        width: Int = WPEParityRealSceneTests.width, height: Int = WPEParityRealSceneTests.height,
        editGeneral: (inout [String: Any]) -> Void = { _ in }
    ) async throws -> (WPEParityFramePlan, WPEParityFrameRenderer, MTLDevice, MTLCommandQueue) {
        guard let root = TestScratch.externalFixtureURL(pathKey: "WPE_HLSL_CAPTURE_DIR") else {
            throw XCTSkip("Set LIVEWALLPAPER_EXTERNAL_FIXTURES=1 and WPE_HLSL_CAPTURE_DIR=<hlsl-capture directory>")
        }
        let wpeAssets = try WPEParityExternalFixtures.engineAssets()
        let sceneDirectory = root.appending(path: "scene-sources/\(sceneID)")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: sceneDirectory.appending(path: "scene.json"))
        ) as? [String: Any])
        var general = json["general"] as? [String: Any] ?? [:]
        editGeneral(&general)
        json["general"] = general
        let document = try WPESceneDocumentParser.parse(
            data: JSONSerialization.data(withJSONObject: json), userValues: [:]
        )
        // The capture's wpeassets/ holds only shaders; util materials come from the WPE install.
        let assets = WPEParityProgramAssets(sceneDirectory: sceneDirectory,
                                            assetRoots: [root.appending(path: "wpeassets"), wpeAssets])
        let plan = try WPEParityFramePlan(document: document, assets: assets, settings: settings,
                                          width: width, height: height)

        let cache = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: cache) }
        let geometryCompiler = try WPEParityHelperShaderCompiler.local(workDirectory: cache.appending(path: "shaderc"))
        let store = try WPEParityShaderStore(
            compiler: WPEParityFixtureShaderCompiler(directory: root, programs: plan.loadPrograms,
                                                     geometryCompiler: geometryCompiler,
                                                     uncapturedUtilityPrograms: WPEParityFixtureShaderCompiler.utilityPrograms(in: plan)),
            diskCache: WPEParityShaderDiskCache(cachesURL: cache)
        )
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let renderer = try await WPEParityFrameRenderer(
            plan: plan, device: device, queue: queue,
            shaders: WPEParityFrameShaderSource(store: store, compilerIdentity: "hlsl-capture-2026-10-12",
                                                bindingABIVersion: 1),
            particleSeed: 1
        )
        return (plan, renderer, device, queue)
    }

    private func renderFrame(_ renderer: WPEParityFrameRenderer, label: String) async throws {
        guard case let .committed(commandBuffer) = try renderer.encodeFrame(elapsed: 1.0 / 60) else {
            return XCTFail("\(label) was skipped")
        }
        await commandBuffer.completed()
        XCTAssertNil(commandBuffer.error, label)
        let milliseconds = (commandBuffer.gpuEndTime - commandBuffer.gpuStartTime) * 1000
        print("\(label): GPU \(String(format: "%.3f", milliseconds)) ms")
    }

    private func readBack(_ texture: MTLTexture, device: MTLDevice, queue: MTLCommandQueue) throws -> [UInt8] {
        // Raw texel bytes; an HDR backbuffer is rgba16Float, 8 bytes a pixel.
        let bytesPerRow = texture.width * (texture.pixelFormat == .rgba16Float ? 8 : 4)
        let length = bytesPerRow * texture.height
        let buffer = try XCTUnwrap(device.makeBuffer(length: length, options: .storageModeShared))
        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        let blit = try XCTUnwrap(commandBuffer.makeBlitCommandEncoder())
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1), to: buffer,
                  destinationOffset: 0, destinationBytesPerRow: bytesPerRow, destinationBytesPerImage: length)
        blit.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        XCTAssertNil(commandBuffer.error)
        return Array(UnsafeRawBufferPointer(start: buffer.contents(), count: length))
    }
}

/// The worst frame's difference between two runs' backbuffers, rgba16Float or 8-bit unorm.
private struct BackbufferDifference: CustomStringConvertible {
    // GPU noise of the particle geometry emulation under load: up to 277 pixels in one frame, a few half ulps each.
    // 16 half ulps near 0.8 is about 2/255, hence 2 steps for 8-bit unorm.
    static let halfULPTolerance = 16
    static let unormStepTolerance = 2
    static let pixelLimit = 1024

    var frame = 0
    /// Half ulps for rgba16Float, unorm steps otherwise.
    let stepTolerance: Int
    /// Pixels with any channel differing at all.
    var changedPixels = 0
    /// Pixels with a channel more than `stepTolerance` representable steps off.
    var pixelsBeyondTolerance = 0
    var maxSteps = 0
    var differingFrames = 0

    var isWithinGPUNoise: Bool {
        pixelsBeyondTolerance <= Self.pixelLimit
    }

    var description: String {
        "\(differingFrames) frames differ, worst frame \(frame): \(pixelsBeyondTolerance) pixels beyond "
            + "\(stepTolerance) steps (limit \(Self.pixelLimit)), \(changedPixels) changed, max \(maxSteps) steps"
    }

    init(format: MTLPixelFormat) {
        stepTolerance = format == .rgba16Float ? Self.halfULPTolerance : Self.unormStepTolerance
    }

    init(_ lhs: [UInt8], _ rhs: [UInt8], format: MTLPixelFormat, frame: Int) {
        self.init(format: format)
        self.frame = frame
        let half = format == .rgba16Float
        lhs.withUnsafeBytes { a in
            rhs.withUnsafeBytes { b in
                guard memcmp(a.baseAddress!, b.baseAddress!, min(a.count, b.count)) != 0 else { return }
                let wide = (a.bindMemory(to: UInt64.self), b.bindMemory(to: UInt64.self))
                let narrow = (a.bindMemory(to: UInt32.self), b.bindMemory(to: UInt32.self))
                let halves = (a.bindMemory(to: UInt16.self), b.bindMemory(to: UInt16.self))
                let pixelCount = min(a.count, b.count) / (half ? 8 : 4)
                for pixel in 0 ..< pixelCount {
                    guard half ? wide.0[pixel] != wide.1[pixel] : narrow.0[pixel] != narrow.1[pixel] else { continue }
                    var steps = 0
                    for channel in pixel * 4 ..< pixel * 4 + 4 {
                        steps = max(steps, half ? abs(Self.ordered(halves.0[channel]) - Self.ordered(halves.1[channel]))
                            : abs(Int(a[channel]) - Int(b[channel])))
                    }
                    changedPixels += steps > 0 ? 1 : 0
                    pixelsBeyondTolerance += steps > stepTolerance ? 1 : 0
                    maxSteps = max(maxSteps, steps)
                }
            }
        }
        differingFrames = changedPixels > 0 ? 1 : 0
    }

    mutating func keepWorse(_ other: Self) {
        let frames = differingFrames + other.differingFrames
        if (other.pixelsBeyondTolerance, other.maxSteps, other.changedPixels)
            > (pixelsBeyondTolerance, maxSteps, changedPixels) {
            self = other
        }
        differingFrames = frames
    }

    /// Half-float bits mapped to integers that are consecutive across adjacent representable values.
    private static func ordered(_ bits: UInt16) -> Int {
        bits & 0x8000 == 0 ? Int(bits) : -Int(bits & 0x7FFF)
    }
}

#endif
