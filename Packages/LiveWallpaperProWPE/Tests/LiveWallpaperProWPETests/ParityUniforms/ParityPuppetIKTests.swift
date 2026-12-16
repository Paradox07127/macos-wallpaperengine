import Foundation
@testable import LiveWallpaperProWPE
import simd
import Testing

@Suite("WPEParityPuppetAnimator IK chains")
struct ParityPuppetIKTests {
    @Test("A two-section chain bends so its end lands on a reachable target with section lengths kept")
    func twoSectionsReachTarget() {
        var animator = Self.animator(sections: 2, target: SIMD3(12, 9, 0))
        animator.advance(dt: 1.0 / 30)
        let shoulder = Self.position(animator, 1), elbow = Self.position(animator, 2), hand = Self.position(animator, 3)
        #expect(simd_length(hand - SIMD3(12, 9, 0)) < 0.32)
        #expect(abs(simd_distance(shoulder, elbow) - 10) < 1e-3)
        #expect(abs(simd_distance(elbow, hand) - 10) < 1e-3)
        #expect(simd_length(shoulder) < 1e-5)
        let upperAxis = animator.boneWorld[1].columns.0
        #expect(simd_length(SIMD3(upperAxis.x, upperAxis.y, upperAxis.z) - simd_normalize(elbow - shoulder)) < 1e-3)
        #expect(simd_almost_equal_elements(simd_float3x3(Self.axes(animator.boneWorld[3])), matrix_identity_float3x3, 1e-5))
    }

    @Test("A three-section chain reaches a target inside its length")
    func threeSectionsReachTarget() {
        var animator = Self.animator(sections: 3, target: SIMD3(5, 20, 0))
        animator.advance(dt: 1.0 / 30)
        #expect(simd_length(Self.position(animator, 4) - SIMD3(5, 20, 0)) < 0.32)
        for bone in 1 ... 3 {
            #expect(abs(simd_distance(Self.position(animator, bone), Self.position(animator, bone + 1)) - 10) < 1e-3)
        }
    }

    @Test("A target beyond the chain length leaves the chain straight at full length toward it")
    func farTargetClampsToChainLength() {
        var animator = Self.animator(sections: 2, target: SIMD3(0, 50, 0))
        animator.advance(dt: 1.0 / 30)
        #expect(simd_length(Self.position(animator, 2) - SIMD3(0, 10, 0)) < 1e-3)
        #expect(simd_length(Self.position(animator, 3) - SIMD3(0, 20, 0)) < 1e-3)
    }

