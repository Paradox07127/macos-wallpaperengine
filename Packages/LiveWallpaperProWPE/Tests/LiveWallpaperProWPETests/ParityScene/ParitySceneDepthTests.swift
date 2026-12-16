@testable import LiveWallpaperProWPE
import simd
import Testing

private typealias F = ParitySceneFixtures
private typealias R = WPEParitySceneResource

struct ParitySceneQualitySettingsTests {
    @Test func absentQualitySettingsReadAsTheirNativeDefaults() {
        let settings = WPEParityProgramSettings()
        #expect(settings.shadowQuality == 2)
        #expect(settings.volumetricsQuality == 2)
        #expect(settings.ssaoQuality == 0)
        #expect(settings.pcss == false)
        let flags = WPEEngineComboFlags()
        #expect([flags.shadowQuality, flags.volumetricsQuality, flags.ssaoQuality] == [2, 2, 0])
        #expect(flags.pcss == false)
    }

    @Test func sceneSSAONeedsMoreThanLowQualityAndAPerspectiveScene() {
        var flags = WPEEngineComboFlags()
        flags.ssaoQuality = 1
        #expect(!flags.sceneSSAO)
        flags.ssaoQuality = 2
        #expect(flags.sceneSSAO)
        flags.orthographicProjection = true
        #expect(!flags.sceneSSAO)
    }
}

struct ParitySceneSSAOGridTests {
    @Test func halfViewportUnderTheCap() {
        let grid = R.ssaoGrid(viewport: SIMD2(1920, 1080), quality: 3)
        #expect(grid.size == SIMD2(960, 540))
        #expect(grid.stride == SIMD2(2, 2))
    }

    @Test func landscapeAboveTheCapFitsInto1280By720() {
        let grid = R.ssaoGrid(viewport: SIMD2(3840, 2160), quality: 3)
        #expect(grid.size == SIMD2(1280, 720))
        #expect(grid.stride == SIMD2(3, 3))
        let odd = R.ssaoGrid(viewport: SIMD2(3000, 2000), quality: 2)
        #expect(odd.size == SIMD2(1080, 720))
        #expect(odd.stride == SIMD2(Float(3000) / 1080, Float(2000) / 720))
    }

    @Test func portraitFitsInto720By1280() {
        let grid = R.ssaoGrid(viewport: SIMD2(2160, 3840), quality: 2)
        #expect(grid.size == SIMD2(720, 1280))
        #expect(grid.stride == SIMD2(3, 3))
    }

    @Test func ultraKeepsTheHalfViewport() {
        let grid = R.ssaoGrid(viewport: SIMD2(3840, 2160), quality: 4)
        #expect(grid.size == SIMD2(1920, 1080))
        #expect(grid.stride == SIMD2(2, 2))
    }

    @Test func tinyViewportKeepsTwoTexelsAndAStrideInsideTheViewport() {
        let grid = R.ssaoGrid(viewport: SIMD2(2, 3), quality: 2)
        #expect(grid.size == SIMD2(2, 2))
        #expect(grid.stride == SIMD2(1, 2))
    }
}

struct ParitySceneDepthUniformTests {
    private static let near: Float = 0.5
    private static let far: Float = 100

    private static var reversedZeroToOne: simd_float4x4 {
        let a = near / (far - near), b = far * near / (far - near)
        return simd_float4x4(columns: (SIMD4(1.5, 0, 0, 0), SIMD4(0, 2, 0, 0), SIMD4(0.25, -0.125, a, -1),
                                       SIMD4(0, 0, b, 0)))
    }

    private static var minusOneToOne: simd_float4x4 {
        let a = -(far + near) / (far - near), b = -2 * far * near / (far - near)
        return simd_float4x4(columns: (SIMD4(1.5, 0, 0, 0), SIMD4(0, 2, 0, 0), SIMD4(0, 0, a, -1), SIMD4(0, 0, b, 0)))
    }

    private static func lanes(_ value: WPECBufferValue?) -> [Float]? {
        guard case let .vector(lanes)? = value else { return nil }
        return lanes
    }

    private static func linearize(_ depth: Float, _ params: SIMD4<Float>) -> Float {
        (depth * params.z + params.w) / (depth * params.x + params.y)
    }

    private static func clipDepth(_ projection: simd_float4x4, viewZ: Float) -> Float {
        let clip = projection * SIMD4(0, 0, viewZ, 1)
        return clip.z / clip.w
    }

