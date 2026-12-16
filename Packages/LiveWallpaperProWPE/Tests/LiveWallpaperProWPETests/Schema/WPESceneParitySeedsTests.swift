import Foundation
@testable import LiveWallpaperProWPE
import XCTest

final class WPESceneParitySeedsTests: XCTestCase {
    func testPrecacheMaterialsKeepOnlyMaterialsPrefixedStrings() throws {
        let general = try XCTUnwrap(WPESceneJSONValue(jsonValue: ["precache": [
            "materials/a.json", "models/b.json", 7, NSNull(), ["materials/nested.json"], "materialsx.json", "Materials/c.json",
        ]]))
        XCTAssertEqual(WPESceneParitySeeds(general: general, objects: []).precacheMaterials,
                       ["materials/a.json", "materialsx.json"])
        XCTAssertEqual(WPESceneParitySeeds(general: .object(["precache": .string("materials/a.json")]), objects: [])
            .precacheMaterials, [])
        XCTAssertEqual(WPESceneParitySeeds(general: .object([:]), objects: []).precacheMaterials, [])
    }

    func testSceneForcesReadGeneralGravityWindAndOrthogonalWidthWithNativeDefaults() throws {
        let defaults = WPESceneParitySeeds(general: .object([:]), objects: []).forces
        XCTAssertEqual(defaults.gravityDirection, SIMD3(0, -1, 0))
        XCTAssertEqual(defaults.gravityStrength, 1)
        XCTAssertFalse(defaults.windEnabled)
        XCTAssertEqual(defaults.windDirection, SIMD3(Float(bitPattern: 0x3F34_FDF4), Float(bitPattern: 0x3F34_FDF4), 0))
        XCTAssertEqual(defaults.windStrength, 1)
        XCTAssertEqual(defaults.orthogonalWidth, 0)
        let general = try XCTUnwrap(WPESceneJSONValue(jsonValue: [
            "gravitydirection": "1 0 0", "gravitystrength": ["value": 2.5], "windenabled": true,
            "winddirection": "0 0 1", "windstrength": 4, "orthogonalprojection": ["width": 256.9, "height": 128],
        ]))
        let forces = WPESceneParitySeeds(general: general, objects: []).forces
        XCTAssertEqual(forces.gravityDirection, SIMD3(1, 0, 0))
        XCTAssertEqual(forces.gravityStrength, 2.5)
        XCTAssertTrue(forces.windEnabled)
        XCTAssertEqual(forces.windDirection, SIMD3(0, 0, 1))
        XCTAssertEqual(forces.windStrength, 4)
        XCTAssertEqual(forces.orthogonalWidth, 256)
        let automatic = try XCTUnwrap(WPESceneJSONValue(jsonValue: [
            "windenabled": 1, "orthogonalprojection": ["auto": true, "width": 256, "height": 128],
        ]))
        XCTAssertFalse(WPESceneParitySeeds(general: automatic, objects: []).forces.windEnabled)
        XCTAssertEqual(WPESceneParitySeeds(general: automatic, objects: []).forces.orthogonalWidth, 0)
    }

    func testObjectHeaderReadsStringPathAndEnvelopedSequentialQueueMode() {
        let objects: [WPESceneJSONValue] = [
            .object(["path": .string("camera.json"), "queuemode": .string("sequential")]),
            .object(["path": .number(3), "queuemode": .object(["value": .string("sequential")])]),
            .object(["queuemode": .string("random")]),
            .object([:]),
        ]
        let headers = WPESceneParitySeeds(general: .object([:]), objects: objects).objects
        XCTAssertEqual(headers.map(\.path), ["camera.json", nil, nil, nil])
        XCTAssertEqual(headers.map(\.sequentialQueue), [true, true, false, false])
    }
}
