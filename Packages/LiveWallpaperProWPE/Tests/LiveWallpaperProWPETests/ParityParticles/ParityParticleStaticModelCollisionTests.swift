import Foundation
@testable import LiveWallpaperProWPE
import simd
import XCTest

final class ParityParticleStaticModelCollisionTests: XCTestCase {
    private typealias System = WPEParityParticleSystem

    private static let floor = WPEParityParticleStaticCollisionModel(model: WPEPuppetModel(version: 23, meshes: [
        WPEPuppetMesh(materialPath: "", vertices: [SIMD3<Float>(-1, 0, -1), SIMD3(-1, 0, 1), SIMD3(1, 0, 1), SIMD3(1, 0, -1)]
            .map { WPEPuppetVertex(position: $0, uv: .zero) }, indices: [0, 1, 2, 0, 2, 3], parts: []),
    ]))

    private func system(at origin: SIMD3<Float>, velocity: SIMD3<Float>, maxCount: Int = 1, size: Float = 4,
                        gravity: Float = 0, operators: String) -> System {
        System(json: ParityParticleTestSupport.json("""
        {"maxcount":\(maxCount),"emitter":[{"name":"sphererandom","rate":0,"instantaneous":1,"distancemax":0,
          "origin":"\(origin.x) \(origin.y) \(origin.z)"}],
         "initializer":[{"name":"lifetimerandom","min":100,"max":100},
           {"name":"sizerandom","min":\(size),"max":\(size)},
           {"name":"velocityrandom","min":"\(velocity.x) \(velocity.y) \(velocity.z)",
            "max":"\(velocity.x) \(velocity.y) \(velocity.z)"}],
         "operator":[{"name":"movement","gravity":"0 \(gravity) 0"},\(operators)]}
        """), rng: WPEParityMT19937(seed: 7), is3D: true)
    }

    private static func model(_ behavior: String, flags: Int = 0, precision: String = "precise") -> String {
        #"{"name":"collisionmodelstatic","bouncefactor":0.5,"collisionbehavior":"\#(behavior)","flags":\#(flags),"#
            + #""collisionprecision":"\#(precision)"}"#
    }

    private static func frame(_ model: WPEParityParticleStaticCollisionModel = floor, index: Int = 0,
                              objectMatrix: simd_float4x4 = matrix_identity_float4x4) -> WPEParityParticleFrameContext {
        WPEParityParticleFrameContext(objectMatrix: objectMatrix, staticCollisionModels: [index: model])
    }

    private func assertState(_ particles: System, position: SIMD3<Float>, velocity: SIMD3<Float>, deleted: Bool = false,
                             _ message: String, line: UInt = #line) {
        for axis in 0 ..< 3 {
            XCTAssertEqual(particles.position[0][axis], position[axis], accuracy: 1e-5, "\(message) position \(axis)",
                           line: line)
            XCTAssertEqual(particles.velocity[0][axis], velocity[axis], accuracy: 1e-5, "\(message) velocity \(axis)",
                           line: line)
        }
        XCTAssertEqual(particles.age[0] == particles.lifetime[0], deleted, message, line: line)
    }

    func testSegmentCrossingTheMeshFrontDispatchesEveryBehavior() {
        let velocity = SIMD3<Float>(1, -8, 0)
        let cases: [(name: String, position: SIMD3<Float>, velocity: SIMD3<Float>, deleted: Bool)] = [
            ("bounce", SIMD3(0.75, 0, 0), SIMD3(1, 4, 0), false),
            ("slide", SIMD3(0.75, 0, 0), SIMD3(1, 0, 0), false),
            ("stop", SIMD3(0.625, 0, 0), .zero, false),
            ("delete", SIMD3(0.625, 0, 0), velocity, true),
        ]
        for sample in cases {
            var hit = system(at: SIMD3(0.5, 1, 0), velocity: velocity, operators: Self.model(sample.name))
            XCTAssertTrue(hit.config.diagnostics.isEmpty, "\(hit.config.diagnostics)")
            hit.advance(dt: 0.25, frame: Self.frame())
            assertState(hit, position: sample.position, velocity: sample.velocity, deleted: sample.deleted, sample.name)
            var outside = system(at: SIMD3(1.5, 1, 0), velocity: velocity, operators: Self.model(sample.name))
            outside.advance(dt: 0.25, frame: Self.frame())
            assertState(outside, position: SIMD3(1.75, -1, 0), velocity: velocity, "\(sample.name) outside")
            var back = system(at: SIMD3(0.5, -1, 0), velocity: -velocity, operators: Self.model(sample.name))
            back.advance(dt: 0.25, frame: Self.frame())
            assertState(back, position: SIMD3(0.25, 1, 0), velocity: -velocity, "\(sample.name) from behind")
        }
    }

