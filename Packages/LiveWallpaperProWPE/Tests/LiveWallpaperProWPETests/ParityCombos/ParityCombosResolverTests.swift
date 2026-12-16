@testable import LiveWallpaperProWPE
import XCTest

final class ParityCombosResolverTests: XCTestCase {
    func testAnnotationStageOverwriteAndCopies() {
        let annotations = WPEShaderAnnotationCombos(vertexSource: """
        // [COMBO] {"combo":"a","default":1}
        // [COMBO] {"combo":"b","default":2}
        // [COMBO] {"combo":"i","default":3}
        uniform sampler2D g_Texture0; // {"combo":"OLD"}
        uniform sampler2D g_Texture8; // {"combo":"EIGHT"}
        """, fragmentSource: """
        // [COMBO] {"combo":"q","default":true} trailing text
        // [COMBO] {"combo":"b","default":"7"}
        // [COMBO] {"combo":"invalid","default":"not an integer"}
        // [COMBO] {"combo":17,"default":99}
        uniform samplerCube g_Texture0; // {"combo":"NEW","formatcombo":true,"default":"white","components":[{},null,{"combo":"MASK"}]}
        """)
        XCTAssertEqual(annotations.defaults.keys, ["a", "i", "q", "b", "invalid"])
        XCTAssertEqual(annotations.defaults["b"], 7)
        XCTAssertEqual(annotations.defaults["q"], 1)
        XCTAssertEqual(annotations.defaults["invalid"], 0)
        XCTAssertEqual(annotations.samplers.keys, [8, 0])
        XCTAssertEqual(annotations.samplers[0], WPEShaderSamplerCombos(
            combo: "NEW", formatCombo: true, defaultTexture: "white", componentCombos: ["", "MASK"]
        ))
    }

    func testJSONByteOrderBeforeUppercaseThenNativeBlendPrepThenDefaults() {
        let result = WPEComboResolver.resolve(
            passJSONCombos: [.init(key: "i", value: 4), .init(key: "a", value: 3), .init(key: "B", value: 2)],
            blendingMode: 2, annotations: WPEShaderAnnotationCombos(vertexSource: """
            // [COMBO] {"combo":"A","default":9}
            // [COMBO] {"combo":"C","default":5}
            // [COMBO] {"combo":"ADDITIVE","default":0}
            """, fragmentSource: ""), engineFlags: .init(), boundTextures: [:], materialPath: nil
        )
        XCTAssertEqual(result, inserted([("B", 2), ("A", 3), ("I", 4), ("NATIVEBLENDPREP", 1), ("C", 5), ("ADDITIVE", 0),
                                         ("REVERSEDEPTH", 1)]))
        let collision = WPEComboResolver.resolve(
            passJSONCombos: [.init(key: "a", value: 0), .init(key: "A", value: 9)],
            blendingMode: 3, annotations: WPEShaderAnnotationCombos(vertexSource: "", fragmentSource: ""), engineFlags: .init(),
            boundTextures: [:], materialPath: nil
        )
        XCTAssertEqual(collision.first(where: { $0.name == "A" })?.value, "0")
        XCTAssertEqual(collision.first(where: { $0.name == "NATIVEBLENDPREP" })?.value, "2")
    }

    func testNativeBlendPrepFollowsTheBlendMode() {
        let expected: [Int32: String] = [2: "1", 3: "2", 4: "3", 5: "3", 7: "3", 10: "4", 11: "3", 12: "3", 13: "3"]
        for mode: Int32 in 0 ... 15 {
            let result = values(resolve([], blendingMode: mode))
            XCTAssertEqual(result["NATIVEBLENDPREP"], expected[mode], "blending \(mode)")
            XCTAssertNil(result["ADDITIVE"])
            XCTAssertNil(result["ALPHATOCOVERAGE"])
        }
    }

