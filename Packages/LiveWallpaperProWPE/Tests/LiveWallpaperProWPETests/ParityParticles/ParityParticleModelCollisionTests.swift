import Foundation
@testable import LiveWallpaperProWPE
import simd
import XCTest

final class ParityParticleModelCollisionTests: XCTestCase {
    private typealias System = WPEParityParticleSystem

    private static func mesh(_ minimum: SIMD3<Float>, _ maximum: SIMD3<Float>) -> WPEPuppetMesh {
        WPEPuppetMesh(materialPath: "", vertices: [], indices: [], parts: [],
                      bounds: WPEPuppetMeshBounds(minimum: minimum, maximum: maximum))
    }

    private static let pillar = WPEParityParticleCollisionModel(
        model: WPEPuppetModel(version: 23, meshes: [mesh(SIMD3(-1, -1, -1), SIMD3(1, 3, 1))])
    )

    private func system(at origin: SIMD3<Float>, velocity: SIMD3<Float> = .zero, operators: String) -> System {
        System(json: ParityParticleTestSupport.json("""
        {"maxcount":1,"emitter":[{"name":"sphererandom","rate":0,"instantaneous":1,"distancemax":0,
          "origin":"\(origin.x) \(origin.y) \(origin.z)"}],
         "initializer":[{"name":"lifetimerandom","min":100,"max":100},
           {"name":"sizerandom","min":4,"max":4},
           {"name":"velocityrandom","min":"\(velocity.x) \(velocity.y) \(velocity.z)",
            "max":"\(velocity.x) \(velocity.y) \(velocity.z)"}],
         "operator":[\(operators)]}
        """), rng: WPEParityMT19937(seed: 7), is3D: true)
    }

    private static func model(_ behavior: String, flags: Int = 0) -> String {
        #"{"name":"collisionmodel","bouncefactor":0.5,"collisionbehavior":"\#(behavior)","flags":\#(flags)}"#
    }

    private static func frame(_ model: WPEParityParticleCollisionModel = pillar, index: Int = 0,
                              objectMatrix: simd_float4x4 = matrix_identity_float4x4,
                              sceneFrame: UInt32 = 0) -> WPEParityParticleFrameContext {
        WPEParityParticleFrameContext(objectMatrix: objectMatrix, collisionModels: [index: model], sceneFrame: sceneFrame)
    }

