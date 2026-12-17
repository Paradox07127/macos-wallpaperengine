#if !LITE_BUILD && DEBUG
import Foundation
@testable import LiveWallpaper
import LiveWallpaperProWPE
import Metal
import simd
import XCTest

final class WPEParityModelSceneTests: XCTestCase {
    private static let sceneID = "3437487219"
    private static let width = 1920
    private static let height = 1080

    private var scratch: URL!

    override func setUp() {
        super.setUp()
        scratch = FileManager.default.temporaryDirectory.appending(path: "parity-model-\(UUID().uuidString)",
                                                                   directoryHint: .isDirectory)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: scratch)
        super.tearDown()
    }

    func testModelSubMeshesExecuteAndDrawInsideTheirBounds() async throws {
        let plan = try makePlan()
        let compiler = try makeCompiler()
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let store = WPEParityShaderStore(compiler: compiler, diskCache: WPEParityShaderDiskCache(
            cachesURL: scratch.appending(path: "shader-cache", directoryHint: .isDirectory)
        ))
        let renderer = try await WPEParityFrameRenderer(
            plan: plan, device: device, queue: queue,
            shaders: WPEParityFrameShaderSource(store: store, compilerIdentity: compiler.compilerIdentity,
                                                bindingABIVersion: 1)
        )
        let models = plan.frames[0].draws.compactMap { index, draw -> (Int, WPEParitySceneDraw)? in
            guard case let .scene(scene) = draw, scene.geometry == .modelMesh else { return nil }
            return (index, scene)
        }.sorted { $0.0 < $1.0 }
        XCTAssertEqual(models.map(\.1.pass.rawValue), ["112/mesh0", "114/mesh0"])
        for (index, draw) in models {
            XCTAssertNil(renderer.skipped[index], "\(draw.pass.rawValue): \(String(describing: renderer.skipped[index]))")
        }
        for (index, skip) in renderer.skipped.sorted(by: { $0.key < $1.key }) {
            print("scene \(Self.sceneID) operation \(index) skipped: \(skip)")
        }

        guard case let .committed(commandBuffer) = try renderer.encodeFrame(elapsed: 0) else {
            return XCTFail("frame 0 was skipped")
        }
        await commandBuffer.completed()
        XCTAssertNil(commandBuffer.error)
        XCTAssertEqual([renderer.backbuffer.width, renderer.backbuffer.height], [Self.width, Self.height])
        let pixels = try readBack(renderer.backbuffer, device: device, queue: queue)

        let (index, earth) = models[0]
        let bounds = try XCTUnwrap(plan.scene.models[earth.objectID]?.meshes[0].bounds)
        let mvp = try XCTUnwrap(renderer.uniforms(index)).matrices.modelViewProjection
        var low = SIMD2<Float>(repeating: .infinity)
        var high = -low
        for corner in 0 ..< 8 {
            let point = SIMD3(corner & 1 == 0 ? bounds.minimum.x : bounds.maximum.x,
                              corner & 2 == 0 ? bounds.minimum.y : bounds.maximum.y,
                              corner & 4 == 0 ? bounds.minimum.z : bounds.maximum.z)
            let clip = mvp * SIMD4(point, 1)
            let ndc = SIMD2(clip.x, clip.y) / clip.w
            let pixel = SIMD2((ndc.x + 1) / 2 * Float(Self.width), (1 - ndc.y) / 2 * Float(Self.height))
            low = simd_min(low, pixel)
            high = simd_max(high, pixel)
        }
        let size = SIMD2(Float(Self.width), Float(Self.height))
        let lower = SIMD2<Int>(simd_clamp(low, .zero, size), rounding: .down)
        let upper = SIMD2<Int>(simd_clamp(high, .zero, size), rounding: .up)
        print("scene \(Self.sceneID): Earth projects to \(low) – \(high)")
        XCTAssertTrue(lower.x < upper.x && lower.y < upper.y, "Earth bounds \(low) \(high) are off screen")
        let lit = (lower.y ..< max(lower.y, upper.y)).reduce(0) { count, row in
            count + (lower.x ..< max(lower.x, upper.x)).count { column in
                let offset = (row * Self.width + column) * 4
                return pixels[offset ..< offset + 3].contains { $0 > 0 }
            }
        }
        XCTAssertGreaterThan(lit, 0, "nothing drawn inside the Earth's projected bounds")
    }

    func testPerspectiveScenesEncodeThreeFrames() async throws {
        try WPEParityExternalFixtures.requireOptIn()
        let compiler = try makeCompiler()
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let queue = try XCTUnwrap(device.makeCommandQueue())
        for sceneID in ["3509243656", "3470948192", "3589454154"] {
            let plan = try makePlan(sceneID: sceneID)
            XCTAssertNotNil(plan.layout.frames.first, sceneID)
            let store = WPEParityShaderStore(compiler: compiler, diskCache: WPEParityShaderDiskCache(
                cachesURL: scratch.appending(path: "shader-cache", directoryHint: .isDirectory)
            ))
            let renderer = try await WPEParityFrameRenderer(
                plan: plan, device: device, queue: queue,
                shaders: WPEParityFrameShaderSource(store: store, compilerIdentity: compiler.compilerIdentity,
                                                    bindingABIVersion: 1)
            )
            for frame in 0 ..< 3 {
                guard case let .committed(commandBuffer) = try renderer.encodeFrame(elapsed: Double(frame) / 30)
                else { XCTFail("scene \(sceneID) frame \(frame) was skipped"); continue }
                await commandBuffer.completed()
                XCTAssertNil(commandBuffer.error, "scene \(sceneID) frame \(frame)")
            }
        }
    }

    func testDirectModelWithBonesDrawsItsAnimatedSkinAndHoldsItsPoseWhileHidden() async throws {
        let (plan, renderer) = try await makeRig(bones: [(simulation: 0, parent: .max)], objects: 2)
        let skinned = plan.frames[0].draws.values.compactMap { draw -> WPEParitySceneDraw? in
            guard case let .scene(scene) = draw, scene.geometry == .modelMesh else { return nil }
            return scene
        }
        XCTAssertEqual(skinned.map(\.source?.combos), [["SKINNING": 1, "BONECOUNT": 16], ["SKINNING": 1, "BONECOUNT": 16]])
        XCTAssertTrue(renderer.skipped.isEmpty, "\(renderer.skipped)")
        var held: Float = 0
        for frame in 1 ... 12 {
            if frame == 5 {
                held = try XCTUnwrap(renderer.instance.puppets["3"]?.boneWorld[0].columns.3.x)
                renderer.instance.state.set(.visible, of: "3", to: .zero)
            }
            guard case let .committed(buffer) = try renderer.encodeFrame(elapsed: 1.0 / 30) else {
                return XCTFail("frame \(frame) was skipped")
            }
            await buffer.completed()
            XCTAssertNil(buffer.error, "frame \(frame)")
        }
        let moved = try XCTUnwrap(renderer.instance.puppets["2"]?.boneWorld[0].columns.3.x)
        XCTAssertGreaterThan(moved, 5)
        XCTAssertGreaterThan(held, 0)
        XCTAssertEqual(renderer.instance.puppets["3"]?.boneWorld[0].columns.3.x, held,
                       "a hidden direct model advanced its animation")
        let pixels = try readBack(renderer.backbuffer, device: renderer.device, queue: renderer.queue)
        func lit(_ column: Int) -> Bool {
            let offset = (32 * 64 + column) * 4
            return pixels[offset ..< offset + 3].contains { $0 > 0 }
        }
        let row = (0 ..< 64).filter(lit)
        XCTAssertTrue(lit(32 + Int(moved)), "the skinned model did not draw where its bone moved it: lit columns \(row)")
        XCTAssertFalse(lit(29), "the model drew its bind pose while its skeleton played: lit columns \(row)")
    }

    func testDirectModelWithMoreBonesThanTheShaderDeclaresUploadsTheFirstOnes() async throws {
        let bones = [(simulation: UInt32(0), parent: UInt32.max)] + Array(repeating: (simulation: 0, parent: 0), count: 129)
        let (plan, renderer) = try await makeRig(bones: bones, objects: 1)
        let draw = plan.frames[0].draws.values.compactMap { draw -> WPEParitySceneDraw? in
            guard case let .scene(scene) = draw, scene.geometry == .modelMesh else { return nil }
            return scene
        }.first
        XCTAssertEqual(draw?.source?.combos, ["SKINNING": 1, "BONECOUNT": 128])
        XCTAssertTrue(renderer.skipped.isEmpty, "\(renderer.skipped)")
        for frame in 1 ... 8 {
            guard case let .committed(buffer) = try renderer.encodeFrame(elapsed: 1.0 / 30) else {
                return XCTFail("frame \(frame) was skipped")
            }
            await buffer.completed()
            XCTAssertNil(buffer.error, "frame \(frame)")
        }
        let moved = try XCTUnwrap(renderer.instance.puppets["2"]?.boneWorld[0].columns.3.x)
        let pixels = try readBack(renderer.backbuffer, device: renderer.device, queue: renderer.queue)
        let offset = (32 * 64 + 32 + Int(moved)) * 4
        XCTAssertTrue(pixels[offset ..< offset + 3].contains { $0 > 0 },
                      "the 130-bone model did not draw where its first bone moved it")
    }

    func testDirectModelComposesAnIKDrivenBoneFromItsParentInsteadOfHoldingIt() async throws {
        let (_, renderer) = try await makeRig(bones: [(simulation: 0, parent: .max), (simulation: 2, parent: 0)], objects: 1)
        for frame in 1 ... 8 {
            guard case let .committed(buffer) = try renderer.encodeFrame(elapsed: 1.0 / 30) else {
                return XCTFail("frame \(frame) was skipped")
            }
            await buffer.completed()
        }
        let worlds = try XCTUnwrap(renderer.instance.puppets["2"]?.boneWorld)
        XCTAssertGreaterThan(worlds[0].columns.3.x, 1)
        XCTAssertEqual(worlds[1].columns.3.x, worlds[0].columns.3.x, accuracy: 1e-4,
                       "the direct model ran the puppet IK pass and held its IK-driven bone at rest")
    }

    func testAHiddenGroupHoldsItsDirectModelsPose() async throws {
        let (_, renderer) = try await makeRig(bones: [(simulation: 0, parent: .max)], objects: 2,
                                              extraObjects: [["id": 9, "origin": "0 0 0"]], modelFields: [3: ["parent": 9]])
        var held: Float = 0
        for frame in 1 ... 12 {
            if frame == 5 {
                held = try XCTUnwrap(renderer.instance.puppets["3"]?.boneWorld[0].columns.3.x)
                renderer.instance.state.set(.visible, of: "9", to: .zero)
            }
            guard case let .committed(buffer) = try renderer.encodeFrame(elapsed: 1.0 / 30) else {
                return XCTFail("frame \(frame) was skipped")
            }
            await buffer.completed()
        }
        XCTAssertGreaterThan(held, 0)
        XCTAssertGreaterThan(try XCTUnwrap(renderer.instance.puppets["2"]?.boneWorld[0].columns.3.x), held)
        XCTAssertEqual(renderer.instance.puppets["3"]?.boneWorld[0].columns.3.x, held,
                       "a direct model under a hidden group advanced its animation")
    }

    func testAHiddenDirectModelStopsApplyingItsLastRootMotion() async throws {
        let (_, renderer) = try await makeRig(bones: [(simulation: 0, parent: .max)], objects: 1, animationFlags: 0x800,
                                              modelFields: [2: ["rootmotion": true]])
        var held: SIMD4<Float>?
        for frame in 1 ... 8 {
            if frame == 5 {
                held = renderer.instance.state.value(.origin, of: "2")
                renderer.instance.state.set(.visible, of: "2", to: .zero)
            }
            guard case let .committed(buffer) = try renderer.encodeFrame(elapsed: 1.0 / 30) else {
                return XCTFail("frame \(frame) was skipped")
            }
            await buffer.completed()
        }
        let moved = try XCTUnwrap(held)
        XCTAssertGreaterThan(moved.x, 32, "root motion never moved the visible model")
        XCTAssertEqual(renderer.instance.state.value(.origin, of: "2"), moved,
                       "a hidden direct model kept applying the root motion of its last visible frame")
    }

    func testADirectModelBlendIndexPastItsDeclaredBonesSkipsTheDraw() async throws {
        let (plan, renderer) = try await makeRig(bones: [(simulation: 0, parent: .max)], objects: 1, blendIndex: 200)
        let index = try XCTUnwrap(plan.frames[0].draws.first { _, draw in
            guard case let .scene(scene) = draw else { return false }
            return scene.geometry == .modelMesh
        }?.key)
        XCTAssertNotNil(renderer.skipped[index], "the model drew with a blend index past g_Bones[16]")
    }

    func testASkinnedSingleMaterialModelWatchesItsUserConstantIncrementally() async throws {
        let (plan, _) = try await makeRig(bones: [(simulation: 0, parent: .max)], objects: 1,
                                          passFields: ["constantshadervalues": ["alpha": ["user": "fade", "value": 1]]])
        XCTAssertEqual(WPEParityUserProperties.bindings(scene: plan.scene)["fade"]?.map(\.action), [.incremental],
                       "the model's one material was counted twice and its watch reloads the scene")
    }

    private func makeRig(bones: [(simulation: UInt32, parent: UInt32)], objects: Int, animationFlags: UInt32 = 0,
                         blendIndex: UInt32 = 0, extraObjects: [[String: Any]] = [],
                         modelFields: [Int: [String: Any]] = [:], passFields: [String: Any] = [:]) async throws
        -> (WPEParityFramePlan, WPEParityFrameRenderer) {
        var mdl = Data("MDLV0016".utf8)
        func words(_ values: [UInt32]) {
            for value in values {
                withUnsafeBytes(of: value.littleEndian) { mdl.append(contentsOf: $0) }
            }
        }
        func floats(_ values: [Float]) {
            words(values.map(\.bitPattern))
        }
        func string(_ value: String) {
            mdl.append(contentsOf: value.utf8)
            mdl.append(0)
        }
        func end(at offset: Int) {
            withUnsafeBytes(of: UInt32(mdl.count).littleEndian) { mdl.replaceSubrange(offset ..< offset + 4, with: $0) }
        }
        let identity: [Float] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
        words([0x0F00])
        mdl.append(0)
        words([1, 1])
        string("materials/rig.json")
        words([0, 0x0180_000F])
        let corners: [(Float, Float, Float, Float)] = [(-4, -4, 0, 1), (4, -4, 1, 1), (-4, 4, 0, 0), (4, 4, 1, 0)]
        words([UInt32(corners.count * 20 * 4)])
        for (x, y, u, v) in corners {
            floats([x, y, 0, 0, 0, 1, 1, 0, 0, 1])
            words([blendIndex, 0, 0, 0])
            floats([1, 0, 0, 0, u, v])
        }
        words([12])
        for index: UInt16 in [0, 1, 2, 2, 1, 3] {
            withUnsafeBytes(of: index.littleEndian) { mdl.append(contentsOf: $0) }
        }
        string("MDLS0002")
        let skeletonEnd = mdl.count
        words([0, UInt32(bones.count)])
        for (index, bone) in bones.enumerated() {
            string("b\(index)")
            words([bone.simulation, bone.parent, 64])
            floats(identity)
            string("")
        }
        mdl.append(contentsOf: [0, 0, 0])
        words([0])
        mdl.append(contentsOf: [0, 0, 0, 0, 1])
        for _ in bones {
            floats([1, 1, 1] + identity)
        }
        end(at: skeletonEnd)
        string("MDLA0003")
        let animationEnd = mdl.count
        words([0, 1])
        words([7, 0])
        string("a7")
        string("loop")
        floats([2])
        words([1, animationFlags, 1])
        words([0, 72])
        for x: Float in [0, 8] {
            floats([x, 0, 0, 0, 0, 0, 1, 1, 1])
        }
        if animationFlags & 0x1F800 != 0 {
            words([0])
        }
        words([0])
        mdl.append(1)
        words([0, 8])
        floats([1, 1])
        words([0])
        end(at: animationEnd)
        return try await makeRenderer(mdl: mdl, objects: objects, extraObjects: extraObjects, modelFields: modelFields,
                                      passFields: passFields)
    }

    func testDirectModelMorphsEachMeshByItsOwnAnimatedWeight() async throws {
        var mdl = Data("MDLV0016".utf8)
        func words(_ values: [UInt32]) {
            for value in values {
                withUnsafeBytes(of: value.littleEndian) { mdl.append(contentsOf: $0) }
            }
        }
        func shorts(_ values: [Int16]) {
            for value in values {
                withUnsafeBytes(of: value.littleEndian) { mdl.append(contentsOf: $0) }
            }
        }
        func floats(_ values: [Float]) {
            words(values.map(\.bitPattern))
        }
        func string(_ value: String) {
            mdl.append(contentsOf: value.utf8)
            mdl.append(0)
        }
        func end(at offset: Int) {
            withUnsafeBytes(of: UInt32(mdl.count).littleEndian) { mdl.replaceSubrange(offset ..< offset + 4, with: $0) }
        }
        let identity: [Float] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
        let meshFlags: [UInt32] = [0, 0x400]
        words([0x0F00])
        mdl.append(0)
        words([1, 2])
        for (flags, low) in zip(meshFlags, [Float(4), -12]) {
            string("materials/rig.json")
            words([flags, 0x0180_000F])
            words([4 * 20 * 4])
            for (x, y) in [(Float(-4), low), (4, low), (-4, low + 8), (4, low + 8)] {
                floats([x, y, 0, 0, 0, 1, 1, 0, 0, 1])
                words([0, 0, 0, 0])
                floats([1, 0, 0, 0, 0, 0])
            }
            words([12])
            shorts([0, 1, 2, 2, 1, 3])
        }
        string("MDLS0002")
        let skeletonEnd = mdl.count
        words([0, 1])
        string("b0")
        words([0, .max, 64])
        floats(identity)
        string("")
        mdl.append(contentsOf: [0, 0, 0])
        words([0])
        mdl.append(contentsOf: [0, 0, 0, 0, 1])
        floats([1, 1, 1] + identity)
        end(at: skeletonEnd)
        string("MDLA0004")
        let animationEnd = mdl.count
        words([0, 1])
        words([7, 0])
        string("a7")
        string("loop")
        floats([2])
        words([1, 0, 1])
        words([0, 72])
        for _ in 0 ..< 2 {
            floats([0, 0, 0, 0, 0, 0, 1, 1, 1])
        }
        words([0])
        mdl.append(1)
        words([0, 8])
        floats([1, 1])
        mdl.append(1)
        for weight: Float in [1, 0.5] {
            words([1])
            floats([0])
            shorts([1, 0])
            words([8])
            floats([weight, weight])
        }
        words([0])
        end(at: animationEnd)
        string("MDMP0001")
        let morphEnd = mdl.count
        words([0])
        for flags in meshFlags {
            shorts([1])
            floats([16])
            words([4, 0, 0])
            string("shift")
            words([24])
            shorts([32767, 0, 0, 32767, 0, 0, 32767, 0, 0, 32767, 0, 0])
            if flags & 0x400 != 0 {
                words([24])
                shorts(Array(repeating: 0, count: 12))
            }
        }
        end(at: morphEnd)
        let (plan, renderer) = try await makeRenderer(mdl: mdl, objects: 1)
        let combos = plan.frames[0].draws.sorted { $0.key < $1.key }.compactMap { _, draw -> [String: Int]? in
            guard case let .scene(scene) = draw, scene.geometry == .modelMesh else { return nil }
            return scene.source?.combos
        }
        XCTAssertEqual(combos, [["SKINNING": 1, "BONECOUNT": 16, "MORPHING": 1],
                                ["SKINNING": 1, "BONECOUNT": 16, "MORPHING": 1, "MORPHING_NORMALS": 1]])
        XCTAssertTrue(renderer.skipped.isEmpty, "\(renderer.skipped)")
        for frame in 1 ... 2 {
            guard case let .committed(buffer) = try renderer.encodeFrame(elapsed: 1.0 / 30) else {
                return XCTFail("frame \(frame) was skipped")
            }
            await buffer.completed()
            XCTAssertNil(buffer.error, "frame \(frame)")
        }
        let pixels = try readBack(renderer.backbuffer, device: renderer.device, queue: renderer.queue)
        func lit(_ row: Int) -> [Int] {
            (0 ..< 64).filter { column in
                let offset = (row * 64 + column) * 4
                return pixels[offset ..< offset + 3].contains { $0 > 0 }
            }
        }
        XCTAssertEqual(lit(24), Array(44 ..< 52), "mesh 0 did not move by its full-weight target")
        XCTAssertEqual(lit(40), Array(36 ..< 44), "mesh 1 did not move by its own half-weight target")
    }

    private func makeRenderer(mdl: Data, objects: Int, extraObjects: [[String: Any]] = [],
                              modelFields: [Int: [String: Any]] = [:],
                              passFields: [String: Any] = [:]) async throws -> (WPEParityFramePlan, WPEParityFrameRenderer) {
        let pass: [String: Any] = [
            "shader": "generic4", "blending": "normal", "textures": ["util/white"], "cullmode": "nocull",
            "combos": ["LIGHTING": 0, "FOG": 0, "REFLECTION": 0],
        ]
        let material: [String: Any] = ["passes": [pass.merging(passFields) { $1 }]]
        let url = scratch.appending(path: "materials/rig.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: material).write(to: url)
        try FileManager.default.createDirectory(at: scratch.appending(path: "models"), withIntermediateDirectories: true)
        try mdl.write(to: scratch.appending(path: "models/rig.mdl"))
        let layers: [[String: Any]] = [["id": 10, "animation": 7, "rate": 1, "blend": 1]]
        let document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: [
            "camera": ["center": "0 0 -1", "eye": "0 0 0", "up": "0 1 0"],
            "general": ["orthogonalprojection": ["width": 64, "height": 64], "bloom": false, "clearcolor": "0 0 0"],
            "objects": extraObjects + (0 ..< objects).map { index in
                ["id": 2 + index, "image": "models/rig.mdl", "origin": "32 32 0", "animationlayers": layers]
                    .merging(modelFields[2 + index] ?? [:]) { $1 }
            },
        ]), userValues: [:])
        let assets = try WPEParityProgramAssets(sources: [.directory(scratch),
                                                          .engine(.directory(WPEParityExternalFixtures.engineAssets()))])
        let plan = try WPEParityFramePlan(document: document, assets: assets, settings: .init(bloom: false), width: 64, height: 64)
        let compiler = try makeCompiler()
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let store = WPEParityShaderStore(compiler: compiler, diskCache: WPEParityShaderDiskCache(
            cachesURL: scratch.appending(path: "shader-cache", directoryHint: .isDirectory)
        ))
        let renderer = try await WPEParityFrameRenderer(
            plan: plan, device: device, queue: XCTUnwrap(device.makeCommandQueue()),
            shaders: WPEParityFrameShaderSource(store: store, compilerIdentity: compiler.compilerIdentity,
                                                bindingABIVersion: 1)
        )
        return (plan, renderer)
    }

    private func makeCompiler() throws -> WPEParityHelperShaderCompiler {
        try WPEParityExternalFixtures.compiler(at: scratch.appending(path: "shaderc"))
    }

    private func makePlan(sceneID: String = WPEParityModelSceneTests.sceneID) throws -> WPEParityFramePlan {
        let (_, assets) = try WPEParityExternalFixtures.workshop(sceneID)
        let document = try WPESceneDocumentParser.parse(
            data: XCTUnwrap(assets.data("scene.json")), userValues: [:]
        )
        return try WPEParityFramePlan(document: document, assets: assets, settings: WPEParityProgramSettings(),
                                      width: Self.width, height: Self.height)
    }

    private func readBack(_ texture: MTLTexture, device: MTLDevice, queue: MTLCommandQueue) throws -> [UInt8] {
        XCTAssertEqual(texture.pixelFormat, .rgba8Unorm)
        let bytesPerRow = texture.width * 4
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

#endif
