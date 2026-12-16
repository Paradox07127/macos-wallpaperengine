import Foundation
@testable import LiveWallpaperProWPE
import XCTest

final class ParityProgramShadowCasterTests: XCTestCase {
    private func assets() throws -> WPEParityProgramAssets {
        let root = try CorpusFixtures.url("WPE_ASSETS_DIR")
        return WPEParityProgramAssets(sceneDirectory: URL(fileURLWithPath: "/nonexistent"), assetRoots: [root])
    }

    func testCoverageFoliageCastsThroughItsNamedCasterWithTheAlbedoAndConstants() throws {
        let material = WPEParityProgramMaterial(shader: "foliage4", blending: .alphaToCoverage,
                                                combos: ["leavesuvmode": 2, "LIGHTING": 1], textures: [0: "models/leaf"],
                                                constants: ["foliagespeedleaves": [3]])
        let caster = try XCTUnwrap(WPEParityProgramScene.shadowCaster(material, assets: assets()))
        XCTAssertEqual(caster, WPEParitySceneMaterialSource(
            materialPath: "materials/util/shadowcaster.json",
            combos: ["SKINNING": 0, "MORPHING": 0, "MORPHING_NORMALS": 0, "BONECOUNT": 0, "LEAVESUVMODE": 2,
                     "NATIVEBLENDPREP": 2],
            shader: "shadowcasterfoliage4", textures: [0: "models/leaf"], constants: ["foliagespeedleaves": [3]]
        ))
    }

    func testOpaqueGenericFallsBackToTheShadowcasterWithTheDefaultAlbedo() throws {
        let material = WPEParityProgramMaterial(shader: "generic4", combos: ["UVSCROLLING": 1])
        let caster = try XCTUnwrap(WPEParityProgramScene.shadowCaster(material, assets: assets()))
        XCTAssertEqual(caster.shader, "shadowcaster")
        XCTAssertEqual(caster.combos, ["SKINNING": 0, "MORPHING": 0, "MORPHING_NORMALS": 0, "BONECOUNT": 0,
                                       "UVSCROLLING": 1])
        XCTAssertEqual(caster.textures, [0: "util/white"])
    }

    func testFurCastsThroughItsOwnCasterAndTranslucentMeshesCastNothing() throws {
        let fur = try XCTUnwrap(WPEParityProgramScene.shadowCaster(WPEParityProgramMaterial(shader: "fur4"),
                                                                   assets: assets()))
        XCTAssertEqual(fur.shader, "shadowcasterfur4")
        XCTAssertNil(fur.combos["NATIVEBLENDPREP"])
        XCTAssertNil(try WPEParityProgramScene.shadowCaster(
            WPEParityProgramMaterial(shader: "generic4", blending: .translucent), assets: assets()
        ))
    }
}