    func testOnlySegmentsInsideTheTriangleEdgesHit() {
        var inside = system(at: SIMD3(0.99, 1, 0.5), velocity: SIMD3(0, -8, 0), operators: Self.model("stop"))
        inside.advance(dt: 0.25, frame: Self.frame())
        assertState(inside, position: SIMD3(0.99, 0, 0.5), velocity: .zero, "inside")
        var outside = system(at: SIMD3(1.01, 1, 0.5), velocity: SIMD3(0, -8, 0), operators: Self.model("stop"))
        outside.advance(dt: 0.25, frame: Self.frame())
        assertState(outside, position: SIMD3(1.01, -1, 0.5), velocity: SIMD3(0, -8, 0), "outside")
        var diagonal = system(at: SIMD3(0.2, 1, 0.2), velocity: SIMD3(0, -8, 0), operators: Self.model("stop"))
        diagonal.advance(dt: 0.25, frame: Self.frame())
        assertState(diagonal, position: SIMD3(0.2, 0, 0.2), velocity: .zero, "shared edge")
    }

    func testSceneModelsWithoutDecodedVerticesReadTheirPositionStream() {
        let corners: [Float] = [-1, 0, -1, -1, 0, 1, 1, 0, 1, 1, 0, -1]
        let stream = WPEPuppetVertexStream(data: corners.withUnsafeBytes { Data($0) }, layout: WPEPuppetVertexLayout(format: 1))
        let floor = WPEParityParticleStaticCollisionModel(model: WPEPuppetModel(version: 23, meshes: [
            WPEPuppetMesh(materialPath: "", vertices: [], indices: [0, 1, 2, 0, 2, 3], parts: [], vertexStream: stream),
        ]))
        var particles = system(at: SIMD3(0.5, 1, 0), velocity: SIMD3(0, -8, 0), operators: Self.model("stop"))
        particles.advance(dt: 0.25, frame: Self.frame(floor))
        assertState(particles, position: SIMD3(0.5, 0, 0), velocity: .zero, "streamed")
    }

    func testMeshAndParticleTransformsMeetInWorldSpace() {
        var raised = Self.floor
        raised.world = System.translation(SIMD3(0, 0.5, 0))
        var particles = system(at: SIMD3(-4.5, 1, 0), velocity: SIMD3(0, -8, 0), operators: Self.model("bounce"))
        particles.advance(dt: 0.25, frame: Self.frame(raised, objectMatrix: System.translation(SIMD3(5, 0, 0))))
        assertState(particles, position: SIMD3(-4.5, 0.5, 0), velocity: SIMD3(0, 4, 0), "transformed")
    }

    func testMediumPrecisionKeepsABouncingParticleAboveTheMesh() {
        var particles = system(at: SIMD3(0.5, 1, 0), velocity: .zero, gravity: -10,
                               operators: Self.model("bounce", precision: "medium"))
        var impacts = 0, speed: Float = 0
        for _ in 0 ..< 40 {
            particles.advance(dt: 0.25, frame: Self.frame())
            XCTAssertGreaterThanOrEqual(particles.position[0].y, -1e-5)
            if particles.velocity[0].y > speed - 2.5 + 1e-3 {
                impacts += 1
            }
            speed = particles.velocity[0].y
        }
        XCTAssertGreaterThanOrEqual(impacts, 3)
    }

    func testCoarsePrecisionTestsEachSlotBlockOncePerPrecisionPeriodFromItsLastTestedPosition() {
        var particles = system(at: SIMD3(0.5, 1.5, 0), velocity: SIMD3(0, -4, 0), maxCount: 8,
                               operators: Self.model("bounce", precision: "coarse"))
        particles.advance(dt: 0.25, frame: Self.frame())
        assertState(particles, position: SIMD3(0.5, 0.5, 0), velocity: SIMD3(0, -4, 0), "tested, above")
        particles.advance(dt: 0.25, frame: Self.frame())
        assertState(particles, position: SIMD3(0.5, -0.5, 0), velocity: SIMD3(0, -4, 0), "untested block")
        particles.advance(dt: 0.25, frame: Self.frame())
        assertState(particles, position: SIMD3(0.5, 0, 0), velocity: SIMD3(0, 2, 0), "swept from the last test")
    }