    @Test func zeroToOneDepthLinearizesToEyeDistance() {
        let projection = Self.reversedZeroToOne
        let params = WPEParityUniformDepth.linearizeParams(projection, zeroToOneDepth: true)
        #expect(params == SIMD4(-1, -projection.columns.2.z, 0, -projection.columns.3.z))
        for distance: Float in [0.5, 3, 42, 100] {
            let depth = Self.clipDepth(projection, viewZ: -distance)
            #expect(abs(Self.linearize(depth, params) - distance) < distance * 1e-4)
        }
    }

    @Test func minusOneToOneDepthLinearizesWindowDepth() {
        let projection = Self.minusOneToOne
        let params = WPEParityUniformDepth.linearizeParams(projection, zeroToOneDepth: false)
        #expect(params == SIMD4(-1, -(0.5 * projection.columns.2.z - 0.5), 0, -0.5 * projection.columns.3.z))
        for distance: Float in [1, 7, 60] {
            let window = Self.clipDepth(projection, viewZ: -distance) * 0.5 + 0.5
            #expect(abs(Self.linearize(window, params) - distance) < distance * 1e-3)
        }
    }

    @Test func softBlendFadesOverTheLinearDistance() {
        let projection = Self.reversedZeroToOne
        let params = WPEParityUniformDepth.linearizeParams(projection, zeroToOneDepth: true)
        func alpha(scene: Float, fragment: Float, distance: Float) -> Float {
            let gap = Self.linearize(Self.clipDepth(projection, viewZ: -scene), params)
                - Self.linearize(Self.clipDepth(projection, viewZ: -fragment), params)
            return min(max(gap / max(distance, 0.0001), 0), 1)
        }
        #expect(abs(alpha(scene: 10, fragment: 9.5, distance: 1) - 0.5) < 1e-3)
        #expect(abs(alpha(scene: 10, fragment: 9.5, distance: 0.25) - 1) < 1e-3)
        #expect(alpha(scene: 10, fragment: 11, distance: 1) == 0)
    }

    @Test func ssaoValuesCarryTheProjectionAndTheGrid() {
        let depth = WPEParityUniformDepth(projection: Self.reversedZeroToOne, ssaoSize: SIMD2(1280, 720),
                                          ssaoStride: SIMD2(3, 3))
        #expect(depth.ssaoProjection == SIMD4(1.5, 2, 0.25, -0.125))
        #expect(depth.ssaoTexel == SIMD4(1280, 720, 3, 3))
        #expect(Self.lanes(depth.ssaoRenderVars["g_RenderVar0"]) == [1.5, 2, 0.25, -0.125])
        #expect(Self.lanes(depth.ssaoRenderVars["g_RenderVar1"]) == [1280, 720, 3, 3])
        #expect(Self.lanes(depth.values["g_TextureSSAOTexel"]) == [1280, 720, 3, 3])
        #expect(Self.lanes(WPEParityUniformDepth(projection: Self.reversedZeroToOne).values["g_TextureSSAOTexel"])
            == [0, 0, 0, 0])
        let frame = WPEParityUniformFrame(clock: WPEParityClock(), daytime: 0, screen: WPEParityUniformScreen(clientWidth: 4, clientHeight: 4),
                                          pointer: WPEParityUniformPointer(), parallax: WPEParityUniformParallax(),
                                          eyePosition: .zero, view: matrix_identity_float4x4, depth: depth)
        let linearize = WPEParityUniformDepth.linearizeParams(Self.reversedZeroToOne, zeroToOneDepth: true)
        #expect(Self.lanes(frame.depthValues["g_DepthLinearizeParams"]) == [linearize.x, linearize.y, linearize.z, linearize.w])
        let values = WPEParityUniformSet.values(frame: frame, draw: WPEParityUniformDraw(matrices: .effectPass))
        #expect(Self.lanes(values["g_TextureSSAOTexel"]) == [1280, 720, 3, 3])
    }
}

struct ParitySceneSSAOFrameTests {
    private static func mesh(_ path: String, _ blend: WPEParitySceneBlend = .normal,
                             depthWrite: Bool = true) -> WPEParitySceneModelMesh {
        WPEParitySceneModelMesh(material: WPEParitySceneMaterialSource(materialPath: path), shader: "generic4",
                                blend: blend, materialState: WPEParitySceneMaterialState(depthWrite: depthWrite))
    }

