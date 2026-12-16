import Foundation
@testable import LiveWallpaperProWPE
import XCTest

final class ParityProgramVolumetricBindingTests: XCTestCase {
    private typealias R = WPEParitySceneResource

    func testShadowedVolumesSampleTheAtlasDepthAndExitDepthInTheirMaterialSlots() throws {
        let root = try CorpusFixtures.url("WPE_ASSETS_DIR")
        let document = try WPESceneDocumentParser.parse(data: Data("""
        {"camera":{"eye":"0 0 0","center":"0 0 -1","up":"0 1 0"},"general":{},"objects":[
         {"id":1,"light":"lpoint","castvolumetrics":true,"castshadow":true,"radius":5,"origin":"0 0 -3"},
         {"id":2,"light":"lspot","castvolumetrics":true,"castshadow":true,"radius":5}]}
        """.utf8), userValues: [:])
        let scene = WPEParityProgramScene(document: document,
                                          assets: WPEParityProgramAssets(sceneDirectory: URL(fileURLWithPath: "/nonexistent"),
                                                                         assetRoots: [root]),
                                          settings: WPEParityProgramSettings(shadowQuality: 3, volumetricsQuality: 2))
        XCTAssertEqual(scene.scene.volumetricLights.map(\.castsShadow), [true, true])
        let frame = try WPEParityFrameComposer.compose(scene: scene.scene, post: scene.postProcess)
        let bindings = WPEParityProgramBuilder.bindings(frame: frame, scene: scene)
        var checked: Set<String> = []
        for (index, draw) in frame.draws {
            guard case let .scene(draw) = draw, draw.shader == "volumetricsfront" else { continue }
            let textures = try XCTUnwrap(bindings[index], draw.pass.rawValue).textures
            XCTAssertEqual(textures[0], .resource(R.shadowAtlas), draw.pass.rawValue)
            XCTAssertEqual(textures[1], .resource(R.fullDepthBuffer), draw.pass.rawValue)
            XCTAssertEqual(textures[3], .resource(R.volumetricsSingle), draw.pass.rawValue)
            checked.insert(draw.pass.rawValue)
        }
        XCTAssertEqual(checked, ["volumetrics/1/fullscreen", "volumetrics/1/front", "volumetrics/2/fullscreen",
                                 "volumetrics/2/front"])
    }
}
