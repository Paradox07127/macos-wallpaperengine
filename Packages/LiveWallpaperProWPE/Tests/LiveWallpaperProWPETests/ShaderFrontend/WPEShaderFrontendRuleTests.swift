@testable import LiveWallpaperProWPE
import XCTest

private struct MemorySources: WPEShaderSourceProviding {
    var files: [String: String]

    func shaderSource(named name: String) -> [UInt8]? {
        files[name].map { Array($0.utf8) }
    }
}

final class WPEShaderFrontendRuleTests: XCTestCase {
    private static let vertexShader = """
    uniform mat4 g_ModelViewProjectionMatrix;
    uniform float g_Time;
    uniform vec4 u_Custom;
    attribute vec3 a_Position;
    attribute vec2 a_TexCoord;
    varying vec2 v_TexCoord;
    varying float v_Fade[6];
    const float SCALE = 2.0;
    float mod(float a, float b) { return a; }
    void main() {
    \tgl_Position = mul(vec4(a_Position * SCALE, 1.0), g_ModelViewProjectionMatrix);
    \tv_TexCoord = a_TexCoord;
    \tv_Fade[0] = g_Time;
    }
    """

    private static let fragmentShader = """
    uniform sampler2D g_Texture0;
    uniform vec4 u_Tint;
    varying vec2 v_TexCoord;
    varying vec3 v_OnlyInFragment;
    void main() {
    \tgl_FragColor = texSample2D(g_Texture0, v_TexCoord) * u_Tint;
    }
    """

    private func text(_ bytes: [UInt8]?) -> String {
        Latin1.string(bytes ?? [])
    }

    private func blank(_ line: String) -> String {
        String(repeating: " ", count: line.count)
    }

    private func preprocess(_ source: String) throws -> String {
        try text(WPEShaderPreprocessor.run(Array(source.utf8), loader: WPEShaderLoader(sources: MemorySources(files: [:]))))
    }

    private func rewrite(
        _ files: [String: String],
        _ program: WPEHLSLProgramSources,
        defines: [WPEShaderDefine] = [],
        gs: Bool = true
    ) throws -> WPEHLSLProgram {
        try WPEHLSLRewriter(sources: MemorySources(files: files)).rewrite(
            program, defines: defines, geometryShadersEnabled: gs
        )
    }

    // MARK: - L: loading

    func testLoaderNormalisesLineEndsAndExpandsEachIncludeOnce() {
        let sources = MemorySources(files: ["shaders/util.h": "float helper;\r\n"])
        let source = "\r\nfirst;\r\n\r\n\nsecond;\n#include \"util.h\"\n#include \"util.h\"\n"
            + "#include \"missing.h\"\n#include broken\n  #include \"util.h\"\nlast\0ignored"
        var included = Set<[UInt8]>()
        let loaded = WPEShaderLoader(sources: sources).load(Array(source.utf8), included: &included)
        XCTAssertEqual(
            text(loaded),
            "\nfirst;\nsecond;\nfloat helper;\n\n\n\n\n  #include \"util.h\"\nlast\n"
        )
    }

    func testMixedNestedConditionalsFollowEveryEnclosingBranch() throws {
        let lines: [(String, Bool)] = [
            ("#define A 1", false), ("#if 0", true), ("#ifdef A", true), ("a1", true), ("#elif 1", true),
            ("a2", true), ("#else", true), ("a3", true), ("#endif", true), ("#elif A", true), ("b1", false),
            ("#if 0", true), ("c1", true), ("#elif 0", true), ("c2", true), ("#else", true), ("c3", false),
            ("#ifndef A", true), ("d1", true), ("#else", true), ("d2", false), ("#endif", true), ("#endif", true),
            ("#else", true), ("e1", true), ("#if 1", true), ("e2", true), ("#endif", true), ("#endif", true),
            ("f1", false), ("#endif", true), ("g1", false),
        ]
        let source = lines.map { $0.0 + "\n" }.joined()
        let expected = lines.map { line, blanked in (blanked ? blank(line) : line) + "\n" }.joined()
        XCTAssertEqual(try preprocess(source), expected)
    }

