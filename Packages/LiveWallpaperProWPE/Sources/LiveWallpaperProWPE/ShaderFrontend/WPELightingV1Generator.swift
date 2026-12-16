enum WPELightingV1Generator {
    private static let puppetBias = "vec3 ApplyPuppetShadowReceiverBias(vec3 shadowWorldPos, vec3 worldToLightDirection, "
        + "float shadowReceiverBias)\n{\n\treturn shadowWorldPos + worldToLightDirection * shadowReceiverBias;\n}\n\n"
    private static let signatureTail = "vec3 color, vec3 normal, vec3 viewVector, vec3 specularTint, vec3 ambient, "
        + "float roughness, float metallic)\n{\n"
    private static let shadowDerivatives = "\tvec3 shadowWorldPosDx = CAST3(0.0);\n\tvec3 shadowWorldPosDy = CAST3(0.0);\n"
        + "#if SHADOW_PCSS_ACTIVE\n\tshadowWorldPosDx = ddx(shadowWorldPos);\n\tshadowWorldPosDy = ddy(shadowWorldPos);\n#endif\n"
    private static let clusterHeader = "{\n\tvec4 clusterProj = mul(vec4(worldPos, 1.0), g_LCluster_ViewProjection);\n"
        + "\tvec2 clusterUv = clusterProj.xy / max(clusterProj.w, 0.000001) * vec2(0.5, -0.5) + CAST2(0.5);\n"
        + "\tshadowNoisePosition = clusterUv * g_LCluster_GridParams.zw;\n"
        + "\tuint clusterX = uint(clamp(clusterUv.x * g_LCluster_GridParams.x, 0.0, g_LCluster_GridParams.x - 1.0));\n"
        + "\tuint clusterY = uint(clamp(clusterUv.y * g_LCluster_GridParams.y, 0.0, g_LCluster_GridParams.y - 1.0));\n"
        + "\tuint clusterZ = uint(clamp(log(max(clusterProj.w, 0.000001)) * g_LCluster_ZParams.x + g_LCluster_ZParams.y, "
        + "0.0, g_LCluster_ZParams.z));\n"
        + "\tuint clusterHeader = g_LClusterData[(clusterZ * uint(g_LCluster_GridParams.y) + clusterY) * "
        + "uint(g_LCluster_GridParams.x) + clusterX];\n"
        + "\tuint clusterOffset = clusterHeader & 1048575u;\n\tuint pointSpotCount = (clusterHeader >> 20u) & 63u;\n"
        + "\tuint tubeCount = (clusterHeader >> 26u) & 63u;\n"
    private static let countedHeader = "{\n\tshadowNoisePosition = gl_FragCoord.xy;\n"
        + "\tuint pointSpotCount = uint(g_LCluster_Counts.x);\n\tuint tubeCount = uint(g_LCluster_Counts.y);\n"
    private static let pointSpotLoop = "\tHINT_LOOP\n"
        + "\tfor (uint pointSpotIndex = 0u; pointSpotIndex < pointSpotCount; ++pointSpotIndex)\n\t{\n"
    private static let pointSpotLight = "\t\tvec4 lightOrigin = g_LCluster_Origin[lightIndex];\n"
        + "\t\tvec4 lightColor = g_LCluster_Color[lightIndex];\n\t\tvec4 lightDirection = g_LCluster_Direction[lightIndex];\n"
        + "\t\tvec4 lightExtra = g_LCluster_Extra[lightIndex];\n\n\t\tvec3 lightDelta = lightOrigin.xyz - worldPos;\n"
        + "#if SHADOW_PCSS_ACTIVE\n\t\tfloat distanceSquared = dot(lightDelta, lightDelta);\n\n"
        + "\t\t// Keep normalization finite when the light is at the receiver position.\n"
        + "\t\tfloat inverseLightDistance = rsqrt(max(distanceSquared, 1.0e-20));\n"
        + "\t\tfloat lightDistance = distanceSquared * inverseLightDistance;\n"
        + "\t\tvec3 normalizedLightDelta = lightDelta * inverseLightDistance;\n"
        + "\t\tfloat dNL = GetShadowLightNormalFactor(normal, normalizedLightDelta);\n\t\tif (dNL <= 0.0)\n\t\t\tcontinue;\n\n"
        + "\t\tfloat spotCookie = -dot(normalizedLightDelta, lightDirection.xyz);\n#else\n"
        + "\t\tfloat spotCookie = -dot(normalize(lightDelta), lightDirection.xyz);\n#endif\n"
        + "\t\tspotCookie = smoothstep(0.0, 1.0, spotCookie * lightDirection.w + lightExtra.x);\n"
        + "#if SHADOW_PCSS_ACTIVE\n\t\tif (spotCookie <= 0.0)\n\t\t\tcontinue;\n\n#endif\n"
        + "\t\tvec3 clusterColor = lightColor.rgb * spotCookie;\n\t\tfloat shadowFactor = 1.0;\n"
        + "\n\t\tuint lightFlags = uint(lightExtra.y);\n"
    private static let projected = "\t\t{\n\t\t\tuint projectionIndex = uint(lightExtra.z);\n"
        + "\t\t\tif ((lightFlags & 4u) != 0u)\n\t\t\t{\n"
        + "\t\t\t\tvec3 projectedCoords = CalculateProjectedCoords(worldPos, g_LCluster_Projection[projectionIndex]);\n"
    private static let projectedDerivatives = "\t\t\t\tvec3 projectedCoordsDx = CAST3(0.0);\n"
        + "\t\t\t\tvec3 projectedCoordsDy = CAST3(0.0);\n"
    private static let cookie = "\t\t\t\tif ((lightFlags & 2u) != 0u)\n\t\t\t\t{\n"
        + "\t\t\t\t\tvec2 cookieInside = step(abs(projectedCoords.xy - CAST2(0.5)), CAST2(0.5));\n"
        + "\t\t\t\t\tclusterColor *= texSample2DLod(g_TextureLightCookie, projectedCoords.xy, 0.0).rgb * "
        + "(cookieInside.x * cookieInside.y);\n\t\t\t\t}\n"
    private static let spotShadowArguments = "g_LCluster_ProjectionTransform[projectionIndex], "
        + "g_LCluster_PointProjection[projectionIndex], lightExtra.w, shadowNoisePosition, projectedCoordsDx, "
        + "projectedCoordsDy);\n"
    private static let puppetSpotShadow = "\t\t\t\tif ((lightFlags & 1u) != 0u)\n\t\t\t\t{\n"
        + "\t\t\t\t\tvec3 shadowReceiverWorldPos = ApplyPuppetShadowReceiverBias(shadowWorldPos, "
        + "normalize(lightOrigin.xyz - shadowWorldPos), shadowReceiverBias);\n"
        + "\t\t\t\t\tvec3 shadowProjectedCoords = CalculateProjectedCoords(shadowReceiverWorldPos, "
        + "g_LCluster_Projection[projectionIndex]);\n#if SHADOW_PCSS_ACTIVE\n"
        + "\t\t\t\t\tprojectedCoordsDx = CalculateProjectedCoords(shadowReceiverWorldPos + shadowWorldPosDx, "
        + "g_LCluster_Projection[projectionIndex]) - shadowProjectedCoords;\n"
        + "\t\t\t\t\tprojectedCoordsDy = CalculateProjectedCoords(shadowReceiverWorldPos + shadowWorldPosDy, "
        + "g_LCluster_Projection[projectionIndex]) - shadowProjectedCoords;\n#endif\n"
        + "\t\t\t\t\tshadowFactor = PerformShadowMapping(shadowProjectedCoords, " + spotShadowArguments + "\t\t\t\t}\n"
    private static let spotShadow = "\t\t\t\tif ((lightFlags & 1u) != 0u)\n\t\t\t\t{\n#if SHADOW_PCSS_ACTIVE\n"
        + "\t\t\t\t\tprojectedCoordsDx = CalculateProjectedCoords(worldPos + shadowWorldPosDx, "
        + "g_LCluster_Projection[projectionIndex]) - projectedCoords;\n"
        + "\t\t\t\t\tprojectedCoordsDy = CalculateProjectedCoords(worldPos + shadowWorldPosDy, "
        + "g_LCluster_Projection[projectionIndex]) - projectedCoords;\n#endif\n"
        + "\t\t\t\t\tshadowFactor = PerformShadowMapping(projectedCoords, " + spotShadowArguments + "\t\t\t\t}\n"

    private static func pointShadow(_ receiver: String) -> String {
        let point = "lightOrigin.xyz, lightDirection.xy, g_LCluster_PointProjection[projectionIndex], "
            + "g_LCluster_ProjectionTransform[projectionIndex]);\n"
        return "\t\t\t\tvec4 projectedCoords = CalculateProjectedCoordsPoint(\(receiver), " + point
            + "\t\t\t\tvec3 projectedCoordsDx = CAST3(0.0);\n\t\t\t\tvec3 projectedCoordsDy = CAST3(0.0);\n"
            + "#if SHADOW_PCSS_ACTIVE\n"
            + "\t\t\t\tvec4 projectedCoordsOffsetX = CalculateProjectedCoordsPoint(\(receiver) + shadowWorldPosDx, " + point
            + "\t\t\t\tvec4 projectedCoordsOffsetY = CalculateProjectedCoordsPoint(\(receiver) + shadowWorldPosDy, " + point
            + "\t\t\t\tprojectedCoordsDx = projectedCoordsOffsetX.xyz - projectedCoords.xyz;\n"
            + "\t\t\t\tprojectedCoordsDy = projectedCoordsOffsetY.xyz - projectedCoords.xyz;\n#endif\n"
            + "\t\t\t\tshadowFactor = PerformPointShadowMapping(projectedCoords, " + spotShadowArguments + "\t\t\t}\n"
    }

    private static let puppetPointShadow = "\t\t\telse\n\t\t\t{\n"
        + "\t\t\t\tvec3 shadowReceiverWorldPos = ApplyPuppetShadowReceiverBias(shadowWorldPos, "
        + "normalize(lightOrigin.xyz - shadowWorldPos), shadowReceiverBias);\n" + pointShadow("shadowReceiverWorldPos")
    private static let plainPointShadow = "\t\t\telse\n\t\t\t{\n" + pointShadow("shadowWorldPos")
    private static let tubeLoop = "\n#if SHADOW_PCSS_ACTIVE\n"
        + "\t\tlight += ComputePBRLightShadow(normal, normalizedLightDelta, viewVector, color, clusterColor, lightOrigin.w, "
        + "lightColor.w, specularTint, ambient, roughness, metallic, shadowFactor, lightDistance, dNL);\n#else\n"
        + "\t\tlight += ComputePBRLightShadow(normal, lightDelta, viewVector, color, clusterColor, lightOrigin.w, "
        + "lightColor.w, specularTint, ambient, roughness, metallic, shadowFactor);\n#endif\n\t}\n\n\tHINT_LOOP\n"
        + "\tfor (uint tubeIndex = 0u; tubeIndex < tubeCount; ++tubeIndex)\n\t{\n"
    private static let tubeLight = "\t\tvec4 lightOrigin = g_LCluster_Origin[lightIndex];\n"
        + "\t\tvec4 lightColor = g_LCluster_Color[lightIndex];\n\t\tvec4 lightDirection = g_LCluster_Direction[lightIndex];\n\n"
        + "\t\tvec3 lightDelta = PointSegmentDelta(worldPos, lightOrigin.xyz, lightDirection.xyz);\n"
        + "\t\tlight += ComputePBRLightShadow(normal, lightDelta, viewVector, color, lightColor.rgb, lightOrigin.w, "
        + "lightColor.w, specularTint, ambient, roughness, metallic, 1.0);\n\t}\n"
    private static let shadowedDirectional = "u;\n#if SHADOW_PCSS_ACTIVE\n"
        + "\tfloat dNL = GetShadowLightNormalFactor(normal, g_LDirectional_Direction[i].xyz);\n\tif (dNL > 0.0)\n#endif\n\t{\n"
    private static let puppetDirectionalBias = "\t\tshadowWorldPos = ApplyPuppetShadowReceiverBias(unbiasedShadowWorldPos, "
        + "g_LDirectional_Direction[i].xyz, shadowReceiverBias);\n"
    private static let cascades = [
        "\t\tvec4 projectedCoords1 = CalculateProjectedCoordsCascades(shadowWorldPos, g_LFeature_ShadowProjection[p1]);",
        "\t\tvec4 projectedCoords2 = CalculateProjectedCoordsCascades(shadowWorldPos, g_LFeature_ShadowProjection[p2]);",
        "\t\tvec4 projectedCoords3 = CalculateProjectedCoordsCascades(shadowWorldPos, g_LFeature_ShadowProjection[p3]);",
        "\t\tprojectedCoords1.xyz = mix(projectedCoords1.xyz, projectedCoords2.xyz, projectedCoords1.w);",
        "\t\tprojectedCoords1.xyz = mix(projectedCoords1.xyz, projectedCoords3.xyz, projectedCoords2.w);",
        "\t\tvec3 projectedCoordsDx = CAST3(0.0);", "\t\tvec3 projectedCoordsDy = CAST3(0.0);", "",
        "\t\t// Match the coordinate selection: cascade 3 wins when cascade 2 is outside.", "\t\tuint projectionIndex;",
        "\t\tif (projectedCoords2.w >= 0.5)", "\t\t{", "\t\t\tprojectionIndex = p3;", "\t\t}",
        "\t\telse if (projectedCoords1.w >= 0.5)", "\t\t{", "\t\t\tprojectionIndex = p2;", "\t\t}", "\t\telse", "\t\t{",
        "\t\t\tprojectionIndex = p1;", "\t\t}", "", "#if SHADOW_PCSS_ACTIVE",
        "\t\tprojectedCoordsDx = CalculateDirectionalShadowProjectedDelta(shadowWorldPosDx, "
            + "g_LFeature_ShadowProjection[projectionIndex]);",
        "\t\tprojectedCoordsDy = CalculateDirectionalShadowProjectedDelta(shadowWorldPosDy, "
            + "g_LFeature_ShadowProjection[projectionIndex]);",
        "#endif", "\t\tvec4 uvTransforms = g_LFeature_ShadowProjectionTransform[projectionIndex];",
        "\t\tvec4 shadowParams = g_LFeature_ShadowParams[projectionIndex];",
        "\t\tfloat shadowFactor = max(projectedCoords3.w, PerformDirectionalShadowMapping(projectedCoords1.xyz, "
            + "uvTransforms, shadowParams, shadowNoisePosition, projectedCoordsDx, projectedCoordsDy));",
        "\t\tshadowFactor = mix(shadowFactor, 1.0, projectedCoords2.w * CalculateLastShadowCascadeFade(projectedCoords3.xy));",
        "#if SHADOW_PCSS_ACTIVE",
        "\t\tlight += ComputePBRLightShadowInfinite(normal, g_LDirectional_Direction[i].xyz, viewVector, color, "
            + "g_LDirectional_Color[i].rgb, specularTint, ambient, roughness, metallic, shadowFactor, dNL);",
        "#else",
        "\t\tlight += ComputePBRLightShadowInfinite(normal, g_LDirectional_Direction[i].xyz, viewVector, color, "
            + "g_LDirectional_Color[i].rgb, specularTint, ambient, roughness, metallic, shadowFactor);",
        "#endif", "\t}", "}",
    ].map { $0 + "\n" }.joined()
    private static let unshadowedDirectional = "u;\n\tlight += ComputePBRLightShadowInfinite(normal, "
        + "g_LDirectional_Direction[i].xyz, viewVector, color, g_LDirectional_Color[i].rgb, specularTint, ambient, "
        + "roughness, metallic, 1.0);\n}\n"

    static func generate(argument: [UInt8], defines: WPEShaderMacros) throws -> [UInt8] {
        guard argument == Latin1.bytes("LightingV1"), let lighting = defines[Latin1.bytes("LIGHTING")],
              atoi(lighting) != 0 else { return [] }
        func flag(_ key: String) -> Bool {
            defines[Latin1.bytes(key)].map { atoi($0) != 0 } ?? false
        }
        func count(_ key: String, _ value: [UInt8]) throws -> Int {
            let count = atoi(value)
            guard (0 ... 65535).contains(count) else { throw WPEHLSLRewriteError.arraySizeOutOfRange(name: key, size: count) }
            return count
        }
        let hlsl = flag("HLSL")
        let shadows = flag("LIGHTS_SHADOW_MAPPING_QUALITY")
        let puppet = shadows && flag("PUPPET_VIRTUAL_DEPTH")
        guard let directionalValue = defines[Latin1.bytes("LIGHTS_DIRECTIONAL")] else {
            throw WPEHLSLRewriteError.missingDefine("LIGHTS_DIRECTIONAL")
        }
        let directional = try count("LIGHTS_DIRECTIONAL", directionalValue)
        let directionalShadow = shadows
            ? try count("LIGHTS_DIRECTIONAL_SHADOW", defines[Latin1.bytes("LIGHTS_DIRECTIONAL_SHADOW")] ?? []) : 0
        let lights = hlsl ? 256 : 32
        let projections = hlsl ? 16 : 8

        var o = ["Origin", "Color", "Direction", "Extra"].map { "uniform vec4 g_LCluster_\($0)[\(lights)];\n" }.joined()
        o += "uniform mat4 g_LCluster_Projection[\(projections)];\n"
        if hlsl || shadows {
            o += "uniform vec4 g_LCluster_ProjectionTransform[\(projections)];\n"
                + "uniform vec4 g_LCluster_PointProjection[\(projections)];\n"
            if hlsl {
                o += "uniform mat4 g_LCluster_ViewProjection;\nuniform vec4 g_LCluster_GridParams;\n"
                    + "uniform vec4 g_LCluster_ZParams;\n"
            }
        }
        o += "uniform vec4 g_LCluster_Counts;\n"
        if directional != 0 {
            o += "uniform vec4 g_LDirectional_Color[\(directional)];\nuniform vec4 g_LDirectional_Direction[\(directional)];\n"
        }
        if directionalShadow != 0 {
            let n = directionalShadow * 3
            o += "uniform mat4 g_LFeature_ShadowProjection[\(n)];\nuniform vec4 g_LFeature_ShadowProjectionTransform[\(n)];\n"
                + "uniform vec4 g_LFeature_ShadowParams[\(n)];\n"
        }
        if puppet {
            o += puppetBias
        }
        o += "vec3 PerformLighting_V1(vec3 worldPos, " + (puppet ? "vec3 inputShadowWorldPos, float shadowReceiverBias, " : "")
            + signatureTail
        o += puppet ? "\tvec3 shadowWorldPos = inputShadowWorldPos;\n" : "\tvec3 shadowWorldPos = worldPos;\n"
        o += "\tvec3 light = CAST3(0.0);\n\tvec2 shadowNoisePosition = CAST2(0.0);\n"
        if shadows {
            o += shadowDerivatives
        }
        o += hlsl ? clusterHeader : countedHeader
        o += pointSpotLoop
        o += hlsl ? "\t\tuint lightIndex = g_LClusterData[clusterOffset + pointSpotIndex];\n"
            : "\t\tuint lightIndex = pointSpotIndex;\n"
        o += pointSpotLight
        if shadows {
            o += "\t\tif ((lightFlags & 3u) != 0u)\n" + projected + projectedDerivatives + cookie
                + (puppet ? puppetSpotShadow : spotShadow) + "\t\t\t}\n" + (puppet ? puppetPointShadow : plainPointShadow)
        } else {
            o += "\t\tif ((lightFlags & 2u) != 0u)\n" + projected + cookie + "\t\t\t}\n"
        }
        o += "\t\t}\n" + tubeLoop
        o += hlsl ? "\t\tuint lightIndex = g_LClusterData[clusterOffset + pointSpotCount + tubeIndex];\n"
            : "\t\tuint lightIndex = pointSpotCount + tubeIndex;\n"
        o += tubeLight + "}\n"
        if puppet, directionalShadow != 0 {
            o += "\tvec3 unbiasedShadowWorldPos = shadowWorldPos;\n"
        }
        for i in 0 ..< directionalShadow {
            o += "{\n\tconst uint i = \(i)" + shadowedDirectional + (puppet ? puppetDirectionalBias : "")
                + "\t\tconst uint p1 = \(3 * i)u;\n\t\tconst uint p2 = \(3 * i + 1)u;\n\t\tconst uint p3 = \(3 * i + 2)u;\n"
                + cascades
        }
        for i in directionalShadow ..< max(directionalShadow, directional) {
            o += "{\n\tconst uint i = \(i)" + unshadowedDirectional
        }
        o += "\treturn light;\n}\n"
        return Latin1.bytes(o)
    }

    /// `atoi`-like: optional leading whitespace and sign, then decimal digits; 0 when none.
    private static func atoi(_ s: [UInt8]) -> Int {
        var k = 0
        while k < s.count, Latin1.isSpace(s[k]) {
            k += 1
        }
        var negative = false
        if k < s.count, s[k] == 0x2B || s[k] == 0x2D {
            negative = s[k] == 0x2D
            k += 1
        }
        var value = 0
        while k < s.count, Latin1.isASCIIDigit(s[k]) {
            value = value &* 10 &+ Int(s[k] - 0x30)
            k += 1
        }
        return negative ? 0 &- value : value
    }
}
