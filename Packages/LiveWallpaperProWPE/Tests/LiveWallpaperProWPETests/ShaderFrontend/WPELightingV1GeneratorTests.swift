@testable import LiveWallpaperProWPE
import XCTest

final class WPELightingV1GeneratorTests: XCTestCase {
    private func generate(_ defines: [String: String]) throws -> String {
        var macros: WPEShaderMacros = [:]
        for (name, value) in defines {
            macros[Array(name.utf8)] = Array(value.utf8)
        }
        return try Latin1.string(WPELightingV1Generator.generate(argument: Array("LightingV1".utf8), defines: macros))
    }

    private func assertInOrder(_ text: String, _ pieces: [String], file: StaticString = #filePath, line: UInt = #line) {
        var rest = text[...]
        for piece in pieces {
            guard let range = rest.range(of: piece) else {
                return XCTFail("missing in order: \(piece.prefix(80))", file: file, line: line)
            }
            rest = rest[range.upperBound...]
        }
    }

    private static let signature = "vec3 color, vec3 normal, vec3 viewVector, vec3 specularTint, vec3 ambient, "
        + "float roughness, float metallic)\n{\n"

    func testPlainDirectionalLightUsesTheCountedClusterLoops() throws {
        let output = try generate(["LIGHTING": "1", "LIGHTS_DIRECTIONAL": "1", "LIGHTS_DIRECTIONAL_SHADOW": "1",
                                   "PUPPET_VIRTUAL_DEPTH": "1"])
        XCTAssertTrue(output.hasPrefix(
            "uniform vec4 g_LCluster_Origin[32];\nuniform vec4 g_LCluster_Color[32];\n"
                + "uniform vec4 g_LCluster_Direction[32];\nuniform vec4 g_LCluster_Extra[32];\n"
                + "uniform mat4 g_LCluster_Projection[8];\nuniform vec4 g_LCluster_Counts;\n"
                + "uniform vec4 g_LDirectional_Color[1];\nuniform vec4 g_LDirectional_Direction[1];\n"
                + "vec3 PerformLighting_V1(vec3 worldPos, " + Self.signature
                + "\tvec3 shadowWorldPos = worldPos;\n\tvec3 light = CAST3(0.0);\n\tvec2 shadowNoisePosition = CAST2(0.0);\n"
                + "{\n\tshadowNoisePosition = gl_FragCoord.xy;\n\tuint pointSpotCount = uint(g_LCluster_Counts.x);\n"
                + "\tuint tubeCount = uint(g_LCluster_Counts.y);\n\tHINT_LOOP\n"
                + "\tfor (uint pointSpotIndex = 0u; pointSpotIndex < pointSpotCount; ++pointSpotIndex)\n\t{\n"
                + "\t\tuint lightIndex = pointSpotIndex;\n\t\tvec4 lightOrigin = g_LCluster_Origin[lightIndex];\n"
        ))
        assertInOrder(output, [
            "\t\tfloat shadowFactor = 1.0;\n\n\t\tuint lightFlags = uint(lightExtra.y);\n"
                + "\t\tif ((lightFlags & 2u) != 0u)\n\t\t{\n\t\t\tuint projectionIndex = uint(lightExtra.z);\n",
            "clusterColor *= texSample2DLod(g_TextureLightCookie, projectedCoords.xy, 0.0).rgb * (cookieInside.x * cookieInside.y);\n"
                + "\t\t\t\t}\n\t\t\t}\n\t\t}\n\n#if SHADOW_PCSS_ACTIVE\n",
            "\t{\n\t\tuint lightIndex = pointSpotCount + tubeIndex;\n",
        ])
        XCTAssertTrue(output.hasSuffix(
            "light += ComputePBRLightShadow(normal, lightDelta, viewVector, color, lightColor.rgb, lightOrigin.w, "
                + "lightColor.w, specularTint, ambient, roughness, metallic, 1.0);\n\t}\n}\n"
                + "{\n\tconst uint i = 0u;\n\tlight += ComputePBRLightShadowInfinite(normal, g_LDirectional_Direction[i].xyz, "
                + "viewVector, color, g_LDirectional_Color[i].rgb, specularTint, ambient, roughness, metallic, 1.0);\n}\n"
                + "\treturn light;\n}\n"
        ))
        for absent in ["PerformShadowMapping", "g_LClusterData", "ApplyPuppetShadowReceiverBias", "g_LFeature_",
                       "shadowWorldPosDx", "g_LCluster_ProjectionTransform"] {
            XCTAssertFalse(output.contains(absent), absent)
        }
    }