    private static func scene(_ meshes: [WPEParitySceneModelMesh], ssao: Int32, msaaSamples: Int = 1,
                              reads: [String: [WPEResourceID]] = [:],
                              extra: [WPEParitySceneObject] = []) -> WPEParitySceneDescription {
        let model = WPEParitySceneObject(id: "M", kind: .model(WPEParitySceneModel(meshes: meshes)), width: 0, height: 0,
                                         materialFrameReads: reads)
        var description = F.scene([model] + extra, msaaSamples: msaaSamples)
        description.ssaoQuality = ssao
        return description
    }

    private static func passes(_ frame: WPEParitySceneFrame) -> [String] {
        frame.operations.map(\.pass.rawValue)
    }

    @Test func lowOrDisabledQualityAllocatesNothing() {
        for quality: Int32 in [0, 1] {
            let frame = WPEParitySceneFrameBuilder.build(Self.scene([Self.mesh("materials/m.json")], ssao: quality))
            #expect(!frame.resources.contains { [R.ssao, R.ssaoRaw, R.ssaoNormals, R.fullDepthBuffer].contains($0.id) })
            #expect(frame.draws["M/mesh0"]?.matchesPrepassDepth == false)
        }
    }

    @Test func withoutAnOpaqueDepthWritingMeshNothingRuns() {
        let meshes = [Self.mesh("materials/a.json", .translucent), Self.mesh("materials/b.json", depthWrite: false),
                      Self.mesh("materials/c.json")]
        let frame = WPEParitySceneFrameBuilder.build(Self.scene(meshes, ssao: 3,
                                                                reads: ["materials/c.json": [R.fullFrameBuffer]]))
        #expect(!frame.resources.contains { $0.id == R.ssao })
        #expect(!Self.passes(frame).contains("ssao.raw"))
    }

    @Test func prepassResolveAndBothSSAOPassesPrecedeTheScene() throws {
        let frame = WPEParitySceneFrameBuilder.build(
            Self.scene([Self.mesh("materials/m.json"), Self.mesh("materials/t.json", .translucent),
                        Self.mesh("materials/a.json", .alphaToCoverage)], ssao: 3),
            physicalBackbufferSize: SIMD2(3840, 2160)
        )
        let passes = Self.passes(frame)
        let order = ["M/depth/mesh0", "M/depth/mesh2", "scene.depth", "ssao.raw", "ssao.blur", "M/mesh0"]
        let indices = order.compactMap { name in passes.firstIndex(of: name) }
        #expect(indices.count == order.count)
        #expect(indices == indices.sorted())
        #expect(frame.draws["M/depth/mesh1"] == nil)
        #expect(passes.filter { $0 == "scene.depth" }.count == 1)

        let prepass = try #require(frame.draws["M/depth/mesh0"])
        #expect(prepass.writeMask == .none)
        #expect(prepass.target == R.backbuffer)
        #expect(prepass.depthTest && prepass.depthWrite)
        #expect(prepass.source == WPEParitySceneMaterialSource(materialPath: "materials/util/shadowcaster.json",
                                                               combos: ["CAMERADEPTH": 1], shader: "generic4"))
        #expect(frame.draws["M/depth/mesh2"]?.source?.combos == ["CAMERADEPTH": 2])
        #expect(frame.owners["M/depth/mesh0"] == "M")

        let raw = try #require(frame.draws["ssao.raw"])
        #expect(raw.source?.combos == ["SSAOQUALITY": 3])
        #expect(raw.source?.textures == [0: R.fullDepthBuffer.rawValue])
        #expect(raw.reads == [R.fullDepthBuffer])
        #expect(raw.target == R.ssaoRaw)
        let blur = try #require(frame.draws["ssao.blur"])
        #expect(blur.source?.combos == ["SSAOBLUR": 1])
        #expect(blur.reads == [R.ssaoRaw])
        #expect(blur.target == R.ssao)

        let main = try #require(frame.draws["M/mesh0"])
        #expect(main.matchesPrepassDepth)
        #expect(!main.depthWrite)
        #expect(main.reads.contains(R.ssao))
        #expect(frame.draws["M/mesh1"]?.matchesPrepassDepth == false)

        let resources = Dictionary(uniqueKeysWithValues: frame.resources.map { ($0.id, $0) })
        for id in [R.ssao, R.ssaoRaw] {
            #expect(resources[id].map { [$0.width, $0.height] } == [1280, 720])
            #expect(resources[id]?.format == R.ssaoFormat)
        }
        #expect(resources[R.fullDepthBuffer].map { [$0.width, $0.height] } == [3840, 2160])
        #expect(resources[R.fullDepthBuffer]?.format == R.depthFormat)
        #expect(resources[R.ssaoNormals] == nil)
        #expect(frame.operations.contains { $0.kind == .copy(source: R.backbufferDepth, destination: R.fullDepthBuffer) })
    }

    @Test func ultraDrawsNormalsAndFeedsThemToTheAOPass() throws {
        let frame = WPEParitySceneFrameBuilder.build(Self.scene([Self.mesh("materials/m.json")], ssao: 4))
        let prepass = try #require(frame.draws["M/depth/mesh0"])
        #expect(prepass.target == R.ssaoNormals)
        #expect(prepass.writeMask == .rgba)
        #expect(prepass.source?.combos == ["CAMERADEPTH": 1, "CAMERADEPTHNORMALS": 1])
        let raw = try #require(frame.draws["ssao.raw"])
        #expect(raw.reads == [R.fullDepthBuffer, R.ssaoNormals])
        #expect(raw.source?.textures == [0: R.fullDepthBuffer.rawValue, 1: R.ssaoNormals.rawValue])
        let normals = try #require(frame.resources.first { $0.id == R.ssaoNormals })
        #expect([normals.width, normals.height] == [F.sceneWidth, F.sceneHeight])
        #expect(normals.format == R.ssaoNormalsFormat)
        #expect(frame.resources.first { $0.id == R.ssao }.map { [$0.width, $0.height] } == [960, 540])
    }

    @Test func multisampledSceneResolvesItsDepth() {
        let frame = WPEParitySceneFrameBuilder.build(Self.scene([Self.mesh("materials/m.json")], ssao: 2, msaaSamples: 4))
        #expect(frame.operations.contains {
            $0.kind == .resolve(source: R.multisampledDepth, destination: R.fullDepthBuffer)
        })
    }

    @Test func compiledGraphOrdersTheDepthCopyBetweenPrepassAndAOPass() throws {
        let frame = WPEParitySceneFrameBuilder.build(Self.scene([Self.mesh("materials/m.json")], ssao: 3))
        _ = try WPERenderGraphCompiler.compile(resources: frame.resources, operations: frame.operations)
    }
}

