import Foundation
@testable import LiveWallpaperProWPE
import simd
import Testing

private typealias F = ParitySceneFixtures
private typealias R = WPEParitySceneResource
private typealias V = WPEParityVolumetrics

struct ParitySceneVolumetricLightParsingTests {
    private static func document(_ light: String) throws -> WPESceneDocument {
        try ParityCameraFixture.document(json: """
        {"camera":{"eye":"0 0 0","center":"0 0 -1","up":"0 1 0"},"general":{},"objects":[\(light)]}
        """)
    }

    @Test func absentKeysTakeTheLightConstructorDefaults() throws {
        let light = try #require(Self.document(#"{"id":1,"light":"lpoint"}"#).lightObjects.first)
        #expect(light.radius == 1)
        #expect(light.exponent == 2)
        #expect([light.innerConeDegrees, light.outerConeDegrees] == [20, 30])
        #expect(light.density == 2)
        #expect(light.volumetricsScattering == 0.5)
        #expect(light.volumetricsExponent == 1)
        #expect(light.distance == 100)
        #expect(light.cascadeDistances == SIMD3(3, 10, 100))
        #expect(light.lightSourceSize == 0)
        #expect(light.penumbra == 1)
        #expect(light.intensity == 0)
        #expect(light.color == .zero)
        #expect(!light.castVolumetrics)
    }