    func testHLSLShadowedPuppetBuildsClusteredShadowLoops() throws {
        let output = try generate(["LIGHTING": "1", "HLSL": "1", "LIGHTS_SHADOW_MAPPING_QUALITY": "2",
                                   "PUPPET_VIRTUAL_DEPTH": "1", "LIGHTS_DIRECTIONAL": "2", "LIGHTS_DIRECTIONAL_SHADOW": "1"])
        XCTAssertTrue(output.hasPrefix(
            "uniform vec4 g_LCluster_Origin[256];\nuniform vec4 g_LCluster_Color[256];\n"
                + "uniform vec4 g_LCluster_Direction[256];\nuniform vec4 g_LCluster_Extra[256];\n"
                + "uniform mat4 g_LCluster_Projection[16];\nuniform vec4 g_LCluster_ProjectionTransform[16];\n"
                + "uniform vec4 g_LCluster_PointProjection[16];\nuniform mat4 g_LCluster_ViewProjection;\n"
                + "uniform vec4 g_LCluster_GridParams;\nuniform vec4 g_LCluster_ZParams;\nuniform vec4 g_LCluster_Counts;\n"
                + "uniform vec4 g_LDirectional_Color[2];\nuniform vec4 g_LDirectional_Direction[2];\n"
                + "uniform mat4 g_LFeature_ShadowProjection[3];\nuniform vec4 g_LFeature_ShadowProjectionTransform[3];\n"
                + "uniform vec4 g_LFeature_ShadowParams[3];\n"
                + "vec3 ApplyPuppetShadowReceiverBias(vec3 shadowWorldPos, vec3 worldToLightDirection, float shadowReceiverBias)\n"
                + "{\n\treturn shadowWorldPos + worldToLightDirection * shadowReceiverBias;\n}\n\n"
                + "vec3 PerformLighting_V1(vec3 worldPos, vec3 inputShadowWorldPos, float shadowReceiverBias, " + Self.signature
                + "\tvec3 shadowWorldPos = inputShadowWorldPos;\n\tvec3 light = CAST3(0.0);\n"
                + "\tvec2 shadowNoisePosition = CAST2(0.0);\n\tvec3 shadowWorldPosDx = CAST3(0.0);\n"
                + "\tvec3 shadowWorldPosDy = CAST3(0.0);\n#if SHADOW_PCSS_ACTIVE\n\tshadowWorldPosDx = ddx(shadowWorldPos);\n"
                + "\tshadowWorldPosDy = ddy(shadowWorldPos);\n#endif\n"
                + "{\n\tvec4 clusterProj = mul(vec4(worldPos, 1.0), g_LCluster_ViewProjection);\n"
        ))
        assertInOrder(output, [
            "\tuint clusterHeader = g_LClusterData[(clusterZ * uint(g_LCluster_GridParams.y) + clusterY) * "
                + "uint(g_LCluster_GridParams.x) + clusterX];\n\tuint clusterOffset = clusterHeader & 1048575u;\n"
                + "\tuint pointSpotCount = (clusterHeader >> 20u) & 63u;\n\tuint tubeCount = (clusterHeader >> 26u) & 63u;\n"
                + "\tHINT_LOOP\n",
            "\t\tuint lightIndex = g_LClusterData[clusterOffset + pointSpotIndex];\n",
            "\n\t\tuint lightFlags = uint(lightExtra.y);\n\t\tif ((lightFlags & 3u) != 0u)\n",
            "\t\t\t\tvec3 projectedCoordsDx = CAST3(0.0);\n\t\t\t\tvec3 projectedCoordsDy = CAST3(0.0);\n",
            "\t\t\t\t\tvec3 shadowReceiverWorldPos = ApplyPuppetShadowReceiverBias(shadowWorldPos, "
                + "normalize(lightOrigin.xyz - shadowWorldPos), shadowReceiverBias);\n",
            "PerformShadowMapping(shadowProjectedCoords, g_LCluster_ProjectionTransform[projectionIndex], "
                + "g_LCluster_PointProjection[projectionIndex], lightExtra.w, shadowNoisePosition, projectedCoordsDx, "
                + "projectedCoordsDy);\n\t\t\t\t}\n\t\t\t}\n\t\t\telse\n\t\t\t{\n",
            "shadowFactor = PerformPointShadowMapping(projectedCoords, g_LCluster_ProjectionTransform[projectionIndex], "
                + "g_LCluster_PointProjection[projectionIndex], lightExtra.w, shadowNoisePosition, projectedCoordsDx, "
                + "projectedCoordsDy);\n\t\t\t}\n\t\t}\n\n#if SHADOW_PCSS_ACTIVE\n",
            "\t\tuint lightIndex = g_LClusterData[clusterOffset + pointSpotCount + tubeIndex];\n",
            "metallic, 1.0);\n\t}\n}\n\tvec3 unbiasedShadowWorldPos = shadowWorldPos;\n{\n\tconst uint i = 0u;\n"
                + "#if SHADOW_PCSS_ACTIVE\n\tfloat dNL = GetShadowLightNormalFactor(normal, g_LDirectional_Direction[i].xyz);\n"
                + "\tif (dNL > 0.0)\n#endif\n\t{\n"
                + "\t\tshadowWorldPos = ApplyPuppetShadowReceiverBias(unbiasedShadowWorldPos, g_LDirectional_Direction[i].xyz, "
                + "shadowReceiverBias);\n\t\tconst uint p1 = 0u;\n\t\tconst uint p2 = 1u;\n\t\tconst uint p3 = 2u;\n"
                + "\t\tvec4 projectedCoords1 = CalculateProjectedCoordsCascades(shadowWorldPos, g_LFeature_ShadowProjection[p1]);\n",
            "\t\tshadowFactor = mix(shadowFactor, 1.0, projectedCoords2.w * CalculateLastShadowCascadeFade(projectedCoords3.xy));\n"
                + "#if SHADOW_PCSS_ACTIVE\n",
        ])
        XCTAssertTrue(output.hasSuffix(
            "metallic, shadowFactor);\n#endif\n\t}\n}\n{\n\tconst uint i = 1u;\n"
                + "\tlight += ComputePBRLightShadowInfinite(normal, g_LDirectional_Direction[i].xyz, viewVector, color, "
                + "g_LDirectional_Color[i].rgb, specularTint, ambient, roughness, metallic, 1.0);\n}\n\treturn light;\n}\n"
        ))
        XCTAssertFalse(output.contains("PerformShadowMapping(projectedCoords, g_LCluster_ProjectionTransform"))
    }

