import Foundation
@testable import LiveWallpaperProWPE
import simd
import XCTest

final class ParityParticleBoneShapeTests: XCTestCase {
    private typealias System = WPEParityParticleSystem

    private static func translation(_ x: Float, _ y: Float = 0) -> simd_float4x4 {
        var matrix = matrix_identity_float4x4
        matrix.columns.3 = SIMD4(x, y, 0, 1)
        return matrix
    }

    private static func bone(_ index: Int, parent: Int?, at offset: SIMD3<Float>) -> WPEPuppetBone {
        WPEPuppetBone(index: index, parentIndex: parent,
                      rawMatrix: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, offset.x, offset.y, offset.z, 1])
    }

    private static func rig(_ shapes: [WPEPuppetBoneShape]) -> WPEPuppetModel {
        WPEPuppetModel(version: 23,
                       meshes: [WPEPuppetMesh(materialPath: "", vertices: [], indices: [], parts: [],
                                              bounds: WPEPuppetMeshBounds(minimum: SIMD3(repeating: -100),
                                                                          maximum: SIMD3(repeating: 100)))],
                       bones: [bone(0, parent: nil, at: .zero), bone(1, parent: 0, at: SIMD3(10, 0, 0))],
                       boneShapes: shapes)
    }

    private static let upright = WPEPuppetBoneShape(size: SIMD3(0.5, 2, 0.5), matrix: matrix_identity_float4x4)

    private func run(_ model: WPEParityParticleCollisionModel, at origin: SIMD3<Float>, _ behavior: String) -> System {
        var particles = System(json: ParityParticleTestSupport.json("""
        {"maxcount":1,"emitter":[{"name":"sphererandom","rate":0,"instantaneous":1,"distancemax":0,
          "origin":"\(origin.x) \(origin.y) \(origin.z)"}],
         "initializer":[{"name":"lifetimerandom","min":100,"max":100}],
         "operator":[{"name":"collisionmodel","bouncefactor":0.5,"collisionbehavior":"\(behavior)"}]}
        """), rng: WPEParityMT19937(seed: 7), is3D: true)
        particles.advance(dt: 0.25, frame: WPEParityParticleFrameContext(collisionModels: [0: model]))
        return particles
    }

    private func deleted(_ model: WPEParityParticleCollisionModel, at origin: SIMD3<Float>) -> Bool {
        let particles = run(model, at: origin, "delete")
        return particles.age[0] == particles.lifetime[0]
    }

    func testBoneShapesReplaceTheBoundsCapsuleAndFollowTheRestPose() {
        let model = WPEParityParticleCollisionModel(model: Self.rig([Self.upright, Self.upright]))
        XCTAssertTrue(deleted(model, at: SIMD3(10.25, 1, 0)))
        XCTAssertTrue(deleted(model, at: SIMD3(0, -1.75, 0)))
        XCTAssertFalse(deleted(model, at: SIMD3(5, 0, 0)), "inside the bounds capsule but outside every bone shape")
        XCTAssertFalse(deleted(model, at: SIMD3(10, 2.25, 0)), "past the capsule end along the shape's long axis")
    }

    func testBoneShapesMoveWithThisFramesBoneMatricesAndTheShapeMatrix() {
        let offset = WPEPuppetBoneShape(size: SIMD3(2, 0.5, 0.5), matrix: Self.translation(0, 3))
        var model = WPEParityParticleCollisionModel(model: Self.rig([Self.upright, offset]))
        XCTAssertTrue(deleted(model, at: SIMD3(11.25, 3, 0)))
        model.bones = [matrix_identity_float4x4, Self.translation(20)]
        XCTAssertFalse(deleted(model, at: SIMD3(11.25, 3, 0)))
        XCTAssertTrue(deleted(model, at: SIMD3(21.25, 3, 0)))
        model.world = Self.translation(0, -3)
        XCTAssertTrue(deleted(model, at: SIMD3(21.25, 0, 0)))
    }

    func testOverlappingBoneShapesRespondToTheLastShapeHit() {
        let model = WPEParityParticleCollisionModel(model: WPEPuppetModel(
            version: 23, meshes: [],
            bones: [Self.bone(0, parent: nil, at: .zero), Self.bone(1, parent: 0, at: SIMD3(0.6, 0, 0))],
            boneShapes: [Self.upright, Self.upright]
        ))
        let particles = run(model, at: SIMD3(0.3, 0, 0), "stop")
        XCTAssertEqual(particles.position[0].x, 0.1, accuracy: 1e-5)
    }

    func testDegenerateBoneShapesCollapseToAPointWithoutRadius() {
        let tiny = WPEPuppetBoneShape(size: SIMD3(0.05, 0.05, 0.05), matrix: matrix_identity_float4x4)
        let model = WPEParityParticleCollisionModel(model: Self.rig([tiny, tiny]))
        let capsules = model.capsules(in: matrix_identity_float4x4)
        XCTAssertEqual(capsules.map(\.start), [.zero, SIMD3(10, 0, 0)])
        XCTAssertEqual(capsules.map(\.direction), [SIMD3(0, 1, 0), SIMD3(0, 1, 0)])
        XCTAssertEqual(capsules.map(\.length), [0, 0])
        XCTAssertEqual(capsules.map(\.radius), [0, 0])
    }

    func testImagePointsTakeTheBoneWhoseShapeHoldsThemOrTheNearestOne() {
        let model = WPEPuppetModel(
            version: 23, meshes: [],
            bones: [Self.bone(0, parent: nil, at: .zero), Self.bone(1, parent: 0, at: SIMD3(10, 0, 0))],
            boneShapes: [WPEPuppetBoneShape(size: SIMD3(4, 2, 0), matrix: matrix_identity_float4x4),
                         WPEPuppetBoneShape(size: SIMD3(3, 2, 0), matrix: Self.translation(-7))]
        )
        let points = [SIMD2<Int16>(-2, 0), SIMD2(5, 0), SIMD2(1, 0), SIMD2(-10, 0), SIMD2(20, 0)]
            .map { WPEParityParticleImagePoint(color: SIMD3(255, 255, 255), position: $0) }
        XCTAssertEqual(points.map(\.bone), [0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
        let assigned = WPEParityParticleImage.assigningBones(to: points, model: model)
        XCTAssertEqual(assigned.map(\.bone), [0, 1, 0, 0, 1])
        XCTAssertEqual(assigned.map(\.position), points.map(\.position))
    }

    func testContestedPointsTakeTheNearestUncontestedBoneWithTheEarliestSampleOnTies() {
        let model = WPEPuppetModel(
            version: 23, meshes: [],
            bones: (0 ..< 3).map { Self.bone($0, parent: nil, at: .zero) },
            boneShapes: [WPEPuppetBoneShape(size: SIMD3(25.5, 10, 0), matrix: Self.translation(-34.5)),
                         WPEPuppetBoneShape(size: SIMD3(15, 10, 0), matrix: matrix_identity_float4x4),
                         WPEPuppetBoneShape(size: SIMD3(7, 10, 0), matrix: Self.translation(25))]
        )
        var points: [WPEParityParticleImagePoint] = [], expected: [UInt8] = []
        for x in stride(from: -60, through: 30, by: 3) {
            for y in stride(from: -9, through: 9, by: 3) {
                points.append(WPEParityParticleImagePoint(color: SIMD3(255, 255, 255), position: SIMD2(Int16(x), Int16(y))))
                expected.append(x <= -12 ? 0 : x <= 15 ? 1 : 2)
            }
        }
        XCTAssertEqual(WPEParityParticleImage.assigningBones(to: points, model: model).map(\.bone), expected)
    }

    func testContestedPointsFarFromANarrowUncontestedColumnTakeItsBone() {
        let model = WPEPuppetModel(
            version: 23, meshes: [],
            bones: (0 ..< 2).map { Self.bone($0, parent: nil, at: .zero) },
            boneShapes: [WPEPuppetBoneShape(size: SIMD3(59.75, 34, 0), matrix: Self.translation(59, -33.5)),
                         WPEPuppetBoneShape(size: SIMD3(60, 34, 0), matrix: Self.translation(59.5, -33.5))]
        )
        let points = (0 ..< 120).flatMap { x in
            (0 ..< 68).map { WPEParityParticleImagePoint(color: SIMD3(255, 255, 255), position: SIMD2(Int16(x), Int16($0))) }
        }
        let start = ContinuousClock.now
        let bones = WPEParityParticleImage.assigningBones(to: points, model: model).map(\.bone)
        let elapsed = ContinuousClock.now - start
        XCTAssertEqual(bones, Array(repeating: 1, count: points.count))
        XCTAssertLessThan(elapsed, .seconds(1))
    }

    func testAllContestedPointsFallBackToTheUnassignedSentinel() {
        let model = WPEPuppetModel(
            version: 23, meshes: [],
            bones: [Self.bone(0, parent: nil, at: .zero), Self.bone(1, parent: 0, at: .zero)],
            boneShapes: [WPEPuppetBoneShape(size: SIMD3(4, 4, 0), matrix: matrix_identity_float4x4),
                         WPEPuppetBoneShape(size: SIMD3(4, 4, 0), matrix: matrix_identity_float4x4)]
        )
        let points = [SIMD2<Int16>(0, 0), SIMD2(1, 1)]
            .map { WPEParityParticleImagePoint(color: SIMD3(255, 255, 255), position: $0) }
        XCTAssertEqual(WPEParityParticleImage.assigningBones(to: points, model: model).map(\.bone), [0xFF, 0xFF])
    }

    func testBindPoseTakesTheElementTableForTheWholeSkeleton() {
        func floats(_ x: Float) -> [Float] {
            [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, x, 0, 0, 1]
        }
        let model = WPEPuppetModel(version: 23, meshes: [], bones: [
            WPEPuppetBone(index: 0, parentIndex: nil, rawMatrix: floats(0), worldBindMatrix: floats(5), restMatrix: floats(5)),
            WPEPuppetBone(index: 1, parentIndex: 0, rawMatrix: floats(10), worldBindMatrix: floats(20), restMatrix: floats(10)),
        ])
        let skin = WPEParityParticleImage.skinning(of: model, boneWorld: [matrix_identity_float4x4, matrix_identity_float4x4])
        XCTAssertEqual(skin, [Self.translation(-5), Self.translation(-25)])
    }

    func testSkinnedImageBirthsMoveWithTheirBoneFromBindToThisFrame() {
        let model = WPEPuppetModel(
            version: 23, meshes: [],
            bones: [Self.bone(0, parent: nil, at: .zero), Self.bone(1, parent: 0, at: SIMD3(10, 0, 0))]
        )
        let skin = WPEParityParticleImage.skinning(of: model, boneWorld: [matrix_identity_float4x4,
                                                                          Self.translation(10, 5)])
        XCTAssertEqual(skin, [matrix_identity_float4x4, Self.translation(0, 5)])
        for (bone, expected) in [(UInt8(1), SIMD3<Float>(70, -15, 0)), (0xFF, SIMD3(70, -20, 0))] {
            var particles = System(json: ParityParticleTestSupport.json("""
            {"maxcount":8,"emitter":[{"name":"layerimage","rate":0,"instantaneous":1}],
             "initializer":[{"name":"lifetimerandom","min":10,"max":10}]}
            """), rng: WPEParityMT19937(seed: 3))
            let point = WPEParityParticleImagePoint(color: SIMD3(255, 0, 0), position: SIMD2(10, 20), bone: bone)
            let image = WPEParityParticleImage(points: [point], world: Self.translation(100), bones: skin)
            particles.advance(dt: 0.01, frame: WPEParityParticleFrameContext(objectMatrix: Self.translation(40),
                                                                             images: [0: image]))
            XCTAssertEqual(particles.position[0], expected, "bone \(bone)")
        }
    }
}
