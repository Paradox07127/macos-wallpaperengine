@testable import LiveWallpaperProWPE
import simd
import XCTest

final class ParityLightsTests: XCTestCase {
    func testColdGeneralColorReaderReachesLightingUniforms() throws {
        // 199780 binds both colours to 1a4230: numeric broadcast and a NUL-terminated ASCII-space scan.
        let cases: [(source: String, resolved: WPESceneJSONValue, expected: [Float])] = [
            ("0.5", .number(0.5), [0.5, 0.5, 0.5]),
            (#""1 2""#, .string("1 2"), [1, 2, 0]),
            (#"" 1 2 3""#, .string(" 1 2 3"), [1, 1, 2]),
            (#""1\u0000 2 3""#, .string("1\u{0} 2 3"), [1, 0, 0]),
            (#""1 2 3""#, .string("1 2 3"), [1, 2, 3]),
            (#""""#, .string(""), [0, 0, 0]),
            ("true", .bool(true), [0, 0, 0]),
            ("[1,2,3]", .array([.number(1), .number(2), .number(3)]), [0, 0, 0]),
        ]
        let frame = WPEParityUniformFrame(
            clock: WPEParityClock(), daytime: 0, screen: WPEParityUniformScreen(clientWidth: 200, clientHeight: 100),
            pointer: WPEParityUniformPointer(), parallax: WPEParityUniformParallax(),
            eyePosition: .zero, view: matrix_identity_float4x4
        )
        for sample in cases {
            let document = try ParityCameraFixture.document(json: """
            {"camera":{"eye":"0 0 0","center":"0 0 -1","up":"0 1 0"},
             "general":{"ambientcolor":\(sample.source),"skylightcolor":\(sample.source)},"objects":[]}
            """)
            for name in ["ambientcolor", "skylightcolor"] {
                XCTAssertEqual(document.resolvedGeneralJSON[name], sample.resolved, "resolved \(name): \(sample.source)")
            }
            let lights = WPEParityUniformLights(document: document)
            var lit = frame
            lit.lights = lights
            let values = WPEParityUniformSet.values(frame: lit, draw: WPEParityUniformDraw(matrices: .effectPass))
            for name in ["g_LightAmbientColor", "g_LightSkylightColor"] {
                guard case let .vector(actual)? = values[name] else {
                    XCTFail("missing lighting uniform \(name)")
                    continue
                }
                XCTAssertEqual(actual, sample.expected, "\(name): \(sample.source)")
            }
        }
    }

    func testTubeUsesNativeTypeAndBothWorldEndpoints() throws {
        let document = try ParityCameraFixture.document(json: """
        {"camera":{"eye":"0 0 0","center":"0 0 -1","up":"0 1 0"},
         "general":{"lightconfig":{"tube":2}},
         "objects":[
          {"id":10,"origin":"10 20 30","scale":"2 3 4"},
          {"id":1,"light":"ltube","parent":10,"origin":"1 2 3","color":"1 .5 .25",
           "intensity":4,"radius":9,"exponent":3,"controlpoint":"2 -1 .5"},
          {"id":2,"light":"ltube","origin":"4 5 6"},
          {"id":3,"light":"ltube","origin":"99 99 99"},
          {"id":4,"light":"ldirectional"}]}
        """)
        XCTAssertEqual(document.lightObjects[0].type, .tube)
        var transforms = WPEParityLayerTransformSet(document: document, renderTargetSize: SIMD2(200, 100))
        var state = WPEParitySceneState(document: document, hdr: false)
        var lights = WPEParityUniformLights(document: document, transforms: transforms, state: state, view: Self.wide)
        assertEqual(lights.clusterColor, [SIMD4(4, 2, 1, 3), SIMD4(0, 0, 0, 2), SIMD4(0, 0, 0, 2)])
        assertEqual(lights.clusterOrigin, [SIMD4(12, 26, 42, 9), SIMD4(4, 5, 6, 1), SIMD4(99, 99, 99, 1)])
        assertEqual(lights.clusterDirection, [SIMD4(16, 23, 44, 0), SIMD4(6, 5, 6, 0), SIMD4(101, 99, 99, 0)])
        guard case let .array(packed)? = lights.values["g_LCluster_Direction"] else {
            return XCTFail("missing tube endpoint array")
        }
        XCTAssertEqual(packed.count, 3)
        for (entry, expected) in zip(packed, [[Float](arrayLiteral: 16, 23, 44, 0), [6, 5, 6, 0]]) {
            guard case let .vector(actual) = entry else { return XCTFail("malformed tube endpoint") }
            XCTAssertEqual(actual, expected)
        }
        state.setScriptField("controlpoint", of: "1", to: .vector(SIMD4(1, 2, 3, 0)), invalidating: .lighting)
        transforms.setTransform("10", origin: SIMD3(20, 30, 40), angles: .zero, scale: SIMD3(3, 4, 5))
        transforms.refreshWorlds()
        lights = WPEParityUniformLights(document: document, transforms: transforms, state: state, view: Self.wide)
        assertEqual(Array(lights.clusterOrigin.prefix(2)), [SIMD4(23, 38, 55, 9), SIMD4(4, 5, 6, 1)])
        assertEqual(Array(lights.clusterDirection.prefix(2)), [SIMD4(26, 46, 70, 0), SIMD4(6, 5, 6, 0)])
        state.set(.visible, of: "10", to: .zero)
        lights = WPEParityUniformLights(document: document, transforms: transforms, state: state, view: Self.wide)
        assertEqual(lights.clusterOrigin, [SIMD4(4, 5, 6, 1), SIMD4(99, 99, 99, 1)])
    }

    func testPlainPointDoesNotAliasShaderLpoint() throws {
        let document = try ParityCameraFixture.document(json: """
        {"camera":{"eye":"0 0 0","center":"0 0 -1","up":"0 1 0"},
         "general":{"lightconfig":{"point":1}},
         "objects":[{"id":1,"light":"point","color":"1 1 1","intensity":2}]}
        """)
        XCTAssertEqual(document.lightObjects[0].type, .unknown("point"))
        let transforms = WPEParityLayerTransformSet(document: document, renderTargetSize: SIMD2(200, 100))
        XCTAssertTrue(WPEParityUniformLights(document: document, transforms: transforms, state: nil, view: Self.wide)
            .clusterColor.isEmpty)
    }

    func testLiveLightFieldsAncestorVisibilityAndAmbientAreOneSnapshot() throws {
        let document = try ParityCameraFixture.document(json: """
        {"camera":{"eye":"0 0 0","center":"0 0 -1","up":"0 1 0"},
         "general":{"lightconfig":{"point":1,"spot":1,"directional":1}},
         "objects":[
          {"id":10,"origin":"10 20 30","visible":false},
          {"id":1,"light":"lpoint","parent":10,"origin":"1 2 3"},
          {"id":2,"light":"lspot","origin":"4 5 6","scale":"2 3 4"},
          {"id":3,"light":"ldirectional","scale":"3 4 5"}]}
        """)
        var transforms = WPEParityLayerTransformSet(document: document, renderTargetSize: SIMD2(200, 100))
        var state = WPEParitySceneState(document: document, hdr: false)
        var lights = WPEParityUniformLights(document: document, transforms: transforms, state: state, view: Self.wide)
        XCTAssertEqual(lights.clusterOrigin.count, 1)
        XCTAssertEqual(lights.ambient, .zero)
        XCTAssertEqual(lights.skylight, .zero)
        XCTAssertEqual(document.lightObjects[0].radius, 1)
        XCTAssertEqual(document.lightObjects[0].intensity, 0)
        XCTAssertEqual(document.lightObjects[1].innerConeDegrees, 20)
        XCTAssertEqual(document.lightObjects[1].outerConeDegrees, 30)
        state.set(.visible, of: "10", to: SIMD4(1, 0, 0, 0))
        state.set(.color, of: "1", to: SIMD4(0.25, 0.5, 1, 0))
        for (name, value) in [("intensity", Float(4)), ("radius", 9), ("exponent", 3)] {
            state.setScriptField(name, of: "1", to: .vector(SIMD4(value, 0, 0, 0)), invalidating: .lighting)
        }
        state.setScriptField("ambientcolor", of: "", to: .vector(SIMD4(0.1, 0.2, 0.3, 0)), invalidating: .lighting)
        transforms.setTransform("10", origin: SIMD3(20, 30, 40), angles: .zero, scale: .one)
        transforms.refreshWorlds()
        lights = WPEParityUniformLights(document: document, transforms: transforms, state: state, view: Self.wide)
        assertEqual(lights.clusterColor, [SIMD4(1, 2, 4, 3), SIMD4(0, 0, 0, 2)])
        assertEqual(lights.clusterOrigin, [SIMD4(21, 32, 43, 9), SIMD4(4, 5, 6, 1)])
        XCTAssertEqual(lights.ambient, SIMD3(0.1, 0.2, 0.3))
        XCTAssertEqual(lights.clusterDirection[1].x, 1, "a spot axis is normalized")
        let scale = 1 / (cos(20 * Float.pi / 180) - cos(30 * Float.pi / 180))
        XCTAssertEqual(lights.clusterDirection[1].w, scale, accuracy: 1e-3)
        XCTAssertEqual(lights.clusterExtra[1].x, -cos(30 * Float.pi / 180) * scale, accuracy: 1e-3)
        XCTAssertEqual(lights.directionalDirection, [SIMD3(-3, 0, 0)])
        state.set(.visible, of: "10", to: .zero)
        lights = WPEParityUniformLights(document: document, transforms: transforms, state: state, view: Self.wide)
        XCTAssertEqual(lights.clusterOrigin.count, 1)
        XCTAssertEqual(lights.ambient, SIMD3(0.1, 0.2, 0.3), "light visibility never restores a static ambient value")
    }

    /// 3470948192's two directional lights under the `sd` model (14) and group 55, as authored.
    private static let scene = """
    {"camera": {"center": "0.32276 -0.01105 -0.52150", "eye": "-0.05628 0.03727 0.40262", "up": "0 1 0"},
     "general": {"orthogonalprojection": null, "fov": 50, "nearz": 0.1, "farz": 10000,
                 "ambientcolor": "1 1 1", "skylightcolor": "1 1 1", "lightconfig": {"directional": 2}},
     "objects": [
      {"id": 55, "name": "", "origin": "0.01 0 0", "angles": "0 0 0"},
      {"id": 14, "name": "sd", "model": "models/sd/sd.mdl", "parent": 55, "origin": "0.02 0 0",
       "angles": "3.14159 -1.57079 3.14159", "scale": "0.05 0.05 0.05"},
      {"id": 174, "light": "ldirectional", "parent": 14, "color": "1.00000 0.92549 0.89412", "intensity": 9.8400002,
       "radius": 50, "origin": "-6.95465 -5.95795 48.54903", "angles": "3.06187 1.30289 3.09024",
       "scale": "7.04461 9.99722 9.00063"},
      {"id": 75, "light": "ldirectional", "parent": 14, "color": "1.00000 0.91765 0.87059", "intensity": 8.9499998,
       "radius": 1.93, "origin": "-12.84633 -10.12890 140.86674", "angles": "0.01006 1.19415 -0.01802",
       "scale": "6.93225 9.99991 9.24864"}
     ]}
    """

    func testLegacyPointLightsFillTheGenericShaderArraysAsWindowsDoes() throws {
        let document = try ParityCameraFixture.document(json: """
        {"camera":{"eye":"0 0 0","center":"0 0 -1","up":"0 1 0"},"general":{},
         "objects":[
          {"id":1,"light":"point","origin":"-1.110 2.460 0.335","color":"1 1 1","intensity":1.87,"radius":16.32},
          {"id":2,"light":"point","origin":"-1.105 4.002 0.347","color":"0.890 0.690 0.086","intensity":0.18,
           "radius":22.85}]}
        """)
        let lights = WPEParityUniformLights(
            document: document, transforms: WPEParityLayerTransformSet(document: document, renderTargetSize: SIMD2(200, 100)),
            state: WPEParitySceneState(document: document, hdr: false), view: Self.wide
        )
        XCTAssertEqual(lights.counts, .zero)
        let values = lights.values
        guard case let .array(positions)? = values["g_LightsPosition"],
              case let .array(colors)? = values["g_LightsColorRadius"] else {
            return XCTFail("legacy light arrays missing")
        }
        let expectedPositions: [[Float]] = [[-1.110, 2.460, 0.335], [-1.105, 4.002, 0.347], [0, 100, 0], [0, 100, 0]]
        let expectedColors: [[Float]] = [[1.87, 1.87, 1.87, 16.32], [0.1602, 0.1242, 0.01548, 22.85], [0, 0, 0, 1], [0, 0, 0, 1]]
        for (actual, expected) in zip(positions + colors, expectedPositions + expectedColors) {
            guard case let .vector(lanes) = actual, lanes.count == expected.count else {
                return XCTFail("unexpected element \(actual)")
            }
            for (lane, value) in zip(lanes, expected) {
                XCTAssertEqual(lane, value, accuracy: 1e-4)
            }
        }
        XCTAssertEqual(positions.count, 4)
        XCTAssertEqual(colors.count, 4)
    }

    func testLegacyLightSlotsFollowWindowsForTypesOverflowAndParents() throws {
        func legacy(_ objects: String) throws -> [SIMD3<Float>] {
            let document = try ParityCameraFixture.document(json: """
            {"camera":{"eye":"0 0 0","center":"0 0 -1","up":"0 1 0"},"general":{},"objects":[\(objects)]}
            """)
            let lights = WPEParityUniformLights(
                document: document,
                transforms: WPEParityLayerTransformSet(document: document, renderTargetSize: SIMD2(200, 100)),
                state: WPEParitySceneState(document: document, hdr: false), view: Self.wide
            )
            return lights.legacyPosition
        }
        func light(_ id: Int, _ type: String, x: Float, parent: Int? = nil) -> String {
            #"{"id":\#(id),"light":"\#(type)","origin":"\#(x) 1 0","color":"1 1 1","intensity":1,"radius":5"#
                + (parent.map { #","parent":\#($0)"# } ?? "") + "}"
        }
        XCTAssertEqual(try legacy([light(1, "spot", x: 1), light(2, "directional", x: 2)].joined(separator: ",")),
                       [SIMD3(1, 1, 0), SIMD3(2, 1, 0), SIMD3(0, 100, 0), SIMD3(0, 100, 0)])
        let six = (1 ... 6).map { light($0, "point", x: Float($0)) }.joined(separator: ",")
        XCTAssertEqual(try legacy(six), [SIMD3(6, 1, 0), SIMD3(2, 1, 0), SIMD3(3, 1, 0), SIMD3(4, 1, 0)])
        let parented = try legacy(#"{"id":9,"light":"lpoint","origin":"0.5 0.3 0","scale":"2 2 2","angles":"0 90 0"},"#
            + #"{"id":2,"light":"point","origin":"-1.110 2.460 0.335","parent":9}"#)
        XCTAssertEqual(parented[0].x, 2.0937, accuracy: 1e-3)
        XCTAssertEqual(parented[0].y, 5.22, accuracy: 1e-3)
        XCTAssertEqual(parented[0].z, 1.6845, accuracy: 1e-3)
    }

    private static let wide = WPEParityUniformLights.ClusterView(
        viewProjection: simd_float4x4(diagonal: SIMD4(0.001, 0.001, 0, 1)), depthRange: nil, viewport: SIMD2(200, 100)
    )

    private func assertEqual(_ lhs: [SIMD4<Float>], _ rhs: [SIMD4<Float>], file: StaticString = #filePath,
                             line: UInt = #line) {
        XCTAssertEqual(lhs.count, rhs.count, file: file, line: line)
        for (left, right) in zip(lhs, rhs) {
            XCTAssertLessThan(simd_reduce_max(simd_abs(left - right)), 1e-4, "\(left) != \(right)", file: file,
                              line: line)
        }
    }

    func testDirectionalLightsOf3470948192() throws {
        let document = try ParityCameraFixture.document(json: Self.scene)
        let transforms = WPEParityLayerTransformSet(document: document, renderTargetSize: SIMD2(1920, 1080))
        let lights = WPEParityUniformLights(document: document, transforms: transforms, state: nil, view: Self.wide)
        assertEqual(lights.directionalColor, [SIMD4(9.84, 9.10682, 8.79814, 0), SIMD4(8.95, 8.21297, 7.79178, 0)])
        assertEqual(lights.directionalDirection.map { SIMD4($0, 0) }, [
            SIMD4(-0.33966608, -0.00478421, 0.09311494, 0), SIMD4(-0.32231531, 0.00229887, -0.12746679, 0),
        ])
        XCTAssertNotNil(lights.values["g_LDirectional_Direction"])
        XCTAssertNil(lights.values["g_LCluster_Color"])
    }

    func testLightConfigCountsAndMasks() throws {
        let general = try ParityCameraFixture.document(json: """
        {"camera": {"center": "0 0 -1", "eye": "0 0 0", "up": "0 1 0"},
         "general": {"lightconfig": {"directional": 17, "directionalshadow": 3}}, "objects": []}
        """).sourceJSON["general"]
        let config = WPEParityLightConfig(general: general)
        XCTAssertEqual([config.directional, config.directionalShadow], [15, 0])
        var flags = WPEEngineComboFlags()
        config.apply(to: &flags)
        XCTAssertEqual(flags.directionalLights, 15)
        XCTAssertEqual(WPEParityLightConfig(general: general, shadowQuality: 1).directionalShadow, 1)

        // 088760 gates the 085f70 reader: direct numeric UInt32 range and integral finite Doubles.
        // Keep the large real last so an old conversion trap retains the preceding assertion failures.
        let cases: [(source: String, value: WPESceneJSONValue, expected: [Int32])] = [
            ("4294967295", .number(4_294_967_295), [15, 1]),
            ("4294967295.0", .number(4_294_967_295), [15, 1]),
            ("4294967296", .number(4_294_967_296), [0, 0]),
            ("4294967297", .number(4_294_967_297), [0, 0]),
            ("-1", .number(-1), [0, 0]),
            ("1.5", .number(1.5), [0, 0]),
            ("true", .bool(true), [0, 0]),
            (#"{"value":1}"#, .object(["value": .number(1)]), [0, 0]),
            ("1e100", .number(1e100), [0, 0]),
        ]
        for sample in cases {
            let document = try ParityCameraFixture.document(json: """
            {"camera":{"eye":"0 0 0","center":"0 0 -1","up":"0 1 0"},
             "general":{"lightconfig":{"directional":\(sample.source),"directionalshadow":\(sample.source)}},"objects":[]}
            """)
            let sourceGeneral = document.sourceJSON["general"]
            for name in ["directional", "directionalshadow"] {
                XCTAssertEqual(sourceGeneral?["lightconfig"]?[name], sample.value, "source \(name): \(sample.source)")
            }
            let counts = WPEParityLightConfig(general: sourceGeneral, shadowQuality: 1)
            XCTAssertEqual([counts.directional, counts.directionalShadow], sample.expected, sample.source)
        }
    }
}