    func testAuthoredSceneSSAOAndCameraDepthPositionAreErasedUnlessCameraDepthIsSet() {
        let erased = values(resolve([("SCENESSAO", 1), ("CAMERADEPTHPOSITION", 1)]))
        XCTAssertNil(erased["SCENESSAO"])
        XCTAssertNil(erased["CAMERADEPTHPOSITION"])
        let depth = values(resolve([("SCENESSAO", 1), ("CAMERADEPTHPOSITION", 1), ("CAMERADEPTH", 1)]))
        XCTAssertNil(depth["SCENESSAO"])
        XCTAssertEqual(depth["CAMERADEPTHPOSITION"], "1")
    }

    func testCameraDepthPositionNeedsSSAOAnOpaqueBlendAndANonCasterMaterial() {
        var flags = WPEEngineComboFlags()
        flags.ssaoQuality = 2
        XCTAssertEqual(values(resolve([], flags: flags))["CAMERADEPTHPOSITION"], "1")
        XCTAssertEqual(values(resolve([], blendingMode: 3, flags: flags))["CAMERADEPTHPOSITION"], "1")
        XCTAssertNil(values(resolve([], blendingMode: 1, flags: flags))["CAMERADEPTHPOSITION"])
        XCTAssertNil(values(resolve([], flags: flags, materialPath: "materials/util/shadowcaster.json"))["CAMERADEPTHPOSITION"])
        XCTAssertNil(values(resolve([("CAMERADEPTH", 2)], flags: flags))["CAMERADEPTHPOSITION"])
        var ortho = flags
        ortho.orthographicProjection = true
        XCTAssertNil(values(resolve([], flags: ortho))["CAMERADEPTHPOSITION"])
        flags.ssaoQuality = 1
        XCTAssertNil(values(resolve([], flags: flags))["CAMERADEPTHPOSITION"])
    }

    func testEngineCombosFollowTheClusteredLightingOrder() {
        var flags = WPEEngineComboFlags()
        flags.directionalLights = 4
        flags.directionalShadowLights = 1
        flags.shadowQuality = 3
        flags.pcss = true
        flags.ssaoQuality = 2
        flags.fogDistance = true
        flags.fogHeight = true
        flags.backbufferMSAA = true
        flags.hdr = true
        let result = resolve([("LIGHTING", 1), ("FOG", 1)], flags: flags)
        XCTAssertEqual(result, inserted([
            ("FOG", 1), ("LIGHTING", 1), ("CAMERADEPTHPOSITION", 1), ("LIGHTS_DIRECTIONAL", 4),
            ("LIGHTS_DIRECTIONAL_SHADOW", 1), ("LIGHTS_SHADOW_MAPPING_QUALITY", 3), ("SHADOW_PCSS_ENABLED", 1),
            ("SCENESSAO", 1), ("FOG_DIST", 1), ("FOG_HEIGHT", 1), ("BACKBUFFER_MS", 1), ("HDR", 1), ("REVERSEDEPTH", 1),
        ]))
        flags.orthographicProjection = true
        let ortho = values(resolve([("LIGHTING", 1)], flags: flags))
        XCTAssertEqual(ortho["SCENE_ORTHO"], "1")
        XCTAssertNil(ortho["SCENESSAO"])
    }

    func testReceiveFlagsGateShadowsPCSSAndSSAO() {
        var flags = WPEEngineComboFlags()
        flags.directionalLights = 1
        flags.directionalShadowLights = 1
        flags.shadowQuality = 4
        flags.pcss = true
        flags.ssaoQuality = 3
        let opted = values(resolve([("LIGHTING", 1), ("RECEIVESHADOWS", 0), ("RECEIVESSAO", 0), ("SHADOW_PCSS_ENABLED", 1)],
                                   flags: flags))
        XCTAssertEqual(opted["LIGHTS_DIRECTIONAL"], "1")
        XCTAssertEqual(opted["LIGHTS_DIRECTIONAL_SHADOW"], "0")
        XCTAssertEqual(opted["LIGHTS_SHADOW_MAPPING_QUALITY"], "0")
        XCTAssertNil(opted["SHADOW_PCSS_ENABLED"])
        XCTAssertNil(opted["SCENESSAO"])
        flags.shadowQuality = 2
        let medium = values(resolve([("LIGHTING", 1), ("SHADOW_PCSS_ENABLED", 1)], blendingMode: 1, flags: flags))
        XCTAssertEqual(medium["LIGHTS_SHADOW_MAPPING_QUALITY"], "2")
        XCTAssertNil(medium["SHADOW_PCSS_ENABLED"])
        XCTAssertNil(medium["SCENESSAO"], "a translucent material received SSAO")
    }

