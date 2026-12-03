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
        try text(WPEShaderPreprocessor.run(Array(source.utf8)))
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

    func testRequireLightingInsertsGeneratedCodeAndBlanksDirective() throws {
        let counts = [
            "LIGHTS_POINT", "LIGHTS_SPOT", "LIGHTS_TUBE", "LIGHTS_DIRECTIONAL", "LIGHTS_SPOT_SHADOW_COOKIE",
            "LIGHTS_SPOT_SHADOW", "LIGHTS_SPOT_COOKIE", "LIGHTS_DIRECTIONAL_SHADOW", "LIGHTS_POINT_SHADOW",
        ]
        let zeroes = counts.map { "#define \($0) 0\n" }.joined()
        let output = try preprocess("#define LIGHTING 1\n" + zeroes + "#require LightingV1\n")
        XCTAssertTrue(output.hasSuffix(
            "vec3 PerformLighting_V1(vec3 worldPos, vec3 color, vec3 normal, vec3 viewVector, vec3 specularTint, "
                + "vec3 ambient, float roughness, float metallic)\n{\n\tvec3 light = CAST3(0.0);\n"
                + "\treturn light;\n}\n\(blank("#require LightingV1"))\n"
        ))
        XCTAssertEqual(try preprocess("#define LIGHTING 0\n#require LightingV1\n"), "#define LIGHTING 0\n\(blank("#require LightingV1"))\n")
        XCTAssertThrowsError(try preprocess("#define LIGHTING 1\n#require LightingV1\n")) { error in
            XCTAssertEqual(error as? WPEHLSLRewriteError, .missingDefine("LIGHTS_POINT"))
        }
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
            let names = [
                "LIGHTS_POINT", "LIGHTS_SPOT", "LIGHTS_TUBE", "LIGHTS_DIRECTIONAL", "LIGHTS_SPOT_SHADOW_COOKIE",
                "LIGHTS_SPOT_SHADOW", "LIGHTS_SPOT_COOKIE", "LIGHTS_DIRECTIONAL_SHADOW", "LIGHTS_POINT_SHADOW",
            ]
            let defines = names.map { "#define \($0) \(counts[$0] ?? "0")\n" }.joined()
            return try preprocess("#define LIGHTING 1\n" + defines + "#require LightingV1\n")
        }
        XCTAssertThrowsError(try lighting(["LIGHTS_POINT": "65536"])) { error in
            XCTAssertEqual(error as? WPEHLSLRewriteError, .arraySizeOutOfRange(name: "LIGHTS_POINT", size: 65536))
        }
        let overflowing = 4_611_686_018_427_387_904
        XCTAssertThrowsError(try lighting(["LIGHTS_DIRECTIONAL_SHADOW": "\(overflowing)"])) { error in
            XCTAssertEqual(
                error as? WPEHLSLRewriteError, .arraySizeOutOfRange(name: "LIGHTS_DIRECTIONAL_SHADOW", size: overflowing)
            )
        }
    }
}