struct ParitySceneDepthResolveTests {
    private static func particle(_ id: String, sortKey: Int, softBlending: Bool) -> WPEParitySceneObject {
        let draw = WPEParitySceneParticleDraw(
            key: WPEParityParticleDrawKey(objectID: id, path: [], renderer: 0), shader: "genericparticle",
            source: WPEParitySceneMaterialSource(materialPath: "materials/p.json"), blend: .additive,
            materialState: WPEParitySceneMaterialState(), readsSceneDepth: softBlending
        )
        return WPEParitySceneObject(id: id, kind: .particle(WPEParitySceneParticle(draws: [draw])), sortKey: sortKey,
                                    width: 0, height: 0, transparentMember: true)
    }

    @Test func depthIsCopiedRightBeforeTheFirstVisibleSoftBlendingLayer() throws {
        var hidden = Self.particle("H", sortKey: 1, softBlending: true)
        hidden.visible = false
        let objects = [F.layer("L", sortKey: 0), hidden, Self.particle("P", sortKey: 2, softBlending: false),
                       Self.particle("S", sortKey: 3, softBlending: true), Self.particle("T", sortKey: 4, softBlending: true)]
        let frame = WPEParitySceneFrameBuilder.build(F.scene(objects))
        let passes = frame.operations.map(\.pass.rawValue)
        let copy = try #require(passes.firstIndex(of: "scene.depth"))
        #expect(passes.filter { $0 == "scene.depth" }.count == 1)
        #expect(passes[copy + 1] == "S/particle/r0")
        #expect(passes.lastIndex(of: "P/particle/r0").map { $0 < copy } == true)
        #expect(frame.draws["S/particle/r0"]?.reads == [R.fullDepthBuffer])
        #expect(frame.draws["P/particle/r0"]?.reads == [])
        _ = try WPERenderGraphCompiler.compile(resources: frame.resources, operations: frame.operations)
    }