    @Test func authoredVolumetricKeysAreRead() throws {
        let light = try #require(Self.document("""
        {"id":1,"light":"lspot","castvolumetrics":true,"density":4,"volumetricsscattering":0.75,
         "volumetricsexponent":3,"distance":40,"lightsourcesize":0.5,"penumbra":2}
        """).lightObjects.first)
        #expect(light.castVolumetrics)
        #expect(light.density == 4)
        #expect(light.volumetricsScattering == 0.75)
        #expect(light.volumetricsExponent == 3)
        #expect(light.distance == 40)
        #expect(light.lightSourceSize == 0.5)
        #expect(light.penumbra == 2)
    }

    @Test func onlyCastingLightsBecomeVolumetricAndQualityZeroKeepsNone() throws {
        let document = try Self.document("""
        {"id":1,"light":"lpoint","castvolumetrics":true,"castshadow":true},
        {"id":2,"light":"lspot","castvolumetrics":true},{"id":3,"light":"ldirectional","castvolumetrics":true},
        {"id":4,"light":"lpoint"},{"id":5,"light":"ltube","castvolumetrics":true}
        """)
        func scene(volumetrics: Int32, shadows: Int32 = 3) -> WPEParitySceneDescription {
            WPEParityProgramScene(document: document,
                                  assets: WPEParityProgramAssets(sceneDirectory: URL(fileURLWithPath: "/nonexistent"),
                                                                 assetRoots: []),
                                  settings: WPEParityProgramSettings(shadowQuality: shadows,
                                                                     volumetricsQuality: volumetrics)).scene
        }
        #expect(scene(volumetrics: 0).volumetricLights.isEmpty)
        let lights = scene(volumetrics: 3).volumetricLights
        #expect(lights.map(\.id) == ["1", "2", "3"])
        #expect(lights.map(\.shape) == [.sphere, .cone, nil])
        #expect(lights.map(\.sortKey) == [0, 1, 2])
        #expect(lights[0].combos == ["QUALITY": 3, "POINTLIGHT": 1, "LIGHTS_SHADOW_MAPPING_QUALITY": 3, "SHADOW": 1])
        #expect(lights[1].combos == ["QUALITY": 3])
        #expect(lights[2].combos == ["QUALITY": 3])
        #expect(scene(volumetrics: 2, shadows: 0).volumetricLights[0].combos
            == ["QUALITY": 2, "POINTLIGHT": 1, "LIGHTS_SHADOW_MAPPING_QUALITY": 0])
    }
}

struct ParitySceneVolumetricGeometryTests {
    @Test func buffersDivideTheViewportByEightUpToMediumAndFourAbove() {
        #expect(V.bufferSize(viewport: SIMD2(1920, 1080), quality: 1) == SIMD2(240, 135))
        #expect(V.bufferSize(viewport: SIMD2(1920, 1080), quality: 2) == SIMD2(240, 135))
        #expect(V.bufferSize(viewport: SIMD2(1920, 1080), quality: 3) == SIMD2(480, 270))
        #expect(V.bufferSize(viewport: SIMD2(1920, 1080), quality: 4) == SIMD2(480, 270))
        #expect(V.bufferSize(viewport: SIMD2(12, 7), quality: 2) == SIMD2(2, 2))
    }

    @Test func blurFollowsTheQuality() {
        #expect([1, 2, 3, 4].map { V.blur(quality: $0) } == [.separable, .separable, .none, .depthAware])
    }

    @Test func lightVolumesHaveTheNativeVertexCounts() {
        let expected: [(V.Shape, Int, Int)] = [(.sphere, 2 + 23 * 25, 22 * 24 * 6 + 24 * 6), (.cone, 2 + 32 * 4, 32 * 12),
                                               (.box, 8, 36)]
        for (shape, vertices, indices) in expected {
            let mesh = V.mesh(shape)
            #expect(mesh.positions.count == vertices, "\(shape)")
            #expect(mesh.indices.count == indices, "\(shape)")
            #expect(mesh.indices.allSatisfy { Int($0) < vertices }, "\(shape)")
        }
        let sphere = V.mesh(.sphere).positions
        #expect(sphere.allSatisfy { abs(simd_length($0) - 1) < 1e-5 })
        #expect(sphere[0] == SIMD3(0, 1, 0) && sphere[1] == SIMD3(0, -1, 0))
        let cone = V.mesh(.cone).positions
        #expect(cone[0] == SIMD3(0.5, 0.5, 1) && cone[1] == SIMD3(0.5, 0.5, 0))
        #expect(cone[2...].allSatisfy { abs(simd_length(SIMD2($0.x, $0.y)) - 1) < 1e-5 })
    }

    @Test func everyVolumeFaceWindsOutward() {
        for shape in [V.Shape.sphere, .box] {
            let mesh = V.mesh(shape)
            let centre = mesh.positions.reduce(SIMD3<Float>.zero, +) / Float(mesh.positions.count)
            for triangle in stride(from: 0, to: mesh.indices.count, by: 3) {
                let (a, b, c) = (mesh.positions[Int(mesh.indices[triangle])], mesh.positions[Int(mesh.indices[triangle + 1])],
                                 mesh.positions[Int(mesh.indices[triangle + 2])])
                let normal = simd_cross(b - a, c - a)
                #expect(simd_dot(normal, (a + b + c) / 3 - centre) > 0, "\(shape) triangle \(triangle / 3)")
            }
        }
    }
}

struct ParitySceneVolumetricInsideTests {
    private static let spot = WPEParityShadowLayout.spotProjection(world: matrix_identity_float4x4, radius: 10,
                                                                   outerCone: 30, orthographic: false)

    private static func inside(_ shape: V.Shape, eye: SIMD3<Float>, forward: SIMD3<Float> = SIMD3(1, 0, 0)) -> Bool {
        V.cameraInside(shape, eye: eye, forward: forward, origin: .zero, axis: SIMD4(2, 0, 0, 0), radius: 10,
                       lightViewProjection: spot.projection * spot.view)
    }

    @Test func pointTestsTheEyeMovedForwardByAFifth() {
        func inside(_ z: Float) -> Bool {
            V.cameraInside(.sphere, eye: SIMD3(0, 0, z), forward: SIMD3(0, 0, -1), origin: .zero, axis: .zero, radius: 1,
                           lightViewProjection: matrix_identity_float4x4)
        }
        #expect(inside(1.15))
        #expect(!inside(1.25))
    }

    @Test func spotTestsTheConeAlongTheLightAxis() {
        #expect(Self.inside(.cone, eye: SIMD3(5, 0, 0)))
        #expect(Self.inside(.cone, eye: SIMD3(-0.15, 0, 0)))
        #expect(!Self.inside(.cone, eye: SIMD3(-0.25, 0, 0)))
        #expect(!Self.inside(.cone, eye: SIMD3(9.9, 0, 0)))
        #expect(Self.inside(.cone, eye: SIMD3(5, 2.5, 0), forward: .zero))
        #expect(!Self.inside(.cone, eye: SIMD3(5, 3.2, 0), forward: .zero))
    }

    @Test func cookieTestsTheSixFrustumPlanesWithATenthStep() {
        #expect(Self.inside(.box, eye: SIMD3(5, 0, 0)))
        #expect(Self.inside(.box, eye: SIMD3(-0.04, 0, 0)))
        #expect(!Self.inside(.box, eye: SIMD3(-0.08, 0, 0)))
        #expect(!Self.inside(.box, eye: SIMD3(5, 3.2, 0), forward: .zero))
    }
}

struct ParitySceneVolumetricRenderVarTests {
    private static func light(_ type: WPESceneLightType) -> WPESceneLightObject {
        WPESceneLightObject(id: "1", name: "light", type: type, authoredType: "", origin: .zero, scale: SIMD3(repeating: 1),
                            angles: .zero, color: SIMD3(1, 0.5, 0.25), radius: 10, intensity: 3,
                            innerConeDegrees: 20, outerConeDegrees: 30, density: 2, volumetricsScattering: 0.5,
                            volumetricsExponent: 1.5, distance: 40)
    }

    private static let world = simd_float4x4(columns: (SIMD4(0, 2, 0, 0), SIMD4(-1, 0, 0, 0), SIMD4(0, 0, 1, 0),
                                                       SIMD4(1, 2, 3, 1)))

    @Test func spotVariablesPackConeLightAndScattering() {
        let rect = SIMD4<Float>(0.25, 0.5, 0.125, 0.125)
        let vars = V.renderVars(Self.light(.spot), world: Self.world, state: nil, atlasRect: rect,
                                pointProjection: matrix_identity_float4x4)
        #expect(vars.count == 5)
        #expect(vars[0] == rect)
        #expect(abs(vars[1].x - 9.9) < 1e-5)
        #expect(abs(vars[1].y - cos(20 * Float.pi / 180)) < 1e-6)
        #expect(abs(vars[1].z - cos(30 * Float.pi / 180)) < 1e-6)
        #expect(vars[1].w == 3)
        #expect(vars[2] == SIMD4(1, 2, 3, 2))
        #expect(vars[3] == SIMD4(0, 2, 0, 0))
        #expect(vars[4] == SIMD4(0.5, 0.25, 0.125, 1.5))
    }

    @Test func pointThirdVariableCarriesTheShadowProjectionDepthTerms() {
        let projection = WPEParityShadowLayout.pointProjection(radius: 10, lightSourceSize: 0, quality: 2,
                                                               orthographic: false)
        let vars = V.renderVars(Self.light(.point), world: Self.world, state: nil, atlasRect: .zero,
                                pointProjection: projection)
        #expect(vars[3] == SIMD4(projection.columns.2.z, projection.columns.3.z, projection.columns.2.w,
                                 projection.columns.3.w))
    }

    @Test func directionalVariablesScaleColourByIntensityAndScattering() {
        #expect(V.directionalRenderVars(Self.light(.directional), state: nil, hasShadowSlot: true)
            == [SIMD4(1.5, 0.75, 0.375, 2), SIMD4(40, 1, 0, 0)])
        #expect(V.directionalRenderVars(Self.light(.directional), state: nil, hasShadowSlot: false)[1] == SIMD4(40, 0, 0, 0))
    }
}

struct ParitySceneVolumetricFrameTests {
    private static func scene(quality: Int32, lights: [WPEParitySceneVolumetricLight],
                              objects: [WPEParitySceneObject] = [F.layer("A", sortKey: 0), F.layer("B", sortKey: 5)])
        -> WPEParitySceneDescription {
        var description = F.scene(objects)
        description.volumetricsQuality = quality
        description.volumetricLights = lights
        return description
    }

    private static let point = WPEParitySceneVolumetricLight(id: "P", sortKey: 2, shape: .sphere,
                                                             combos: ["QUALITY": 2, "POINTLIGHT": 1])
    private static let directional = WPEParitySceneVolumetricLight(id: "D", sortKey: 3, shape: nil, combos: ["QUALITY": 2])

    private static let volumetricResources = [R.volumetricsLightBuffer, R.volumetricsLightBufferB, R.volumetricsSingle]

    @Test func disabledOrLightlessScenesAllocateNoVolumetricTarget() {
        for description in [Self.scene(quality: 0, lights: [Self.point]), Self.scene(quality: 4, lights: [])] {
            let frame = WPEParitySceneFrameBuilder.build(description)
            #expect(!frame.resources.contains { Self.volumetricResources.contains($0.id) })
            #expect(!frame.operations.contains { $0.pass.rawValue.hasPrefix("volumetrics") })
        }
    }

    @Test func targetsTakeTheDividedViewportAndTheirNativeFormats() throws {
        for (quality, size, blurTarget) in [(Int32(2), SIMD2(480, 270), true), (3, SIMD2(960, 540), false),
                                            (4, SIMD2(960, 540), true)] {
            let frame = WPEParitySceneFrameBuilder.build(Self.scene(quality: quality, lights: [Self.point]),
                                                         physicalBackbufferSize: SIMD2(3840, 2160))
            let resources = Dictionary(uniqueKeysWithValues: frame.resources.map { ($0.id, $0) })
            let buffer = try #require(resources[R.volumetricsLightBuffer])
            #expect(SIMD2(buffer.width, buffer.height) == size)
            #expect(buffer.format == "rgba16float")
            #expect((resources[R.volumetricsLightBufferB] != nil) == blurTarget, "quality \(quality)")
            let single = try #require(resources[R.volumetricsSingle])
            #expect(SIMD2(single.width, single.height) == size)
            #expect(single.format == R.depthFormat)
            _ = try WPERenderGraphCompiler.compile(resources: frame.resources, operations: frame.operations)
        }
    }

    @Test func directionalLightsNeedNoDepthOnlyTarget() {
        let frame = WPEParitySceneFrameBuilder.build(Self.scene(quality: 2, lights: [Self.directional]))
        #expect(!frame.resources.contains { $0.id == R.volumetricsSingle })
        let draw = frame.draws[Self.directional.fullscreenPass]
        #expect(draw?.source?.materialPath == "materials/util/volumetrics_directional.json")
        #expect(draw?.reads == [R.fullDepthBuffer])
        #expect(draw?.blend == .additive)
    }

    @Test func lightsDrawInPaintOrderAndComposeBeforeTheNextObject() throws {
        let frame = WPEParitySceneFrameBuilder.build(Self.scene(quality: 2, lights: [Self.directional, Self.point]))
        let passes = frame.operations.map(\.pass.rawValue)
        let order = ["A/albedo", "scene.depth", "volumetrics/P/back", "volumetrics/P/fullscreen", "volumetrics/P/front",
                     "volumetrics/D/fullscreen", "volumetrics/group0/blur_h", "volumetrics/group0/blur_v",
                     "volumetrics/group0/combine", "B/albedo"]
        let indices = order.compactMap { name in passes.firstIndex(of: name) }
        #expect(indices.count == order.count)
        #expect(indices == indices.sorted())
        #expect(frame.operations.filter {
            if case .clearColor(WPETextureView(R.volumetricsLightBuffer), _) = $0.kind { true } else { false }
        }.count == 1)
        let back = try #require(frame.draws["volumetrics/P/back"])
        #expect(back.geometry == .lightVolume(.sphere, back: true))
        #expect(back.target == R.volumetricsSingle)
        #expect(back.depthTest && back.depthWrite)
        let front = try #require(frame.draws["volumetrics/P/front"])
        #expect(front.geometry == .lightVolume(.sphere, back: false))
        #expect(front.source == WPEParitySceneMaterialSource(
            materialPath: "materials/util/volumetrics_front.json", combos: ["QUALITY": 2, "POINTLIGHT": 1],
            textures: [1: R.fullDepthBuffer.rawValue, 3: R.volumetricsSingle.rawValue]
        ))
        #expect(front.reads == [R.fullDepthBuffer, R.volumetricsSingle])
        #expect(front.blend == .additive)
        #expect(frame.draws["volumetrics/P/fullscreen"]?.source?.materialPath == "materials/util/volumetrics_fullscreen.json")
        let combine = try #require(frame.draws["volumetrics/group0/combine"])
        #expect(combine.source?.combos == ["DEPTHAWARE": 1])
        #expect(combine.source?.textures == [0: R.volumetricsLightBuffer.rawValue, 1: R.fullDepthBuffer.rawValue])
        #expect(combine.target == R.backbuffer)
        #expect(combine.blend == .translucent)
        _ = try WPERenderGraphCompiler.compile(resources: frame.resources, operations: frame.operations)
    }

    @Test func volumetricDrawsLeaveAlphaAndSampleTheDepthWithoutFiltering() {
        let frame = WPEParitySceneFrameBuilder.build(Self.scene(quality: 4, lights: [Self.point, Self.directional]))
        let volumetric = frame.draws.filter { $0.key.rawValue.hasPrefix("volumetrics/") }
        #expect(volumetric.count == 6)
        for (pass, draw) in volumetric {
            #expect(draw.writeMask == .rgb, "\(pass.rawValue)")
        }
        #expect(frame.samplers[R.fullDepthBuffer] == WPEParitySceneSampler(filter: .point, address: .clamp))
    }

    @Test func eachQualityPicksItsBlurAndCombineSource() throws {
        let three = WPEParitySceneFrameBuilder.build(Self.scene(quality: 3, lights: [Self.point]))
        #expect(!three.operations.contains { $0.pass.rawValue.contains("blur") })
        #expect(three.draws["volumetrics/group0/combine"]?.reads.first == R.volumetricsLightBuffer)
        let four = WPEParitySceneFrameBuilder.build(Self.scene(quality: 4, lights: [Self.point]))
        let blur = try #require(four.draws["volumetrics/group0/blur"])
        #expect(blur.source?.materialPath == "materials/util/volumetrics_blur_depthaware.json")
        #expect(blur.reads == [R.volumetricsLightBuffer, R.fullDepthBuffer])
        #expect(blur.target == R.volumetricsLightBufferB)
        #expect(four.draws["volumetrics/group0/combine"]?.reads.first == R.volumetricsLightBufferB)
        let one = WPEParitySceneFrameBuilder.build(Self.scene(quality: 1, lights: [Self.point]))
        #expect(one.draws["volumetrics/group0/combine"]?.source?.combos == ["DEPTHAWARE": 0])
    }

    private static func model(_ id: String, sortKey: Int, blend: WPEParitySceneBlend,
                              frameReads: [WPEResourceID] = []) -> WPEParitySceneObject {
        let path = "materials/\(id).json"
        return WPEParitySceneObject(id: id, kind: .model(WPEParitySceneModel(meshes: [
            WPEParitySceneModelMesh(material: WPEParitySceneMaterialSource(materialPath: path), shader: "generic4",
                                    blend: blend),
        ])), sortKey: sortKey, width: 0, height: 0, materialFrameReads: [path: frameReads])
    }

    private static let late = WPEParitySceneVolumetricLight(id: "L", sortKey: 4, shape: .sphere, combos: ["QUALITY": 2])

    private static func depthSnapshots(_ frame: WPEParitySceneFrame, into target: WPEResourceID) -> [Int] {
        frame.operations.indices.filter {
            if case .copy(R.backbufferDepth, target) = frame.operations[$0].kind { true } else { false }
        }
    }

    @Test func aGroupAfterADepthWriterSnapshotsTheSceneDepthAgain() throws {
        let frame = WPEParitySceneFrameBuilder.build(Self.scene(quality: 2, lights: [Self.point, Self.late], objects: [
            F.layer("A", sortKey: 0), Self.model("M", sortKey: 3, blend: .normal), F.layer("B", sortKey: 5),
        ]))
        let passes = frame.operations.map(\.pass.rawValue)
        let snapshots = Self.depthSnapshots(frame, into: R.fullDepthBuffer)
        #expect(snapshots.count == 2)
        let writer = try #require(passes.lastIndex(of: "M/mesh0"))
        let back = try #require(passes.firstIndex(of: "volumetrics/L/back"))
        #expect(snapshots.last.map { writer < $0 && $0 < back } == true)
        #expect(frame.draws["volumetrics/group1/combine"]?.reads == [R.volumetricsLightBuffer, R.fullDepthBuffer])
        _ = try WPERenderGraphCompiler.compile(resources: frame.resources, operations: frame.operations)
    }

    @Test func aGroupDepthSnapshotCarriesItsMemberLights() {
        let frame = WPEParitySceneFrameBuilder.build(Self.scene(quality: 2, lights: [Self.point, Self.late], objects: [
            F.layer("A", sortKey: 0), Self.model("M", sortKey: 3, blend: .normal), F.layer("B", sortKey: 5),
        ]))
        #expect(frame.operations.contains { $0.pass == "volumetrics/group1/depth" })
        #expect(frame.volumetricGroups["volumetrics/group1/depth"] == ["L"])
        #expect(frame.volumetricGroups["volumetrics/group0/depth"] == nil)
        #expect(frame.volumetricGroups["scene.depth"] == ["P"])
    }

    @Test func aLaterGroupTakesItsOwnDepthWhileTheSoftBlendSnapshotStays() throws {
        let frame = WPEParitySceneFrameBuilder.build(Self.scene(quality: 2, lights: [Self.point, Self.late], objects: [
            Self.model("S", sortKey: 1, blend: .translucent, frameReads: [R.fullDepthBuffer]),
            Self.model("M", sortKey: 3, blend: .normal), F.layer("B", sortKey: 5),
        ]))
        let volumetricsBack = WPEResourceID("_rt_volumetricsBack")
        let passes = frame.operations.map(\.pass.rawValue)
        #expect(Self.depthSnapshots(frame, into: R.fullDepthBuffer).count == 1)
        let own = Self.depthSnapshots(frame, into: volumetricsBack)
        #expect(own.count == 1)
        let writer = try #require(passes.lastIndex(of: "M/mesh0"))
        #expect(own.first.map { writer < $0 } == true)
        #expect(frame.draws["volumetrics/P/front"]?.reads == [R.fullDepthBuffer, R.volumetricsSingle])
        #expect(frame.draws["volumetrics/L/front"]?.reads == [volumetricsBack, R.volumetricsSingle])
        #expect(frame.draws["volumetrics/group1/combine"]?.reads == [R.volumetricsLightBuffer, volumetricsBack])
        #expect(frame.draws["S/mesh0"]?.reads.contains(R.fullDepthBuffer) == true)
        #expect(frame.resources.first { $0.id == volumetricsBack }?.format == R.depthFormat)
        #expect(frame.volumetricGroups["scene.depth"] == nil)
        _ = try WPERenderGraphCompiler.compile(resources: frame.resources, operations: frame.operations)
    }

    @Test func groupsWithoutADepthWriterBetweenThemShareOneSnapshot() {
        let frame = WPEParitySceneFrameBuilder.build(Self.scene(quality: 2, lights: [Self.point, Self.late], objects: [
            F.layer("A", sortKey: 0), Self.model("T", sortKey: 3, blend: .translucent), F.layer("B", sortKey: 5),
        ]))
        #expect(Self.depthSnapshots(frame, into: R.fullDepthBuffer).count == 1)
        #expect(frame.draws["volumetrics/group1/combine"]?.reads == [R.volumetricsLightBuffer, R.fullDepthBuffer])
    }

    @Test func eachGroupPassCarriesItsMemberLights() {
        let second = WPEParitySceneVolumetricLight(id: "Q", sortKey: 3, shape: nil, combos: [:])
        let frame = WPEParitySceneFrameBuilder.build(Self.scene(quality: 2, lights: [Self.point, second, Self.late], objects: [
            F.layer("A", sortKey: 0), F.layer("M", sortKey: 4), F.layer("B", sortKey: 5),
        ]))
        #expect(frame.volumetricGroups == [
            "volumetrics/group0/blur_h": ["P", "Q"], "volumetrics/group0/blur_v": ["P", "Q"],
            "volumetrics/group0/combine": ["P", "Q"], "volumetrics/group1/blur_h": ["L"],
            "volumetrics/group1/blur_v": ["L"], "volumetrics/group1/combine": ["L"], "scene.depth": ["P", "Q"],
        ])
    }

    @Test func aTrailingGroupComposesAtTheEndOfTheLoop() {
        let late = WPEParitySceneVolumetricLight(id: "L", sortKey: 9, shape: .cone, combos: ["QUALITY": 2])
        let frame = WPEParitySceneFrameBuilder.build(Self.scene(quality: 2, lights: [Self.point, late]))
        let passes = frame.operations.map(\.pass.rawValue)
        #expect(passes.contains("volumetrics/group1/combine"))
        let last = passes.firstIndex(of: "volumetrics/group1/combine")
        #expect(last.map { $0 > passes.lastIndex(of: "B/albedo") ?? .max } == true)
        #expect(frame.draws["volumetrics/L/front"]?.geometry == .lightVolume(.cone, back: false))
    }
}