    func testDisabledLightingWritesNoLightCombos() {
        var flags = WPEEngineComboFlags()
        flags.directionalLights = 2
        flags.ssaoQuality = 4
        flags.pcss = true
        let names = Set(resolve([("LIGHTING", 0)], flags: flags).map(\.name))
        XCTAssertEqual(names, ["LIGHTING", "CAMERADEPTHPOSITION", "REVERSEDEPTH"])
        let lit = values(resolve([("LIGHTING", 1)], flags: WPEEngineComboFlags()))
        XCTAssertEqual(lit["LIGHTS_SHADOW_MAPPING_QUALITY"], "2")
        for name in ["LIGHTS_POINT", "LIGHTS_SPOT", "LIGHTS_TUBE", "LIGHTS_SHADOW_MAPPING", "LIGHTS_COOKIE", "SCENESSAO"] {
            XCTAssertNil(lit[name], name)
        }
    }

    func testTextureFormatsAndFlaggedTailInSamplerOrder() {
        let source = """
        uniform sampler2D g_Texture0; // {"combo":"MAIN","formatcombo":true,"components":[{"combo":"C0"},{"combo":"C1"}]}
        uniform sampler2D g_Texture8; // {"combo":"OTHER","formatcombo":true}
        uniform sampler2D g_Texture4; // {"formatcombo":true,"default":"gradient"}
        """
        var flags = WPEEngineComboFlags()
        flags.textureFormats = [0: 8, 8: 9, 4: 9, 2: 7]
        let result = WPEComboResolver.resolve(
            passJSONCombos: [], blendingMode: 0, annotations: WPEShaderAnnotationCombos(vertexSource: source, fragmentSource: ""),
            engineFlags: flags,
            boundTextures: [0: .init(flags: 0x200000), 8: .init()], materialPath: nil
        )
        XCTAssertEqual(Array(result.suffix(3)), defines([("OTHER", 1), ("MAIN", 1), ("C1", 1)]))
        for (name, value) in [("TEX0FORMAT", "8"), ("TEX4FORMAT", "9"), ("TEX8FORMAT", "9")] {
            XCTAssertEqual(result.first(where: { $0.name == name })?.value, value)
        }
        XCTAssertFalse(result.contains { ["C0", "TEX2FORMAT", "HLSL", "HLSL_SM40", "GS_ENABLED"].contains($0.name) })
        let unbound = WPEComboResolver.resolve(
            passJSONCombos: [], blendingMode: 0, annotations: WPEShaderAnnotationCombos(vertexSource: source, fragmentSource: ""),
            engineFlags: flags,
            boundTextures: [:], materialPath: nil
        )
        XCTAssertEqual(unbound.count, 4)
    }

    private func defines(_ entries: [(String, Int32)]) -> [WPEShaderDefine] {
        entries.map { WPEShaderDefine(name: $0.0, value: String($0.1)) }
    }

    private func inserted(_ entries: [(String, Int32)]) -> [WPEShaderDefine] {
        var map = WPEMSVCUnorderedMap<String, Int32>()
        for (name, value) in entries {
            map.set(name, value: value)
        }
        return defines(map.entries.map { ($0.key, $0.value) })
    }

    private func resolve(_ json: [(String, Int32)], blendingMode: Int32 = 0, flags: WPEEngineComboFlags = .init(),
                         materialPath: String? = "materials/m.json") -> [WPEShaderDefine] {
        WPEComboResolver.resolve(
            passJSONCombos: json.map { .init(key: $0.0, value: $0.1) }, blendingMode: blendingMode,
            annotations: WPEShaderAnnotationCombos(vertexSource: "", fragmentSource: ""), engineFlags: flags,
            boundTextures: [:], materialPath: materialPath
        )
    }

    private func values(_ result: [WPEShaderDefine]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: result.map { ($0.name, $0.value) })
    }
}