    func testIfExpressionsUseCPrecedenceAndExpandMacros() {
        func eval(_ expression: String, _ defines: [String: String] = [:]) -> Int {
            var macros: WPEShaderMacros = [:]
            for (name, value) in defines {
                macros[Array(name.utf8)] = Array(value.utf8)
            }
            return WPEShaderExpression.evaluate(Array(expression.utf8), defines: macros)
        }
        XCTAssertEqual(eval("1 + 2 * 3"), 7)
        XCTAssertEqual(eval("(1 + 2) * 3"), 9)
        XCTAssertEqual(eval("1 || 0 && 0"), 1)
        XCTAssertEqual(eval("-7 / 2"), -3)
        XCTAssertEqual(eval("-7 % 3"), -1)
        XCTAssertEqual(eval("4 / 0"), 0)
        XCTAssertEqual(eval("1 << 3 == 8"), 1)
        XCTAssertEqual(eval("0x1F & 7"), 7)
        XCTAssertEqual(eval("2147483647 + 1"), -2_147_483_648)
        XCTAssertEqual(eval("MISSING + 1"), 1)
        XCTAssertEqual(eval("TWICE > 5", ["TWICE": "LEVEL * 2", "LEVEL": "3"]), 1)
        XCTAssertEqual(eval("defined LEVEL + defined(OTHER)", ["LEVEL": "0"]), 1)
        XCTAssertEqual(eval("!defined(LEVEL)", ["LEVEL": "0"]), 0)
    }

    func testMutuallyReferencingMacrosStopAtTheFirstRepeat() throws {
        let start = ContinuousClock.now
        XCTAssertEqual(
            try preprocess("#define A B\n#define B A\n#if A\ndropped\n#endif\n"),
            "#define A B\n#define B A\n\(blank("#if A"))\n\(blank("dropped"))\n      \n"
        )
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
    }

    func testDoublingChainOfDistinctMacrosStopsAtTheExpansionBudget() throws {
        let chain = (0 ..< 40).map { "#define M\($0) M\($0 + 1) M\($0 + 1)\n" }.joined()
        let start = ContinuousClock.now
        XCTAssertTrue(try preprocess(chain + "#if M0\nx\n#endif\n").hasSuffix("\(blank("x"))\n      \n"))
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
    }

    private func conditionKeeps(_ expression: String, after prelude: String = "") throws -> Bool {
        let source = prelude + "#if \(expression)\nkept\n#endif\n"
        let output = try preprocess(source)
        XCTAssertTrue(output.hasPrefix(prelude), "a prelude line would have been blanked")
        return output.hasSuffix("\nkept\n      \n")
    }

    func testDeeplyNestedParenthesesAreFalseInsteadOfOverflowingTheStack() throws {
        XCTAssertFalse(try conditionKeeps(String(repeating: "(", count: 200_000) + "1"))
    }

    func testDeeplyNestedUnaryOperatorsAreFalseInsteadOfOverflowingTheStack() throws {
        XCTAssertFalse(try conditionKeeps(String(repeating: "!", count: 200_000) + "1"))
        XCTAssertFalse(try conditionKeeps(String(repeating: "-", count: 200_000) + "1"))
    }