    @Test("An ikce joint keeps its bend relative to its parent inside ikrminl ... ikrmaxl")
    func constrainedElbowStaysInRange() {
        var free = Self.animator(sections: 2, target: SIMD3(12, 9, 0))
        free.advance(dt: 1.0 / 30)
        #expect(abs(Self.bend(free)) > 1)
        var limited = Self.animator(sections: 2, target: SIMD3(12, 9, 0),
                                    jointJSON: #"{"ikce":true,"ikrminl":0,"ikrmaxl":0.5}"#)
        limited.advance(dt: 1.0 / 30)
        #expect(Self.bend(limited) > -1e-3)
        #expect(Self.bend(limited) < 0.5 + 1e-3)
    }

    @Test("ikr turns the end toward a far target by (distance - 1) / ikrd, and without it the end copies the target")
    func rangeBlendsEndOrientation() {
        let ranged = #"{"ik":true,"ikr":true,"ikrd":10}"#
        func endAngle(_ target: SIMD3<Float>, _ json: String) -> Float {
            var animator = Self.animator(sections: 2, target: target, endJSON: json)
            animator.advance(dt: 1.0 / 30)
            let axis = animator.boneWorld[3].columns.0
            return atan2(axis.y, axis.x)
        }
        #expect(abs(endAngle(SIMD3(0, 25.5, 0), ranged) - 0.45 * .pi / 2) < 1e-3)
        #expect(abs(endAngle(SIMD3(0, 100, 0), ranged) - .pi / 2) < 1e-3)
        #expect(abs(endAngle(SIMD3(0, 25.5, 0), #"{"ik":true}"#)) < 1e-5)
    }

    @Test("A puppet with an IK chain gets per-bone physics state even when no bone simulates")
    func chainAllocatesPhysicsState() {
        #expect(Self.animator(sections: 2, target: SIMD3(12, 9, 0)).bonePhysicsCount == 4)
    }

    @Test("Without an enabled layer the chain is not solved and IK joints follow their parents at rest")
    func restPathSkipsTheSolver() {
        var animator = Self.animator(sections: 2, target: SIMD3(12, 9, 0), animated: false)
        animator.advance(dt: 1.0 / 30)
        #expect(simd_length(Self.position(animator, 2) - SIMD3(10, 0, 0)) < 1e-5)
        #expect(simd_length(Self.position(animator, 3) - SIMD3(20, 0, 0)) < 1e-5)
    }

    @Test("The goal rests at the alternate target matrix when the skeleton supplies one")
    func alternateTargetMatrixIsTheGoal() {
        var animator = Self.animator(sections: 2, target: SIMD3(0, 50, 0), restTarget: SIMD3(12, 9, 0))
        animator.advance(dt: 1.0 / 30)
        #expect(simd_length(Self.position(animator, 3) - SIMD3(12, 9, 0)) < 0.32)
    }

    @Test("A script world write on an IK joint lands exactly, moves its child and is not re-solved")
    func scriptWriteOnAnIKJointIsExact() {
        var animator = Self.animator(sections: 2, target: SIMD3(12, 9, 0))
        animator.advance(dt: 1.0 / 30)
        let shoulder = animator.boneWorld[1]
        let written = Self.translation(SIMD3(3, -4, 0))
        animator.setBoneWorld(written, at: 2)
        #expect(simd_almost_equal_elements(animator.boneWorld[2], written, 1e-5))
        #expect(simd_almost_equal_elements(animator.boneWorld[3], written * animator.boneLocal[3], 1e-5))
        #expect(animator.boneWorld[1] == shoulder)
    }

    private static func bend(_ animator: WPEParityPuppetAnimator) -> Float {
        let upper = position(animator, 2) - position(animator, 1)
        let lower = position(animator, 3) - position(animator, 2)
        return atan2(simd_cross(upper, lower).z, simd_dot(upper, lower))
    }

    private static func axes(_ matrix: simd_float4x4) -> simd_float3x3 {
        simd_float3x3(SIMD3(matrix.columns.0.x, matrix.columns.0.y, matrix.columns.0.z),
                      SIMD3(matrix.columns.1.x, matrix.columns.1.y, matrix.columns.1.z),
                      SIMD3(matrix.columns.2.x, matrix.columns.2.y, matrix.columns.2.z))
    }

    private static func position(_ animator: WPEParityPuppetAnimator, _ bone: Int) -> SIMD3<Float> {
        let column = animator.boneWorld[bone].columns.3
        return SIMD3(column.x, column.y, column.z)
    }

    private static func translation(_ offset: SIMD3<Float>) -> simd_float4x4 {
        var matrix = matrix_identity_float4x4
        matrix.columns.3 = SIMD4(offset, 1)
        return matrix
    }

    private static func animator(sections: Int, target: SIMD3<Float>, jointJSON: String = "", endJSON: String = "",
                                 restTarget: SIMD3<Float>? = nil, animated: Bool = true) -> WPEParityPuppetAnimator {
        func floats(_ matrix: simd_float4x4) -> [Float] {
            [matrix.columns.0, matrix.columns.1, matrix.columns.2, matrix.columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }
        }
        let end = sections + 1
        var bones = [
            WPEPuppetBone(index: 0, parentIndex: nil, rawMatrix: floats(matrix_identity_float4x4), name: "base"),
            WPEPuppetBone(index: 1, parentIndex: 0, rawMatrix: floats(matrix_identity_float4x4), name: "shoulder"),
        ]
        for index in 2 ... end {
            let json = index == end ? endJSON : jointJSON
            bones.append(WPEPuppetBone(index: index, parentIndex: index - 1, rawMatrix: floats(translation(SIMD3(10, 0, 0))),
                                       name: "joint\(index)", simulationType: 2, simulationJSON: json,
                                       physics: WPEPuppetBonePhysics(json: json, mdlvVersion: 26)))
        }
        let link = WPEPuppetIK.Link(boneIndex: end, flags: 1, reach: Float(10 * sections), minimum: 0,
                                    bones: Array(1 ... end))
        let ik = WPEPuppetIK(
            targets: [WPEPuppetIK.Target(name: "goal", boneIndex: end, kind: 0, matrix: translation(target),
                                         restMatrix: restTarget.map(translation))],
            lengths: [0, 0] + [Float](repeating: 10, count: sections),
            restDirections: (0 ... end).map { $0 >= 1 && $0 < end ? [$0 + 1: SIMD3(1, 0, 0)] : [:] },
            chains: [WPEPuppetIK.Chain(boneIndex: 1, targets: [],
                                       segments: [WPEPuppetIK.Segment(boneIndex: 1, links: [link])])]
        )
        let idle = WPEPuppetAnimation(id: 1, name: "idle", mode: "loop", fps: 30, frameCount: 1, channels: [])
        return WPEParityPuppetAnimator(
            model: WPEPuppetModel(version: 26, meshes: [], bones: bones, animations: [idle], ik: ik),
            layers: animated ? [WPESceneAnimationLayer(id: 1, rate: 1, visible: true, blend: 1, animation: 1)] : []
        )
    }
}