    func testCoarsePrecisionPadsASubBlockCapacityToOneFullSlotBlock() {
        var particles = system(at: SIMD3(0.5, 1.5, 0), velocity: SIMD3(0, -4, 0), maxCount: 3,
                               operators: Self.model("bounce", precision: "coarse"))
        particles.advance(dt: 0.25, frame: Self.frame())
        assertState(particles, position: SIMD3(0.5, 0.5, 0), velocity: SIMD3(0, -4, 0), "between tests")
        particles.advance(dt: 0.25, frame: Self.frame())
        assertState(particles, position: SIMD3(0.5, 0, 0), velocity: SIMD3(0, 2, 0), "tested once the phase wraps")
    }

    func testSizedQueryExpandsEachLocalAxisByTheParticleRadius() {
        var enlarged = Self.floor
        enlarged.world = simd_float4x4(diagonal: SIMD4(10, 10, 10, 1))
        var particles = system(at: SIMD3(0, 0.5, 0), velocity: SIMD3(1, 0, 0),
                               operators: Self.model("stop", flags: 4))
        particles.advance(dt: 0.25, frame: Self.frame(enlarged))
        assertState(particles, position: SIMD3(0, 1, 0), velocity: .zero, "overlapping an enlarged mesh")
    }

    func testSizedSlideMovesAlongTheWorldNormalOfAStretchedSystem() {
        let ramp = WPEParityParticleStaticCollisionModel(model: WPEPuppetModel(version: 23, meshes: [
            WPEPuppetMesh(materialPath: "", vertices: [SIMD3<Float>(-2, 2, -2), SIMD3(-2, 2, 2), SIMD3(2, -2, 2),
                                                       SIMD3(2, -2, -2)]
                    .map { WPEPuppetVertex(position: $0, uv: .zero) }, indices: [0, 1, 2, 0, 2, 3], parts: []),
        ]))
        var particles = system(at: SIMD3(0, 0.5, 0.5), velocity: SIMD3(0, -4, 0), size: 0.04,
                               operators: Self.model("slide", flags: 4))
        particles.advance(dt: 0.25, frame: Self.frame(ramp, objectMatrix: simd_float4x4(diagonal: SIMD4(2, 1, 1, 1))))
        let expected: [(SIMD3<Float>, SIMD3<Float>)] = [(particles.position[0], SIMD3(0.130590, -0.238820, 0.5)),
                                                        (particles.velocity[0], SIMD3(1, -2, 0))]
        for (actual, value) in expected {
            for axis in 0 ..< 3 {
                XCTAssertEqual(actual[axis], value[axis], accuracy: 1e-4, "axis \(axis)")
            }
        }
    }

    func testEqualTimeInitialOverlapsKeepTheDeeperTriangle() {
        let layers = WPEParityParticleStaticCollisionModel(model: WPEPuppetModel(version: 23, meshes: [
            WPEPuppetMesh(materialPath: "", vertices: [0, 0.1].flatMap { (height: Float) in
                [SIMD3<Float>(-1, height, -1), SIMD3(-1, height, 1), SIMD3(1, height, 1)]
            }.map { WPEPuppetVertex(position: $0, uv: .zero) }, indices: [0, 1, 2, 3, 4, 5], parts: []),
        ]))
        var particles = system(at: SIMD3(-0.5, 0.3, 0.5), velocity: SIMD3(0.04, 0, 0), size: 2,
                               operators: Self.model("stop", flags: 4))
        particles.advance(dt: 0.25, frame: Self.frame(layers))
        assertState(particles, position: SIMD3(-0.5, 0.6, 0.5), velocity: .zero, "deeper overlap")
    }

