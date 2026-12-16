import Foundation
@testable import LiveWallpaperProWPE
import XCTest

final class WPEShaderFrontendAssetTests: XCTestCase {
    private struct DirectorySources: WPEShaderSourceProviding {
        let root: URL

        func shaderSource(named name: String) -> [UInt8]? {
            FileManager.default.contents(atPath: root.appendingPathComponent(name).path).map(Array.init)
        }
    }

    func testEngineLightingShadersRewriteWithTheClusteredGenerator() throws {
        guard let path = ProcessInfo.processInfo.environment["WPE_ASSETS_DIR"], !path.isEmpty else {
            throw XCTSkip("set WPE_ASSETS_DIR to a WPE 2.9.50 assets directory")
        }
        let sources = DirectorySources(root: URL(fileURLWithPath: path))
        let rewriter = WPEHLSLRewriter(sources: sources)
        for shader in ["genericimage4", "genericparticle", "generic4", "chroma4"] {
            let geometry = "shaders/\(shader).geom"
            let names = WPEHLSLProgramSources(
                vertex: "shaders/\(shader).vert",
                geometry: sources.shaderSource(named: geometry) == nil ? nil : geometry,
                fragment: "shaders/\(shader).frag"
            )
            for quality in ["0", "2"] {
                let defines = [
                    ("LIGHTING", "1"), ("LIGHTS_DIRECTIONAL", "1"), ("LIGHTS_DIRECTIONAL_SHADOW", "1"),
                    ("LIGHTS_SHADOW_MAPPING_QUALITY", quality),
                ].map { WPEShaderDefine(name: $0.0, value: $0.1) }
                let program = try rewriter.rewrite(names, defines: defines, geometryShadersEnabled: true)
                let fragment = Latin1.string(program.fragment ?? [])
                XCTAssertTrue(fragment.contains("vec3 PerformLighting_V1(vec3 worldPos, "), "\(shader) quality \(quality)")
                XCTAssertFalse(
                    fragment.contains("PerformShadowMapping(projectedCoords, g_LFeature_ShadowProjectionTransform[i])"),
                    "\(shader) quality \(quality)"
                )
            }
        }
    }
}