    func testShadowsWithoutPuppetDepthUseTheUnbiasedReceiver() throws {
        let output = try generate(["LIGHTING": "1", "LIGHTS_SHADOW_MAPPING_QUALITY": "1",
                                   "LIGHTS_DIRECTIONAL": "0", "LIGHTS_DIRECTIONAL_SHADOW": "1"])
        let declarations = "uniform mat4 g_LCluster_Projection[8];\nuniform vec4 g_LCluster_ProjectionTransform[8];\n"
            + "uniform vec4 g_LCluster_PointProjection[8];\nuniform vec4 g_LCluster_Counts;\n"
            + "uniform mat4 g_LFeature_ShadowProjection[3];\n"
        XCTAssertTrue(output.contains(declarations))
        assertInOrder(output, [
            "\t\t\t\t\tshadowFactor = PerformShadowMapping(projectedCoords, g_LCluster_ProjectionTransform[projectionIndex], ",
            "\t\t\t\tvec4 projectedCoords = CalculateProjectedCoordsPoint(shadowWorldPos, lightOrigin.xyz, ",
            "metallic, 1.0);\n\t}\n}\n{\n\tconst uint i = 0u;\n#if SHADOW_PCSS_ACTIVE\n",
            "\t{\n\t\tconst uint p1 = 0u;\n",
        ])
        XCTAssertTrue(output.hasSuffix("metallic, shadowFactor);\n#endif\n\t}\n}\n\treturn light;\n}\n"))
        for absent in ["ApplyPuppetShadowReceiverBias", "unbiasedShadowWorldPos", "uniform vec4 g_LDirectional_", "g_LClusterData"] {
            XCTAssertFalse(output.contains(absent), absent)
        }
    }

    func testOnlyLightingV1WithLightingOnGeneratesAndTheDirectionalCountIsRequired() throws {
        XCTAssertEqual(try generate(["LIGHTS_DIRECTIONAL": "1"]), "")
        XCTAssertEqual(try generate(["LIGHTING": "0", "LIGHTS_DIRECTIONAL": "1"]), "")
        XCTAssertEqual(try Latin1.string(WPELightingV1Generator.generate(
            argument: Array("LightingV2".utf8), defines: [Array("LIGHTING".utf8): Array("1".utf8)]
        )), "")
        XCTAssertThrowsError(try generate(["LIGHTING": "1"])) { error in
            XCTAssertEqual(error as? WPEHLSLRewriteError, .missingDefine("LIGHTS_DIRECTIONAL"))
        }
    }
}