    private static func moved(_ x: Float) -> WPEParityParticleCollisionModel {
        var model = pillar
        model.world = System.translation(SIMD3(x, 0, 0))
        return model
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

    func testModelBoundsBecomeACapsuleAlongTheLongestAxis() {
        let capsule = Self.pillar.capsule(in: matrix_identity_float4x4)
        XCTAssertEqual(capsule.start, SIMD3(0, 0, 0))
        XCTAssertEqual(capsule.direction, SIMD3(0, 1, 0))
        XCTAssertEqual(capsule.length, 2)
        XCTAssertEqual(capsule.radius, 1)
    }

    func testModelBoundsKeepOnlyTheDefaultMeshGroupSelectionAndFallBackWhenEmpty() {
        let grouped = WPEParityParticleCollisionModel(model: WPEPuppetModel(
            version: 26, meshes: [Self.mesh(SIMD3(-1, -1, -1), SIMD3(1, 1, 1)), Self.mesh(SIMD3(5, 5, 5), SIMD3(6, 6, 6)),
                                  Self.mesh(SIMD3(-3, 0, 0), SIMD3(0, 0, 0))],
            meshGroups: [WPEPuppetMeshGroup(selection: 0, meshSets: [[0], [1]])]
        ))
        XCTAssertEqual(grouped.minimum, SIMD3(-3, -1, -1))
        XCTAssertEqual(grouped.maximum, SIMD3(1, 1, 1))
        let empty = WPEParityParticleCollisionModel(model: WPEPuppetModel(version: 23, meshes: []))
        XCTAssertEqual(empty.minimum, SIMD3(repeating: -131_072))
        XCTAssertEqual(empty.maximum, SIMD3(repeating: 131_072))
    }

    func testMovingModelPushesAStationaryParticleOutOfItsSurface() {
        var particles = system(at: SIMD3(0, 1, 0), operators: Self.model("bounce"))
        particles.advance(dt: 0.25, frame: Self.frame(Self.moved(10)))
        assertState(particles, position: SIMD3(0, 1, 0), velocity: .zero, "far")
        particles.advance(dt: 0.25, frame: Self.frame(Self.moved(0.5)))
        assertState(particles, position: SIMD3(-0.5, 1, 0), velocity: .zero, "crossed")
    }

    func testModelDispatchesEveryBehaviorAtTheCapsuleSurface() {
        let velocity = SIMD3<Float>(-1, 2, 0)
        let cases: [(name: String, position: SIMD3<Float>, velocity: SIMD3<Float>, deleted: Bool)] = [
            ("bounce", SIMD3(1, 1, 0), SIMD3(0.5, 2, 0), false),
            ("slide", SIMD3(1, 1, 0), SIMD3(0, 2, 0), false),
            ("stop", SIMD3(1, 1, 0), .zero, false),
            ("delete", SIMD3(0.5, 1, 0), velocity, true),
        ]
        for sample in cases {
            var hit = system(at: SIMD3(0.5, 1, 0), velocity: velocity, operators: Self.model(sample.name))
            hit.advance(dt: 0.25, frame: Self.frame())
            assertState(hit, position: sample.position, velocity: sample.velocity, deleted: sample.deleted, sample.name)
            var miss = system(at: SIMD3(1.5, 1, 0), velocity: velocity, operators: Self.model(sample.name))
            miss.advance(dt: 0.25, frame: Self.frame())
            assertState(miss, position: SIMD3(1.5, 1, 0), velocity: velocity, "\(sample.name) outside")
        }
    }

    func testModelPushesAParticleOnTheCapsuleAxisOutSideways() {
        var particles = system(at: SIMD3(0, 1, 0), velocity: SIMD3(-1, 2, 0), operators: Self.model("bounce"))
        particles.advance(dt: 0.25, frame: Self.frame())
        assertState(particles, position: SIMD3(0, 1, 1), velocity: SIMD3(-1, 2, 0), "on the axis")
    }

    func testModelSizeVariantsAddTheParticleRadiusAndOnlyReflectApproach() {
        let cases: [(name: String, position: SIMD3<Float>, velocity: SIMD3<Float>, deleted: Bool)] = [
            ("bounce", SIMD3(2, 1, 0), SIMD3(0.5, 2, 0), false),
            ("slide", SIMD3(2, 1, 0), SIMD3(0, 2, 0), false),
            ("stop", SIMD3(2, 1, 0), .zero, false),
            ("delete", SIMD3(1.5, 1, 0), SIMD3(-1, 2, 0), true),
        ]
        for sample in cases {
            var hit = system(at: SIMD3(1.5, 1, 0), velocity: SIMD3(-1, 2, 0), operators: Self.model(sample.name, flags: 4))
            hit.advance(dt: 0.25, frame: Self.frame())
            assertState(hit, position: sample.position, velocity: sample.velocity, deleted: sample.deleted, sample.name)
        }
        var receding = system(at: SIMD3(1.5, 1, 0), velocity: SIMD3(1, 2, 0), operators: Self.model("bounce", flags: 4))
        receding.advance(dt: 0.25, frame: Self.frame())
        assertState(receding, position: SIMD3(2, 1, 0), velocity: SIMD3(1, 2, 0), "receding")
        var onAxis = system(at: SIMD3(0, 1, 0), operators: Self.model("bounce", flags: 4))
        onAxis.advance(dt: 0.25, frame: Self.frame())
        assertState(onAxis, position: SIMD3(0, 1, 2), velocity: .zero, "on the axis")
    }

    private static func crowdedSystem() -> System {
        System(json: ParityParticleTestSupport.json("""
        {"maxcount":20004,"emitter":[{"name":"sphererandom","rate":0,"instantaneous":20004,"distancemax":0,
          "origin":"0.5 1 0"}],
         "initializer":[{"name":"lifetimerandom","min":100,"max":100}],
         "operator":[\(Self.model("delete"))]}
        """), rng: WPEParityMT19937(seed: 7), is3D: true)
    }

    func testModelTestsOneBlockOfFourInEveryGroupPastTenThousandSlots() {
        var particles = Self.crowdedSystem()
        particles.advance(dt: 0.25, frame: Self.frame(sceneFrame: 0))
        XCTAssertEqual(particles.highWater, 20004)
        let deleted = (0 ..< 20004).filter { particles.age[$0] == particles.lifetime[$0] }
        XCTAssertEqual(deleted.count, 6668)
        XCTAssertTrue(deleted.allSatisfy { $0 / 4 % 3 == 0 })
        particles.advance(dt: 0.25, frame: Self.frame(sceneFrame: 1))
        XCTAssertEqual(particles.liveCount, 20004 - 6668)
        XCTAssertTrue((0 ..< 20004).allSatisfy {
            (particles.lifetime[$0] != 0 && particles.age[$0] == particles.lifetime[$0]) == ($0 / 4 % 3 == 1)
        })
    }

    func testModelShardFollowsTheSceneFrameRatherThanTheSystemsOwnSteps() {
        var particles = Self.crowdedSystem()
        particles.advance(dt: 0.25, frame: Self.frame(sceneFrame: 4))
        let deleted = (0 ..< 20004).filter { particles.age[$0] == particles.lifetime[$0] }
        XCTAssertEqual(deleted.count, 6668)
        XCTAssertTrue(deleted.allSatisfy { $0 / 4 % 3 == 1 }, "a fresh system tested its own first group, not the scene's")
        particles.advance(dt: 0.25, frame: Self.frame(sceneFrame: 4))
        XCTAssertEqual(particles.liveCount, 20004 - 6668)
        XCTAssertFalse((0 ..< 20004).contains { particles.lifetime[$0] != 0 && particles.age[$0] == particles.lifetime[$0] },
                       "a second step within one scene frame moved on to another group")
    }

    func testModelCapsuleMovesIntoTheParticleObjectSpace() {
        var particles = system(at: SIMD3(-4.5, 1, 0), operators: Self.model("bounce"))
        particles.advance(dt: 0.25, frame: Self.frame(objectMatrix: System.translation(SIMD3(5, 0, 0))))
        assertState(particles, position: SIMD3(-4, 1, 0), velocity: .zero, "object space")
    }

    func testEachModelOperatorReadsItsOwnDependencyIndex() {
        let operators = Self.model("delete") + "," + Self.model("stop")
        let config = WPEParityParticleConfig(json: ParityParticleTestSupport.json(#"{"operator":[\#(operators)]}"#),
                                             is3D: true) { _ in nil }
        XCTAssertEqual(config.operators.compactMap {
            if case let .collisionModel(field) = $0.kind { field.index } else { nil }
        }, [0, 1])
        XCTAssertTrue(config.diagnostics.isEmpty, "\(config.diagnostics)")
        var second = system(at: SIMD3(0.5, 1, 0), velocity: SIMD3(-1, 2, 0), operators: operators)
        second.advance(dt: 0.25, frame: Self.frame(index: 1))
        assertState(second, position: SIMD3(1, 1, 0), velocity: .zero, "second only")
    }

    func testBindingsReadCollisionModelDependencies() throws {
        let objects: [[String: Any]] = [
            ["id": 24, "model": "models/sphere/sphere.mdl"],
            ["id": 23, "particle": "particles/p.json", "dependencies": [
                ["id": 24, "index": 0, "type": "collisionmodel"],
                ["id": 24, "type": "collisionmodel"],
                ["id": 27, "index": 0, "type": "emitterimage"],
                ["id": 25, "index": 1, "type": "collisionmodel"],
            ]],
        ]
        let document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: [
            "camera": ["center": "0 0 0"], "general": ["orthogonalprojection": ["width": 64, "height": 64]],
            "objects": objects,
        ]), userValues: [:])
        XCTAssertEqual(WPEParityParticleCollisionModelBinding.all(in: document), [
            WPEParityParticleCollisionModelBinding(objectID: "23", index: 0, modelID: "24"),
            WPEParityParticleCollisionModelBinding(objectID: "23", index: 1, modelID: "25"),
        ])
    }
}