    func testMeshesWithoutIndicesCollideWithSequentialVertexTriples() {
        let floor = WPEParityParticleStaticCollisionModel(model: WPEPuppetModel(version: 23, meshes: [
            WPEPuppetMesh(materialPath: "", vertices: [SIMD3<Float>(-1, 0, -1), SIMD3(-1, 0, 1), SIMD3(1, 0, 1),
                                                       SIMD3(-1, 0, -1), SIMD3(1, 0, 1), SIMD3(1, 0, -1)]
                    .map { WPEPuppetVertex(position: $0, uv: .zero) }, indices: [], parts: []),
        ]))
        var particles = system(at: SIMD3(0.5, 1, 0), velocity: SIMD3(0, -8, 0), operators: Self.model("stop"))
        particles.advance(dt: 0.25, frame: Self.frame(floor))
        assertState(particles, position: SIMD3(0.5, 0, 0), velocity: .zero, "unindexed")
    }

    func testMeshesFlaggedAsBlendMeshesDoNotCollide() {
        let blend = WPEParityParticleStaticCollisionModel(model: WPEPuppetModel(version: 23, meshes: [
            WPEPuppetMesh(materialPath: "", vertices: [SIMD3<Float>(-1, 0, -1), SIMD3(-1, 0, 1), SIMD3(1, 0, 1),
                                                       SIMD3(1, 0, -1)]
                    .map { WPEPuppetVertex(position: $0, uv: .zero) }, indices: [0, 1, 2, 0, 2, 3], parts: [], flags: 2),
        ]))
        var particles = system(at: SIMD3(0.5, 1, 0), velocity: SIMD3(0, -8, 0), operators: Self.model("stop"))
        particles.advance(dt: 0.25, frame: Self.frame(blend))
        assertState(particles, position: SIMD3(0.5, -1, 0), velocity: SIMD3(0, -8, 0), "blend mesh")
    }

    func testZeroSizedParticlesStopFinitelyOnTheMeshFace() {
        var particles = system(at: SIMD3(0.5, 1, 0), velocity: SIMD3(0, -8, 0), size: 0,
                               operators: Self.model("stop", flags: 4))
        particles.advance(dt: 0.25, frame: Self.frame())
        assertState(particles, position: SIMD3(0.5, 0, 0), velocity: .zero, "zero radius")
    }

    func testSizedSweepGrazingATriangleCornerInItsPlaneStaysFinite() {
        let corner = WPEParityParticleStaticCollisionModel(model: WPEPuppetModel(version: 23, meshes: [
            WPEPuppetMesh(materialPath: "", vertices: [SIMD3<Float>(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)]
                .map { WPEPuppetVertex(position: $0, uv: .zero) }, indices: [0, 1, 2], parts: []),
        ]))
        var particles = system(at: SIMD3(-1, 0, 0), velocity: SIMD3(8, 0, 0), size: 0.0002,
                               operators: Self.model("bounce", flags: 4))
        particles.advance(dt: 0.25, frame: Self.frame(corner))
        assertState(particles, position: SIMD3(1, 0, 0), velocity: SIMD3(8, 0, 0), "grazing corner")
    }

    func testLongStarttimePrewarmStopsAtTheStepBudget() {
        let particles = System(json: ParityParticleTestSupport.json("""
        {"maxcount":50,"starttime":4000,"emitter":[{"name":"sphererandom","rate":10,"distancemax":0}],
         "initializer":[{"name":"lifetimerandom","min":1,"max":1}],
         "operator":[\(Self.model("bounce", precision: "coarse"))]}
        """), rng: WPEParityMT19937(seed: 3), is3D: true)
        XCTAssertEqual(particles.prewarmStepCount, 65536)
    }