    func testRequireLightingInsertsGeneratedCodeBeforeTheBlankedDirective() throws {
        let head = "#define LIGHTING 1\n#define LIGHTS_DIRECTIONAL 0\n"
        let output = try preprocess(head + "#require LightingV1\n")
        XCTAssertTrue(output.hasPrefix(head + "uniform vec4 g_LCluster_Origin[32];\n"))
        XCTAssertTrue(output.hasSuffix("\treturn light;\n}\n\(blank("#require LightingV1"))\n"))
        XCTAssertEqual(try preprocess("#define LIGHTING 0\n#require LightingV1\n"), "#define LIGHTING 0\n\(blank("#require LightingV1"))\n")
        XCTAssertThrowsError(try preprocess("#define LIGHTING 1\n#require LightingV1\n")) { error in
            XCTAssertEqual(error as? WPEHLSLRewriteError, .missingDefine("LIGHTS_DIRECTIONAL"))
        }
    }

    func testRequireInsideAnInactiveBlockIsBlankedWithoutGenerating() throws {
        XCTAssertEqual(
            try preprocess("#define LIGHTING 1\n#if 0\n#require LightingV1\n#endif\n"),
            "#define LIGHTING 1\n\(blank("#if 0"))\n\(blank("#require LightingV1"))\n\(blank("#endif"))\n"
        )
    }

    func testShaderVersionIs82() throws {
        XCTAssertEqual(
            try preprocess("#if SHADERVERSION == 82\nkept\n#endif\n"),
            "\(blank("#if SHADERVERSION == 82"))\nkept\n\(blank("#endif"))\n"
        )
    }

    func testIncludeExpandsOnlyActiveColumnZeroDirectivesOncePerStage() throws {
        let loader = WPEShaderLoader(sources: MemorySources(files: [
            "shaders/a.h": "a;\r\n\r\n",
            "shaders/b.h": "#include \"a.h\"\nb;\n",
        ]))
        let lines = [
            "#if 0", "#include \"b.h\"", "#endif", "#include \"b.h\"", "#include \"a.h\"", "  #include \"a.h\"",
            "#include \"missing.h\"", "#include broken", "done",
        ]
        let output = try WPEShaderPreprocessor.run(Array(lines.map { $0 + "\n" }.joined().utf8), loader: loader)
        XCTAssertEqual(text(output), [
            blank("#if 0"), blank("#include \"b.h\""), blank("#endif"),
            "a;", blank("#include \"a.h\""), "b;", blank("#include \"b.h\""),
            blank("#include \"a.h\""), "  #include \"a.h\"", blank("#include \"missing.h\""),
            blank("#include broken"), "done",
        ].map { $0 + "\n" }.joined())
    }

    // MARK: - W: vertex stage

    func testVertexStageBuildsInputOutputAndConstantBuffers() throws {
        let files = ["shaders/v.vert": Self.vertexShader]
        let vs = try text(rewrite(files, .init(vertex: "shaders/v.vert")).vertex)
        XCTAssertTrue(vs.hasPrefix(Latin1.string(WPEHLSLTables.prelude) + Latin1.string(WPEHLSLTables.backBufferLine)))
        XCTAssertTrue(vs.contains(
            "struct VS_INPUT\n{\nfloat3 a_Position : POSITION0;\nfloat2 a_TexCoord : TEXCOORD0;\n};\n\n"
                + "struct VS_OUTPUT\n{\nfloat2 v_TexCoord : TEXCOORD0;\nfloat4 v_Fade[2] : TEXCOORD1;\n"
                + "float4 gl_Position : SV_POSITION;\n};\n\n"
                + "cbuffer g_bufStatic:register(b0)\n{\nconst float4 u_Custom;\n}\n"
                + "cbuffer g_bufDynamic:register(b1)\n{\nconst float4x4 g_ModelViewProjectionMatrix;\nconst float g_Time;\n}\n"
                + "#define HLSL 1\n"
        ))
        XCTAssertFalse(vs.contains("attribute"))
        XCTAssertFalse(vs.contains("varying"))
        XCTAssertFalse(vs.contains("uniform"))
    }

    // MARK: - W: fragment stage and stage linking

    func testFragmentUsesVertexVaryingsTexturesAndFragColor() throws {
        let files = ["shaders/v.vert": Self.vertexShader, "shaders/f.frag": Self.fragmentShader]
        let ps = try text(rewrite(files, .init(vertex: "shaders/v.vert", fragment: "shaders/f.frag")).fragment)
        XCTAssertTrue(ps.contains(
            Latin1.string(WPEHLSLTables.backBufferLine)
                + "struct PS_OUTPUT\n{\nfloat4 gl_FragColor : SV_TARGET;\n};\n"
                + "struct VS_OUTPUT\n{\nfloat2 v_TexCoord : TEXCOORD0;\nfloat4 v_Fade[2] : TEXCOORD1;\n"
                + "float4 gl_Position : SV_POSITION;\n};\n\n"
                + "Texture2D g_Texture0:register(t0);\nSamplerState g_Texture0SamplerState:register(s0);\n"
                + "cbuffer g_bufStatic:register(b0)\n{\nconst float4 u_Tint;\n}\n#define HLSL 1\n"
        ))
        XCTAssertFalse(ps.contains("v_OnlyInFragment"))
        XCTAssertTrue(ps.hasSuffix(
            "PS_OUTPUT main(VS_OUTPUT IN)\n{\n\tPS_OUTPUT OUT;\nfloat accessArrayv_Fade[8] = (float[8])IN.v_Fade;\n\n"
                + "\tOUT.gl_FragColor = texSample2D(g_Texture0, IN.v_TexCoord) * u_Tint;\n\treturn OUT;\n}\n"
        ))
    }

    func testGeometryStageSwapsTheVaryingTableForTheFragment() throws {
        let files = [
            "shaders/g.vert": "varying vec4 v_Color;\nvoid main() {\n\tv_Color = vec4(1.0);\n}\n",
            "shaders/g.geom": "in vec4 v_Color[];\nout vec2 v_Quad;\nout vec4 v_Tint;\n[input:triangles]\n"
                + "void main() {\n\tv_Tint = IN[0].v_Color;\n}\n",
            "shaders/g.frag": "varying vec4 v_Color;\nvoid main() {\n\tgl_FragColor = v_Tint;\n}\n",
        ]
        let program = try rewrite(
            files, .init(vertex: "shaders/g.vert", geometry: "shaders/g.geom", fragment: "shaders/g.frag")
        )
        let gs = text(program.geometry)
        XCTAssertTrue(gs.contains(
            "struct VS_OUTPUT\n{\nfloat4 v_Color : TEXCOORD0;\nfloat4 gl_Position : SV_POSITION;\n};\n\n"
                + "struct PS_INPUT\n{\nfloat2 v_Quad : TEXCOORD0;\nfloat4 v_Tint : TEXCOORD1;\n};\n\n"
        ))
        XCTAssertTrue(gs.hasSuffix(
            "void main(triangle VS_OUTPUT IN[3], inout TriangleStream<PS_INPUT> OUT)\n{\n\t\n\tv_Tint = IN[0].v_Color;\n}\n"
        ))
        XCTAssertFalse(gs.contains("[input:triangles]"))
        let ps = text(program.fragment)
        XCTAssertTrue(ps.contains("struct VS_OUTPUT\n{\nfloat2 v_Quad : TEXCOORD0;\nfloat4 v_Tint : TEXCOORD1;\n};\n\n"))
        XCTAssertTrue(ps.hasSuffix("\tOUT.gl_FragColor = IN.v_Tint;\n\treturn OUT;\n}\n"))
    }

    private static let prelude = "#define vec2 float2\n#define vec3 float3\n#define vec4 float4\n#define bvec2 bool2\n"
        + "#define bvec3 bool3\n#define bvec4 bool4\n#define ivec2 int2\n#define ivec3 int3\n#define ivec4 int4\n"
        + "#define uvec2 uint2\n#define uvec3 uint3\n#define uvec4 uint4\n#define mat4 float4x4\n#define mat4x3 float4x3\n"
        + "#define mat3 float3x3\n#define mat2 float2x2\n#define matrixCompMult(x, y) ((x) * (y))\n#define mix lerp\n"
        + "#define mod(x, y) ((x)-(y)*floor((x)/(y)))\n#define lessThan(x, y) ((x) < (y))\n"
        + "#define lessThanEqual(x, y) ((x) <= (y))\n#define greaterThan(x, y) ((x) > (y))\n"
        + "#define greaterThanEqual(x, y) ((x) >= (y))\n#define equal(x, y) ((x) == (y))\n"
        + "#define notEqual(x, y) ((x) != (y))\n#define HINT_LOOP [loop]\n#define CASTI(x) ((int)(x))\n"
        + "#define CASTU(x) ((uint)(x))\n#define CASTF(x) ((float)(x))\n#define CAST2(x) ((float2)(x))\n"
        + "#define CAST3(x) ((float3)(x))\n#define CAST4U(x) ((uint4)(x))\n#define CAST4(x) ((float4)(x))\n"
        + "#define CAST3X3(x) ((float3x3)(x))\n"
        + "#define DECLARE_SAMPLER2D_PARAMETER(t) Texture2D t, SamplerState t ## SamplerState\n"
        + "#define MAKE_SAMPLER2D_ARGUMENT(t) t, t ## SamplerState\n"
        + "#define DECLARE_SAMPLER2D_COMPARE_PARAMETER(t) Texture2D t, SamplerComparisonState t ## SamplerComparisonState\n"
        + "#define MAKE_SAMPLER2D_COMPARE_ARGUMENT(t) t, t ## SamplerComparisonState\n"
        + "#define texSample2D(s, u) s.Sample(s ## SamplerState, u)\n"
        + "#define texSample2DLod(s, u, m) s.SampleLevel(s  ## SamplerState, u, m)\n"
        + "#define texSample2DGrad(s, u, dx, dy) s.SampleGrad(s ## SamplerState, (u), (dx), (dy))\n"
        + "#define texSample2DCompare(s, u, d) s.SampleCmpLevelZero(s ## SamplerComparisonState, u, d)\n"
        + "#define texLoad2D(s, u, r) s.Load(int3((u) * (r), 0))\n#define texSample3D(s, u) s.Sample(s ## SamplerState, u)\n"
        + "#define MapTexCoordToFrameBuffer(u) (u)\n#define MapNDCToFrameBuffer(n) ((n) * float2(0.5, -0.5) + 0.5)\n"
        + "#define MapEffectSpaceToFrameBuffer MapNDCToFrameBuffer\n"

    func testPuppetShadowDataAndColor4uTakeTheirNativeSemantics() throws {
        let files = [
            "shaders/p.vert": "attribute vec3 a_Position;\nattribute vec2 a_PuppetShadowData;\nattribute vec4 a_Color4u;\n"
                + "void main() {\n\tgl_Position = vec4(a_Position + a_Color4u.xyz, a_PuppetShadowData.x);\n}\n",
            "shaders/p.frag": "void main() {\n\tgl_FragColor = vec4(1.0);\n}\n",
        ]
        let vs = try text(rewrite(files, .init(vertex: "shaders/p.vert", fragment: "shaders/p.frag")).vertex)
        XCTAssertTrue(vs.contains("float3 a_Position : POSITION0;\nfloat2 a_PuppetShadowData : TEXCOORD6;\n"
                + "float4 a_Color4u : COLOR0;\n"), vs)
    }

    func testUnknownAttributeIsARewriteError() {
        let files = [
            "shaders/u.vert": "attribute vec3 a_Position;\nattribute vec4 a_Unknown;\nvoid main() {\n}\n",
            "shaders/u.frag": "void main() {\n\tgl_FragColor = vec4(1.0);\n}\n",
        ]
        XCTAssertThrowsError(try rewrite(files, .init(vertex: "shaders/u.vert", fragment: "shaders/u.frag"))) {
            XCTAssertEqual($0 as? WPEHLSLRewriteError, .unknownAttribute("attribute vec4 a_Unknown;"))
        }
    }

    func testPreludeAddsTheMorphBufferRegisterOnlyToStagesThatNameIt() throws {
        let files = [
            "shaders/m.vert": "ByteAddressBuffer g_MorphBuffer : register(MORPH_BUFFER_REGISTER);\nvoid main() {\n}\n",
            "shaders/m.frag": "void main() {\n\tgl_FragColor = vec4(1.0);\n}\n",
        ]
        let program = try rewrite(files, .init(vertex: "shaders/m.vert", fragment: "shaders/m.frag"),
                                  defines: [.init(name: "BACKBUFFER_MS", value: "1")])
        XCTAssertTrue(text(program.vertex).hasPrefix(Self.prelude + "#define MORPH_BUFFER_REGISTER t10\n"
                + "#define texSample2DBackBuffer(s, u, r) s.Load(int2((u) * (r)), 0)\n"))
        XCTAssertTrue(text(program.fragment).hasPrefix(Self.prelude
                + "#define texSample2DBackBuffer(s, u, r) s.Load(int2((u) * (r)), 0)\nstruct PS_OUTPUT"))
    }

    func testVaryingArraySuffixUsesThePackedCountAndCameraDepthPositionMakesThePositionPrecise() throws {
        let files = [
            "shaders/v.vert": "varying vec4 v_Rows[3];\nvarying vec3 v_One[1];\nvarying float v_Fade[6];\n"
                + "varying vec2 v_Pair[3];\nvoid main() {\n}\n",
            "shaders/v.frag": "void main() {\n\tgl_FragColor = v_Rows[0];\n}\n",
        ]
        let structText = "struct VS_OUTPUT\n{\nfloat4 v_Rows[3] : TEXCOORD0;\nfloat3 v_One : TEXCOORD3;\n"
            + "float4 v_Fade[2] : TEXCOORD4;\nfloat4 v_Pair[2] : TEXCOORD6;\n"
        let program = try rewrite(files, .init(vertex: "shaders/v.vert", fragment: "shaders/v.frag"),
                                  defines: [.init(name: "CAMERADEPTHPOSITION", value: "0")])
        XCTAssertTrue(text(program.vertex).contains(structText + "precise float4 gl_Position : SV_POSITION;\n};\n\n"))
        XCTAssertTrue(text(program.fragment).contains(structText + "float4 gl_Position : SV_POSITION;\n};\n\n"))
        let plain = try rewrite(files, .init(vertex: "shaders/v.vert"))
        XCTAssertTrue(text(plain.vertex).contains(structText + "float4 gl_Position : SV_POSITION;\n};\n\n"))
    }

    func testUniformTableHasTheEngineCodes() {
        let codes = WPEHLSLTables.uniformCodes
        XCTAssertEqual(WPEHLSLTables.uniformNames.count, 0x9B)
        let expected: [(String, Int)] = [
            ("g_ViewportViewProjectionMatrices", 0x12), ("g_ViewportShadowRect", 0x13), ("g_EffectModelMatrix", 0x14),
            ("g_EyePosition", 0x1A), ("g_OrientationUp", 0x20), ("g_Texture0", 0x21), ("g_Texture9", 0x2A),
            ("g_Texture0Rotation", 0x2B), ("g_Texture0Translation", 0x35), ("g_Texture0Resolution", 0x3F),
            ("g_Texture0Texel", 0x49), ("g_Texture9MipMapInfo", 0x5C), ("g_TextureReductionScale", 0x5D),
            ("g_TextureShadowAtlas", 0x5E), ("g_TextureShadowAtlasRaw", 0x5F), ("g_TextureLightCookie", 0x60),
            ("g_TextureShadowAtlasTexel", 0x61), ("g_DepthLinearizeParams", 0x62),
            ("g_DepthLinearizeParamsPerspective", 0x63), ("g_ParticleNearFadePlane", 0x64), ("g_LightsColorRadius", 0x65),
            ("g_LightSkylightColor", 0x69), ("g_AudioSpectrum16Left", 0x6A), ("g_ParallaxPosition", 0x73),
            ("g_RenderVar4", 0x78), ("g_Bones", 0x79), ("g_BonesAlpha", 0x7A), ("g_BonesShadowHeight", 0x7B),
            ("g_PuppetShadowHeightScale", 0x7C), ("g_BlendMap", 0x7D), ("g_MorphOffsets", 0x7E),
            ("g_MorphBoneRules", 0x81), ("g_MorphTargetCount", 0x82), ("g_MorphPositionScale", 0x83),
            ("g_FogDistanceColor", 0x84), ("g_FogHeightParams", 0x87), ("g_HDRParams", 0x88),
            ("g_LCluster_Origin", 0x89), ("g_LCluster_ProjectionTransform", 0x8E), ("g_LCluster_ZParams", 0x93),
            ("g_LDirectional_Color", 0x94), ("g_LDirectional_Direction", 0x95), ("g_LFeature_ShadowParams", 0x96),
            ("g_LFeature_ShadowProjection", 0x97), ("g_LFeature_ShadowProjectionTransform", 0x98),
            ("g_TextureSSAO", 0x99), ("g_TextureSSAOTexel", 0x9A),
        ]
        for (name, code) in expected {
            XCTAssertEqual(codes[Array(name.utf8)], code, name)
        }
        for name in ["g_LPoint_Color", "g_LSpot_Origin", "g_LTube_Color", "g_LFeature_ShadowPointProjection", "g_MorphBuffer"] {
            XCTAssertNil(codes[Array(name.utf8)], name)
        }
    }

    func testUniformsLandInTheEngineRegistersAndBuffers() throws {
        let fragment = """
        uniform sampler2D g_Texture1;
        uniform sampler2DComparison g_TextureShadowAtlas;
        uniform sampler2D g_TextureShadowAtlasRaw;
        uniform sampler2D g_TextureLightCookie;
        uniform sampler2D g_TextureSSAO;
        uniform vec4 g_TextureSSAOTexel;
        uniform vec4 g_ViewportShadowRect;
        uniform vec4 g_HDRParams;
        uniform vec4 g_TextureShadowAtlasTexel;
        uniform vec2 u_Pairs[5];
        void main() {
        \tgl_FragColor = vec4(1.0);
        }
        """
        let ps = try text(rewrite(["shaders/u.frag": fragment], .init(fragment: "shaders/u.frag")).fragment)
        XCTAssertTrue(ps.contains(
            "Texture2D g_Texture1:register(t1);\nSamplerState g_Texture1SamplerState:register(s1);\n"
                + "Texture2D g_TextureShadowAtlas:register(t10);\n"
                + "SamplerComparisonState g_TextureShadowAtlasSamplerComparisonState:register(s10);\n"
                + "Texture2D g_TextureShadowAtlasRaw:register(t14);\nSamplerState g_TextureShadowAtlasRawSamplerState:register(s14);\n"
                + "Texture2D g_TextureLightCookie:register(t11);\nSamplerState g_TextureLightCookieSamplerState:register(s11);\n"
                + "Texture2D g_TextureSSAO:register(t13);\nSamplerState g_TextureSSAOSamplerState:register(s13);\n"
                + "cbuffer g_bufStatic:register(b0)\n{\nconst float4 g_ViewportShadowRect;\nconst float4 g_HDRParams;\n"
                + "const float4 u_Pairs[3];\n}\n"
                + "cbuffer g_bufDynamic:register(b1)\n{\nconst float4 g_TextureSSAOTexel;\nconst float4 g_TextureShadowAtlasTexel;\n}\n"
                + "#define HLSL 1\n"
        ))
    }

    func testLightsCBufferUsesTheClusterLayoutAndBindsTheClusterData() throws {
        let fragment = "uniform vec4 g_LCluster_Counts;\nuniform vec4 g_LDirectional_Color[LIGHTS_DIRECTIONAL];\n"
            + "void main() {\n\tgl_FragColor = g_LCluster_Counts;\n}\n"
        let defines: [WPEShaderDefine] = [.init(name: "LIGHTS_DIRECTIONAL", value: "2"),
                                          .init(name: "LIGHTS_DIRECTIONAL_SHADOW", value: "1")]
        let ps = try text(rewrite(["shaders/l.frag": fragment], .init(fragment: "shaders/l.frag"), defines: defines).fragment)
        let cluster = "cbuffer g_bufLights:register(b3)\n{\nconst float4 g_LCluster_Origin[256];\n"
            + "const float4 g_LCluster_Color[256];\nconst float4 g_LCluster_Direction[256];\nconst float4 g_LCluster_Extra[256];\n"
            + "const float4x4 g_LCluster_Projection[16];\nconst float4 g_LCluster_ProjectionTransform[16];\n"
            + "const float4 g_LCluster_PointProjection[16];\nconst float4 g_LCluster_Counts;\n"
            + "const float4x4 g_LCluster_ViewProjection;\nconst float4 g_LCluster_GridParams;\nconst float4 g_LCluster_ZParams;\n"
        let tail = "}\nStructuredBuffer<uint> g_LClusterData:register(t12);\n#define HLSL 1\n"
        XCTAssertTrue(ps.contains(
            cluster + "const float4 g_LDirectional_Color[2];\nconst float3 g_LDirectional_Direction[2];\n"
                + "const float4x4 g_LFeature_ShadowProjection[3];\nconst float4 g_LFeature_ShadowProjectionTransform[3];\n"
                + "const float4 g_LFeature_ShadowParams[3];\n" + tail
        ))
        let fragmentWithoutDirectional = "uniform vec4 g_LCluster_Counts;\nvoid main() {\n\tgl_FragColor = g_LCluster_Counts;\n}\n"
        let bare = try text(rewrite(["shaders/l.frag": fragmentWithoutDirectional], .init(fragment: "shaders/l.frag")).fragment)
        XCTAssertTrue(bare.contains(cluster + tail))
    }

    func testOversizedArrayLengthThrows() {
        let cases: [(decl: String, name: String, size: Int)] = [
            ("uniform float g_x[9223372036854775807];", "g_x", Int.max),
            ("varying vec2 v_x[5000000000000000000];", "v_x", 5_000_000_000_000_000_000),
            // 2^64 + 1: wrapping arithmetic would land on 1 and pass the range check.
            ("uniform float g_y[18446744073709551617];", "g_y", Int.max),
        ]
        for (decl, name, size) in cases {
            let files = ["shaders/a.vert": decl + "\nvoid main() {\n}\n"]
            XCTAssertThrowsError(try rewrite(files, .init(vertex: "shaders/a.vert"))) { error in
                XCTAssertEqual(error as? WPEHLSLRewriteError, .arraySizeOutOfRange(name: name, size: size))
            }
        }
    }

    // MARK: - R: VS recompile

    func testPruningRemovesUnreadInputsExceptBlendIndices() {
        let hlsl = Array(
            ("x\nstruct VS_INPUT\n{\nfloat3 a_Position : POSITION0;\nfloat4 a_Color : COLOR0;\n"
                + "float4 a_Extra : COLOR01;\nuint4 a_BlendIndices : BLENDINDICES0;\n};\nrest COLOR0\n").utf8
        )
        let pruned = WPEHLSLRewriter.pruningVertexInputs(hlsl, unusedSemantics: ["COLOR0", "BLENDINDICES0"])
        XCTAssertEqual(
            text(pruned),
            "x\nstruct VS_INPUT\n{\nfloat3 a_Position : POSITION0;\nfloat4 a_Extra : COLOR01;\n"
                + "uint4 a_BlendIndices : BLENDINDICES0;\n};\nrest COLOR0\n"
        )
        XCTAssertNil(WPEHLSLRewriter.pruningVertexInputs(hlsl, unusedSemantics: ["BLENDINDICES0"]))
        XCTAssertNil(WPEHLSLRewriter.pruningVertexInputs(hlsl, unusedSemantics: []))
    }

    func testIncludePastSixtyFourLevelsIsNotExpanded() {
        var files: [String: String] = [:]
        for level in 1 ... 65 {
            files["shaders/a\(level).h"] = "#include \"a\(level + 1).h\"\nlevel\(level);\n"
        }
        var included = Set<[UInt8]>()
        let loaded = text(WPEShaderLoader(sources: MemorySources(files: files)).load(Array("#include \"a1.h\"\n".utf8), included: &included))
        XCTAssertTrue(loaded.contains("level64;"))
        XCTAssertFalse(loaded.contains("level65;"), "an unbounded include chain would overflow the native stack")
    }

    func testLightCountsPastTheArrayLengthLimitThrowBeforeGenerating() {
        func lighting(_ counts: [String: String]) throws -> String {
            let names = ["LIGHTS_SHADOW_MAPPING_QUALITY", "LIGHTS_DIRECTIONAL", "LIGHTS_DIRECTIONAL_SHADOW"]
            let defines = names.map { "#define \($0) \(counts[$0] ?? "1")\n" }.joined()
            return try preprocess("#define LIGHTING 1\n" + defines + "#require LightingV1\n")
        }
        XCTAssertThrowsError(try lighting(["LIGHTS_DIRECTIONAL": "65536"])) { error in
            XCTAssertEqual(error as? WPEHLSLRewriteError, .arraySizeOutOfRange(name: "LIGHTS_DIRECTIONAL", size: 65536))
        }
        let overflowing = 4_611_686_018_427_387_904
        XCTAssertThrowsError(try lighting(["LIGHTS_DIRECTIONAL_SHADOW": "\(overflowing)"])) { error in
            XCTAssertEqual(
                error as? WPEHLSLRewriteError, .arraySizeOutOfRange(name: "LIGHTS_DIRECTIONAL_SHADOW", size: overflowing)
            )
        }
    }
}
