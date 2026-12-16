@testable import LiveWallpaperProWPE
import simd
import XCTest

final class ParityLightClusterTests: XCTestCase {
    private typealias View = WPEParityUniformLights.ClusterView

    private static let ortho = View(viewProjection: simd_float4x4(rows: [
        SIMD4(0.02, 0, 0, -1), SIMD4(0, 0.02, 0, -1), SIMD4(0, 0, 0.00025, 0.5), SIMD4(0, 0, 0, 1),
    ]), depthRange: nil, viewport: SIMD2(100, 100))

    private static let perspective = View(viewProjection: simd_float4x4(rows: [
        SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, -1.0101, -1.0101), SIMD4(0, 0, -1, 0),
    ]), depthRange: SIMD2(1, 100), viewport: SIMD2(64, 64))

    private func lights(_ objects: String, general: String = "{}", quality: Int32 = 0, view: View = ortho,
                        script: (inout WPEParitySceneState) -> Void = { _ in }) throws -> WPEParityUniformLights {
        let document = try ParityCameraFixture.document(json: """
        {"camera":{"eye":"0 0 0","center":"0 0 -1","up":"0 1 0"},"general":\(general),"objects":[\(objects)]}
        """)
        let transforms = WPEParityLayerTransformSet(document: document, renderTargetSize: SIMD2(100, 100))
        var state = WPEParitySceneState(document: document, hdr: false)
        script(&state)
        return WPEParityUniformLights(document: document, transforms: transforms, state: state, shadowQuality: quality,
                                      view: view)
    }

    private func assertClose(_ lhs: [SIMD4<Float>], _ rhs: [SIMD4<Float>], accuracy: Float = 1e-4,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(lhs.count, rhs.count, file: file, line: line)
        for (left, right) in zip(lhs, rhs) {
            XCTAssertLessThan(simd_reduce_max(simd_abs(left - right)), accuracy, "\(left) != \(right)", file: file,
                              line: line)
        }
    }

    func testGridAndDepthSlicesFollowTheViewport() throws {
        let landscape = View(viewProjection: matrix_identity_float4x4, depthRange: SIMD2(0.1, 10000),
                             viewport: SIMD2(1920, 1080))
        let wide = try lights("", view: landscape)
        XCTAssertEqual(wide.gridParams, SIMD4(24, 14, 1920, 1080))
        XCTAssertEqual(wide.zParams.x, 8 / log(Float(100_000)), accuracy: 1e-6)
        XCTAssertEqual(wide.zParams.y, 1.6, accuracy: 1e-5)
        XCTAssertEqual(wide.zParams.z, 7)
        XCTAssertEqual(wide.clusterData.count, 24 * 14 * 8)
        let portrait = try lights("", view: View(viewProjection: matrix_identity_float4x4, depthRange: SIMD2(1, 1.5),
                                                 viewport: SIMD2(1080, 1920)))
        XCTAssertEqual(portrait.gridParams, SIMD4(14, 24, 1080, 1920))
        XCTAssertEqual(portrait.zParams.x, 8 / log(Float(2)), accuracy: 1e-5, "far is raised to twice near")
        let flat = try lights("")
        XCTAssertEqual(flat.gridParams, SIMD4(24, 24, 100, 100))
        XCTAssertEqual(flat.zParams, .zero)
        XCTAssertEqual(flat.clusterData.words, [UInt32](repeating: 576, count: 576))
    }

    func testOrthographicLightCoversItsTilesAndOffscreenLightsAreDropped() throws {
        let cluster = try lights("""
        {"id":1,"light":"lpoint","origin":"500 50 0","radius":10},
        {"id":2,"light":"lpoint","origin":"50 50 0","radius":10},
        {"id":3,"light":"lpoint","origin":"95 5 0","radius":2}
        """)
        XCTAssertEqual(cluster.counts, SIMD4(2, 0, 0, 0))
        XCTAssertEqual(cluster.clusterOrigin, [SIMD4(50, 50, 0, 10), SIMD4(95, 5, 0, 2)])
        let data = cluster.clusterData.words
        XCTAssertEqual(data.count, 576 + 36 + 4)
        XCTAssertEqual(data[8 + 9 * 24], 576)
        XCTAssertEqual(data[9 + 9 * 24], 1 << 20 | 576)
        XCTAssertEqual(data[14 + 9 * 24], 1 << 20 | 581)
        XCTAssertEqual(data[9 + 10 * 24], 1 << 20 | 582)
        XCTAssertEqual(data[14 + 14 * 24], 1 << 20 | 611)
        XCTAssertEqual(data[15 + 14 * 24], 612)
        XCTAssertEqual(data[22 + 22 * 24], 1 << 20 | 612)
        XCTAssertEqual(data[23 + 23 * 24], 1 << 20 | 615)
        XCTAssertEqual(data[22 + 23 * 24], 1 << 20 | 614)
        XCTAssertEqual(Array(data[576 ..< 612]), [UInt32](repeating: 0, count: 36))
        XCTAssertEqual(Array(data[612...]), [1, 1, 1, 1])
    }

    func testPerspectiveLightCoversItsDepthSlicesAndLightsBehindTheEyeAreDropped() throws {
        let cluster = try lights("""
        {"id":1,"light":"lpoint","origin":"0 0 5","radius":1},
        {"id":2,"light":"lpoint","origin":"0 0 -10","radius":1}
        """, view: Self.perspective)
        XCTAssertEqual(cluster.counts.x, 1)
        XCTAssertEqual(cluster.zParams, SIMD4(8 / log(Float(100)), 0, 7, 0))
        let data = cluster.clusterData.words
        XCTAssertEqual(data.count, 4608 + 32)
        func cell(_ x: Int, _ y: Int, _ z: Int) -> UInt32 {
            data[x + (z * 24 + y) * 24]
        }
        XCTAssertEqual(cell(9, 10, 3), 4608)
        XCTAssertEqual(cell(10, 10, 3), 1 << 20 | 4608)
        XCTAssertEqual(cell(13, 13, 3), 1 << 20 | 4623)
        XCTAssertEqual(cell(10, 10, 4), 1 << 20 | 4624)
        XCTAssertEqual(cell(13, 13, 4), 1 << 20 | 4639)
        XCTAssertEqual(cell(10, 10, 5), 4640)
        XCTAssertEqual(cell(10, 10, 2), 4608)
    }

    func testShadowSlotsFollowLightOrderWithinABudgetOfThree() throws {
        let objects = """
        {"id":1,"light":"lspot","origin":"50 50 0","radius":10,"castshadow":true},
        {"id":2,"light":"lpoint","origin":"50 50 0","radius":10,"castshadow":true},
        {"id":3,"light":"lspot","origin":"50 50 0","radius":10,"castshadow":false},
        {"id":4,"light":"lpoint","origin":"50 50 0","radius":10,"castshadow":true},
        {"id":5,"light":"lspot","origin":"50 50 0","radius":10,"castshadow":true},
        {"id":6,"light":"ltube","origin":"50 50 0","radius":10,"castshadow":true}
        """
        let shadowed = try lights(objects, quality: 2)
        XCTAssertEqual(shadowed.clusterExtra.map(\.y), [5, 1, 0, 1, 0, 0])
        XCTAssertEqual(shadowed.clusterExtra.map(\.z), [0, 1, 0, 2, 0, 0])
        XCTAssertEqual(shadowed.counts, SIMD4(5, 1, 3, 0))
        XCTAssertEqual(shadowed.shadowCasters.map(\.light.id), ["1", "2", "4"])
        XCTAssertEqual(shadowed.shadowCasters.map(\.kind), [.spot, .point, .point])
        XCTAssertEqual(shadowed.shadowCasters.map(\.slot), [0, 1, 2])
        XCTAssertEqual(shadowed.shadowCasters.map(\.index), [0, 1, 3])
        let plain = try lights(objects)
        XCTAssertEqual(plain.clusterExtra.map(\.y), [0, 0, 0, 0, 0, 0])
        XCTAssertEqual(plain.counts.z, 0)
        XCTAssertTrue(plain.shadowCasters.isEmpty)
    }

    func testDirectionalCascadeParamsUseTheSplitTable() throws {
        let objects = """
        {"id":1,"light":"ldirectional","color":"1 0 0","intensity":2,"castshadow":true,"penumbra":2,
         "cascadedistance0":0.3,"cascadedistance1":0.4,"cascadedistance2":8},
        {"id":2,"light":"ldirectional","color":"0 1 0","intensity":1,"scale":"3 4 5"}
        """
        let general = #"{"lightconfig":{"directional":3,"directionalshadow":1}}"#
        let shadowed = try lights(objects, general: general, quality: 2)
        assertClose(shadowed.shadowParams, [SIMD4(1.4, 1.6 / 0.3, 0, 0), SIMD4(1.4, 4, 0, 0), SIMD4(1.4, 1.5, 0, 0)])
        XCTAssertEqual(shadowed.directionalColor, [SIMD4(2, 0, 0, 0), SIMD4(0, 1, 0, 0), .zero])
        XCTAssertEqual(shadowed.directionalDirection, [SIMD3(-1, 0, 0), SIMD3(-3, 0, 0), SIMD3(0, 1, 0)])
        XCTAssertEqual(shadowed.shadowCasters.map(\.kind), [.directional])
        let plain = try lights(objects, general: general)
        XCTAssertTrue(plain.shadowParams.isEmpty)
        XCTAssertEqual(plain.directionalColor, [SIMD4(2, 0, 0, 0), SIMD4(0, 1, 0, 0), .zero])
    }

    func testNegativeAuthoredRadiusKeepsTheLightButCoversNoCell() throws {
        let cluster = try lights(#"{"id":1,"light":"lpoint","origin":"50 50 0","radius":-10}"#)
        XCTAssertEqual(cluster.counts, SIMD4(1, 0, 0, 0))
        XCTAssertEqual(cluster.clusterOrigin, [SIMD4(50, 50, 0, -10)])
        XCTAssertEqual(cluster.clusterData.words, [UInt32](repeating: 576, count: 576))
    }

    func testNegativeScriptRadiusKeepsTheLightButCoversNoCell() throws {
        let cluster = try lights(#"{"id":1,"light":"lspot","origin":"50 50 0","radius":10}"#) { state in
            state.setScriptField("radius", of: "1", to: .vector(SIMD4(-10, 0, 0, 0)), invalidating: .none)
        }
        XCTAssertEqual(cluster.counts, SIMD4(1, 0, 0, 0))
        XCTAssertEqual(cluster.clusterOrigin, [SIMD4(50, 50, 0, -10)])
        XCTAssertEqual(cluster.clusterData.words, [UInt32](repeating: 576, count: 576))
    }

    func testSpotConeScaleAndPenumbraTerms() throws {
        let cluster = try lights("""
        {"id":1,"light":"lspot","origin":"50 50 0","scale":"2 3 4","radius":10,"innercone":20,"outercone":60},
        {"id":2,"light":"lspot","origin":"50 50 0","radius":10,"innercone":30,"outercone":30,"penumbra":2},
        {"id":3,"light":"lpoint","origin":"50 50 0","radius":10,"penumbra":3}
        """)
        let degrees = Float.pi / 180
        let scale = 1 / (cos(20 * degrees) - cos(60 * degrees))
        assertClose(cluster.clusterDirection, [SIMD4(1, 0, 0, scale), SIMD4(1, 0, 0, 1000), .zero], accuracy: 1e-3)
        assertClose(cluster.clusterExtra, [
            SIMD4(-cos(60 * degrees) * scale, 0, 0, 0.7 / 3),
            SIMD4(-cos(30 * degrees) * 1000, 0, 0, 1.4),
            SIMD4(1, 0, 0, 1.05),
        ], accuracy: 1e-3)
    }

    func testTubesFollowPointAndSpotLightsInTheClusterLists() throws {
        let cluster = try lights("""
        {"id":1,"light":"ltube","origin":"50 50 0","color":"1 .5 .25","intensity":4,"radius":9,"exponent":3},
        {"id":2,"light":"lpoint","origin":"50 50 0","radius":10}
        """)
        XCTAssertEqual(cluster.counts, SIMD4(1, 1, 0, 0))
        XCTAssertEqual(cluster.clusterColor[1], SIMD4(4, 2, 1, 3))
        XCTAssertEqual(cluster.clusterOrigin[1], SIMD4(50, 50, 0, 9))
        XCTAssertEqual(cluster.clusterDirection[1], SIMD4(52, 50, 0, 0))
        XCTAssertEqual(cluster.clusterExtra[1], SIMD4(1, 0, 0, 0))
        let header = cluster.clusterData.words[12 + 12 * 24]
        XCTAssertEqual(header >> 20, 1 << 6 | 1)
        let offset = Int(header & 0xFFFFF)
        XCTAssertEqual(Array(cluster.clusterData.words[offset ... offset + 1]), [0, 1])
        guard case let .vector(counts)? = cluster.values["g_LCluster_Counts"],
              case let .array(origins)? = cluster.values["g_LCluster_Origin"] else {
            return XCTFail("missing linear light list")
        }
        XCTAssertEqual(counts, [1, 1, 0, 0])
        XCTAssertEqual(origins.count, 2)
    }
}

private extension WPEParityUniformLights.ClusterData {
    var words: [UInt32] {
        var cursors: [UInt32] = []
        return [UInt32](unsafeUninitializedCapacity: count) { buffer, initialized in
            write(to: buffer, cursors: &cursors)
            initialized = count
        }
    }
}