    func testPrecisionCollisionsAndImageResamplingRunTheWholeStarttimePrewarm() {
        func prewarmSteps(emitter: String = #""name":"sphererandom""#, operators: String = "") -> Int {
            System(json: ParityParticleTestSupport.json("""
            {"maxcount":50,"starttime":5,"emitter":[{\(emitter),"rate":10,"distancemax":0}],
             "initializer":[{"name":"lifetimerandom","min":1,"max":1}],"operator":[\(operators)]}
            """), rng: WPEParityMT19937(seed: 3), is3D: true).prewarmStepCount
        }
        XCTAssertEqual(prewarmSteps(), 22)
        XCTAssertEqual(prewarmSteps(operators: Self.model("bounce")), 22)
        XCTAssertEqual(prewarmSteps(operators: Self.model("bounce", precision: "coarse")), 100)
        XCTAssertEqual(prewarmSteps(emitter: #""name":"layerimage","flags":0"#), 22)
        XCTAssertEqual(prewarmSteps(emitter: #""name":"layerimage","flags":131072"#), 100)
    }

    func testOnlyPrecisionCollisionsKeepAStartPositionPerSlot() {
        var plain = system(at: .zero, velocity: .zero, maxCount: 4, operators: Self.model("bounce"))
        plain.advance(dt: 0.25)
        XCTAssertEqual(plain.position.count, 1)
        XCTAssertTrue(plain.staticCollisionStart.isEmpty)
        var coarse = system(at: .zero, velocity: .zero, maxCount: 4, operators: Self.model("bounce", precision: "coarse"))
        coarse.advance(dt: 0.25)
        XCTAssertEqual(coarse.staticCollisionStart, [.zero])
    }

    func testRewrittenCursorAttractionTestsPulledSlotsOutsideThePrecisionWindow() {
        for flags in [8, 0] {
            var particles = system(at: SIMD3(0.5, 1.5, 0), velocity: SIMD3(0, -4, 0), maxCount: 8,
                                   operators: #"{"name":"controlpointattract","flags":4},"#
                                       + Self.model("delete", flags: flags, precision: "coarse"))
            var frame = Self.frame()
            frame.cursor = SIMD2(0.75, 0.5)
            particles.advance(dt: 0.25, frame: frame)
            XCTAssertNotEqual(particles.age[0], particles.lifetime[0], "flags \(flags) above")
            XCTAssertLessThan(particles.velocity[0].y, -4, "flags \(flags) pulled")
            particles.advance(dt: 0.25, frame: frame)
            XCTAssertEqual(particles.position[0].y < 0, flags == 0, "flags \(flags) crossed")
            XCTAssertEqual(particles.age[0] == particles.lifetime[0], flags == 8, "flags \(flags)")
        }
    }

    func testSizedParticlesStopWhereTheirRadiusTouchesTheMesh() {
        var particles = system(at: SIMD3(0.5, 1, 0), velocity: SIMD3(0, -8, 0), size: 0.8,
                               operators: Self.model("stop", flags: 4, precision: "medium"))
        particles.advance(dt: 0.25, frame: Self.frame())
        assertState(particles, position: SIMD3(0.5, 0.2, 0), velocity: .zero, "sized stop")
    }

    func testPrecisionOperatorsShareOneSlotAndRewriteEarlierCursorAttraction() {
        let attract = #"{"name":"controlpointattract","flags":4}"#
        let operators = [attract, #"{"name":"controlpointattract","flags":0}"#,
                         Self.model("delete", flags: 8, precision: "medium"), Self.model("stop", precision: "coarse"),
                         Self.model("bounce"), attract].joined(separator: ",")
        let config = WPEParityParticleConfig(json: ParityParticleTestSupport.json(#"{"operator":[\#(operators)]}"#),
                                             is3D: true) { _ in nil }
        XCTAssertTrue(config.diagnostics.isEmpty, "\(config.diagnostics)")
        XCTAssertEqual(config.operators.compactMap { entry -> SIMD2<Float>? in
            guard case let .collisionModelStatic(field) = entry.kind else { return nil }
            return SIMD2(Float(field.index), field.precision)
        }, [SIMD2(0, 0.1), SIMD2(2, 0)])
        XCTAssertEqual(config.operators.compactMap {
            if case let .controlPointAttract(field) = $0.kind { field.marksStaticCollision } else { nil }
        }, [true, false, false])
    }

    func testBindingsSeparateStaticCollisionModelDependencies() throws {
        let document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: [
            "camera": ["center": "0 0 0"], "general": ["orthogonalprojection": ["width": 64, "height": 64]],
            "objects": [
                ["id": 24, "model": "models/sphere/sphere.mdl"],
                ["id": 23, "particle": "particles/p.json", "dependencies": [
                    ["id": 24, "index": 0, "type": "collisionmodelstatic"],
                    ["id": 24, "index": 0, "type": "collisionmodel"],
                ]],
            ],
        ]), userValues: [:])
        XCTAssertEqual(WPEParityParticleCollisionModelBinding.all(in: document), [
            WPEParityParticleCollisionModelBinding(objectID: "23", index: 0, modelID: "24", isStatic: true),
            WPEParityParticleCollisionModelBinding(objectID: "23", index: 0, modelID: "24"),
        ])
    }
}
