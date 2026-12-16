import Foundation

public enum WPEComboResolver: Sendable {
    public static func resolve(
        passJSONCombos: [WPEPassJSONCombo],
        blendingMode: Int32,
        annotations: WPEShaderAnnotationCombos,
        engineFlags: WPEEngineComboFlags,
        boundTextures: [Int32: WPEBoundComboTexture],
        materialPath: String?
    ) -> [WPEShaderDefine] {
        var map = WPEMSVCUnorderedMap<String, Int32>()
        let sorted = passJSONCombos.enumerated().sorted {
            let left = Array($0.element.key.utf8), right = Array($1.element.key.utf8)
            return left == right ? $0.offset < $1.offset : left.lexicographicallyPrecedes(right)
        }
        for entry in sorted {
            // jsoncpp sorts original key bytes before WPE's bytewise toupper.
            let bytes = entry.element.key.utf8.map { (0x61 ... 0x7A).contains($0) ? $0 - 0x20 : $0 }
            let name = String(bytes: bytes, encoding: .utf8) ?? entry.element.key
            map.set(name, value: entry.element.value)
        }
        let nativeBlendPrep: Int32? = switch blendingMode {
        case 2: 1
        case 3: 2
        case 4, 5, 7, 11, 12, 13: 3
        case 10: 4
        default: nil
        }
        if let nativeBlendPrep {
            map.set("NATIVEBLENDPREP", value: nativeBlendPrep)
        }
        map.remove("SCENESSAO")
        let receivesSceneDepth = map["CAMERADEPTH"] == nil && (blendingMode == 0 || blendingMode == 3)
        if map["CAMERADEPTH"] == nil {
            map.remove("CAMERADEPTHPOSITION")
            if engineFlags.sceneSSAO, receivesSceneDepth, materialPath != "materials/util/shadowcaster.json" {
                map.set("CAMERADEPTHPOSITION", value: 1)
            }
        }
        for entry in annotations.defaults.entries {
            map.setIfMissing(entry.key, value: entry.value)
        }
        insertEngineFlags(engineFlags, receivesSceneDepth: receivesSceneDepth, annotations: annotations, into: &map)
        var result = map.entries.map { WPEShaderDefine(name: $0.key, value: String($0.value)) }
        // FUN_14016c800: sampler order, then the flagged components of each bound texture.
        for entry in annotations.samplers.entries {
            guard let texture = boundTextures[entry.key] else { continue }
            let sampler = entry.value
            if !sampler.combo.isEmpty {
                result.append(WPEShaderDefine(name: sampler.combo, value: "1"))
            }
            let components = texture.componentCombos ?? sampler.componentCombos
            for (index, name) in components.prefix(12).enumerated()
                where texture.flags & (UInt32(0x100000) << index) != 0 && !name.isEmpty {
                result.append(WPEShaderDefine(name: name, value: "1"))
            }
        }
        return result
    }

    private static func insertEngineFlags(
        _ flags: WPEEngineComboFlags,
        receivesSceneDepth: Bool,
        annotations: WPEShaderAnnotationCombos,
        into map: inout WPEMSVCUnorderedMap<String, Int32>
    ) {
        if let lighting = map["LIGHTING"], lighting != 0 {
            let receivesShadows = map["RECEIVESHADOWS"].map { $0 != 0 } ?? true
            map.set("LIGHTS_DIRECTIONAL", value: flags.directionalLights)
            map.set("LIGHTS_DIRECTIONAL_SHADOW", value: receivesShadows ? flags.directionalShadowLights : 0)
            map.set("LIGHTS_SHADOW_MAPPING_QUALITY", value: receivesShadows ? flags.shadowQuality : 0)
            if receivesShadows, flags.pcss, flags.shadowQuality > 2 {
                map.set("SHADOW_PCSS_ENABLED", value: 1)
            } else {
                map.remove("SHADOW_PCSS_ENABLED")
            }
            if flags.sceneSSAO, receivesSceneDepth, map["RECEIVESSAO"].map({ $0 != 0 }) ?? true {
                map.set("SCENESSAO", value: 1)
            }
        }
        if flags.orthographicProjection {
            map.set("SCENE_ORTHO", value: 1)
        }
        if let fog = map["FOG"], fog != 0 {
            if flags.fogDistance {
                map.set("FOG_DIST", value: 1)
            }
            if flags.fogHeight {
                map.set("FOG_HEIGHT", value: 1)
            }
        }
        if flags.backbufferMSAA {
            map.set("BACKBUFFER_MS", value: 1)
        }
        if flags.hdr {
            map.set("HDR", value: 1)
        }
        map.set("REVERSEDEPTH", value: 1)
        for slot: Int32 in 0 ..< 10 {
            if annotations.samplers[slot]?.formatCombo == true, let format = flags.textureFormats[slot] {
                map.set("TEX\(slot)FORMAT", value: format)
            }
        }
    }
}