    @Test func sortedTransparentMembersResolveAfterTheOpaqueLayers() throws {
        var opaque = F.layer("L", sortKey: 5)
        opaque.transparentMember = false
        let objects = [Self.particle("P", sortKey: 0, softBlending: false), opaque,
                       Self.particle("S", sortKey: 1, softBlending: true)]
        let frame = WPEParitySceneFrameBuilder.build(F.scene(objects, transparentSorting: true))
        let passes = frame.operations.map(\.pass.rawValue)
        let copy = try #require(passes.firstIndex(of: "scene.depth"))
        #expect(passes.lastIndex { $0.hasPrefix("L/") }.map { $0 < copy } == true)
        #expect(passes[copy + 1] == "P/particle/r0")
    }

    @Test func noSoftBlendingLayerMeansNoResolve() {
        let frame = WPEParitySceneFrameBuilder.build(F.scene([Self.particle("P", sortKey: 0, softBlending: false)]))
        #expect(!frame.operations.contains { $0.pass == "scene.depth" })
        #expect(!frame.resources.contains { $0.id == R.fullDepthBuffer })
    }
}

private struct DepthShaderSources: WPEShaderSourceProviding {
    var files: [String: String]

    func shaderSource(named name: String) -> [UInt8]? {
        files[name].map { Array($0.utf8) }
    }
}

struct ParitySceneDepthPrepassShaderTests {
    private static let files = [
        "shaders/m.vert": "attribute vec3 a_Position;\nvarying vec3 v_WorldNormal;\nvoid main() {\n\tgl_Position = vec4(a_Position, 1.0);\n\tv_WorldNormal = a_Position;\n}\n",
        "shaders/m.frag": "varying vec3 v_WorldNormal;\nvoid main() {\n\tgl_FragColor = vec4(v_WorldNormal, 0.5);\n}\n",
    ]

    private static func fragment(_ defines: [WPEShaderDefine]) throws -> String {
        let program = try WPEHLSLRewriter(sources: DepthShaderSources(files: files)).rewrite(
            .init(vertex: "shaders/m.vert", fragment: "shaders/m.frag"), defines: defines, geometryShadersEnabled: true
        )
        return Latin1.string(program.fragment ?? [])
    }

    @Test func cameraDepthWritesWhiteOpaqueColourBeforeReturning() throws {
        let text = try Self.fragment([.init(name: "CAMERADEPTH", value: "1")])
        #expect(text.contains("OUT.gl_FragColor.rgb = CAST3(1.0);\nOUT.gl_FragColor.a = 1.0;\n\treturn OUT;"))
        #expect(!text.contains("cameraDepthOct"))
    }

    @Test func alphaToCoverageKeepsTheShaderAlpha() throws {
        let text = try Self.fragment([.init(name: "CAMERADEPTH", value: "2")])
        #expect(text.contains("OUT.gl_FragColor.rgb = CAST3(1.0);\n\treturn OUT;"))
    }

    @Test func cameraDepthNormalsEncodeTheWorldNormalOctahedrally() throws {
        let text = try Self.fragment([.init(name: "CAMERADEPTH", value: "1"), .init(name: "CAMERADEPTHNORMALS", value: "1")])
        #expect(text.contains("OUT.gl_FragColor.rgb = CAST3(0.0);\nOUT.gl_FragColor.a = 1.0;\n{\nvec3 cameraDepthNormal = IN.v_WorldNormal.xyz;"))
        #expect(text.contains("OUT.gl_FragColor.rg = cameraDepthOct * (127.0 / 255.0) + (128.0 / 255.0);\n}\n}\n\treturn OUT;"))
    }

    @Test func withoutCameraDepthNothingIsAppended() throws {
        let text = try Self.fragment([])
        #expect(!text.contains("CAST3(1.0);"))
    }

    @Test func softBlendingIsAMaterialCombo() {
        let annotations = WPEShaderAnnotationCombos(vertexSource: "", fragmentSource: """
        // [COMBO] {"material":"ui_editor_properties_soft_blending","combo":"SOFTBLENDING","default":0}
        """)
        func value(_ combos: [WPEPassJSONCombo]) -> String? {
            WPEComboResolver.resolve(passJSONCombos: combos, blendingMode: 2, annotations: annotations,
                                     engineFlags: WPEEngineComboFlags(), boundTextures: [:], materialPath: nil)
                .first { $0.name == "SOFTBLENDING" }?.value
        }
        #expect(value([]) == "0")
        #expect(value([.init(key: "softblending", value: 1)]) == "1")
    }
}
