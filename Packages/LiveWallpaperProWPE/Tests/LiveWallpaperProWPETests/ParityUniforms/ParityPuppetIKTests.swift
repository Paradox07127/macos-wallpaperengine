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

    @Test("A sampled target track moves the goal, and a track flagged 1 leaves the authored goal")
    func targetTrackMovesTheGoal() {
        var tracked = Self.animator(sections: 2, target: SIMD3(0, 50, 0), targetTrack: (0, SIMD3(12, 9, 0)))
        tracked.advance(dt: 1.0 / 30)
        #expect(simd_length(Self.position(tracked, 3) - SIMD3(12, 9, 0)) < 0.32)
        var skipped = Self.animator(sections: 2, target: SIMD3(0, 50, 0), targetTrack: (1, SIMD3(12, 9, 0)))
        skipped.advance(dt: 1.0 / 30)
        #expect(simd_length(Self.position(skipped, 3) - SIMD3(0, 20, 0)) < 1e-3)
    }

    @Test("A constraint on the goal bone pulls the chain target toward its source before the solve", arguments: [UInt32(0), 1])
    func goalConstraintMovesTheTarget(flags: UInt32) {
        var animator = Self.animator(sections: 2, target: SIMD3(24, 18, 0), goalConstraint: (flags, 0.5))
        animator.advance(dt: 1.0 / 30)
        #expect(simd_length(Self.position(animator, 3) - SIMD3(12, 9, 0)) < 0.32)
    }

    @Test("A flag-2 goal constraint pulls the target toward its projection on the source bone's X axis line")
    func axisGoalConstraintProjectsTheTarget() {
        var animator = Self.animator(sections: 2, target: SIMD3(12, 9, 0), goalConstraint: (2, 0.5))
        animator.advance(dt: 1.0 / 30)
        #expect(simd_length(Self.position(animator, 3) - SIMD3(12, 4.5, 0)) < 0.32)
    }

    @Test("A flag-0x10000 goal constraint pulls the target toward the source X axis point clamped to the remaining reach, or toward the source origin behind it",
          arguments: [[12, 9, 12, 4.5], [30, 9, 19.684, 3.543], [-12, 9, -6, 4.5]] as [[Float]])
    func reachGoalConstraintProjectsTheTarget(values: [Float]) {
        let target = SIMD3(values[0], values[1], 0), expected = SIMD3(values[2], values[3], 0)
        var animator = Self.animator(sections: 2, target: target, goalConstraint: (0x10000, 0.5))
        animator.advance(dt: 1.0 / 30)
        #expect(simd_length(Self.position(animator, 3) - expected) < 0.32)
    }

    @Test("A bone constraint lerps translation, scale and Euler angles toward its source by the sampled slot weight")
    func boneConstraintFollowsItsSourceByWeight() {
        func floats(_ matrix: simd_float4x4) -> [Float] {
            [matrix.columns.0, matrix.columns.1, matrix.columns.2, matrix.columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }
        }
        func animator(weight: Float?) -> WPEParityPuppetAnimator {
            var source = simd_float4x4(simd_quatf(angle: .pi / 2, axis: SIMD3(0, 0, 1)))
            source.columns.3 = SIMD4(10, 0, 0, 1)
            let bones = [
                WPEPuppetBone(index: 0, parentIndex: nil, rawMatrix: floats(source), name: "source"),
                WPEPuppetBone(index: 1, parentIndex: nil, rawMatrix: floats(Self.translation(SIMD3(0, 5, 0))),
                              name: "follower"),
            ]
            let constraint = WPEPuppetIK.Constraint(boneIndex: 1, weightIndex: 0, sourceBone: 0, flags: 0, parameter: 0,
                                                    value: 0)
            let ik = WPEPuppetIK(constraints: [constraint])
            let curves = weight.map { [WPEPuppetAnimationCurve(reserved: 0, values: [$0, $0], sourceRange: 0 ..< 0)] } ?? []
            let tail = WPEPuppetAnimationTail(mdlaVersion: 6, sourceRange: 0 ..< 0, blendCurves: nil, scalarCurves: nil,
                                              unknownSegments: [], constraintCurves: curves)
            let idle = WPEPuppetAnimation(id: 1, name: "idle", mode: "loop", fps: 30, frameCount: 1, channels: [], tail: tail)
            return WPEParityPuppetAnimator(
                model: WPEPuppetModel(version: 26, meshes: [], bones: bones, animations: [idle], ik: ik),
                layers: [WPESceneAnimationLayer(id: 1, rate: 1, visible: true, blend: 1, animation: 1)]
            )
        }
        let half = animator(weight: 0.5)
        #expect(simd_length(Self.position(half, 1) - SIMD3(5, 2.5, 0)) < 1e-5)
        let axis = half.boneWorld[1].columns.0
        #expect(abs(atan2(axis.y, axis.x) - .pi / 4) < 1e-5)
        #expect(abs(simd_length(SIMD3(axis.x, axis.y, axis.z)) - 1) < 1e-5)
        let unweighted = animator(weight: nil)
        #expect(simd_almost_equal_elements(unweighted.boneWorld[1], Self.translation(SIMD3(0, 5, 0)), 1e-6))
    }

    @Test("A physics link's middle joint falls by mass × scene gravity × dt² on its first step")
    func ropeJointFallsUnderSceneGravity() {
        var forces = WPEParityPuppetAnimator.SceneForces()
        forces.gravityDirection = SIMD3(0, 0, -1)
        forces.gravityStrength = 3
        var animator = Self.animator(sections: 2, target: SIMD3(12, 9, 0), endJSON: #"{"ik":true,"ge":true,"m":2}"#,
                                     linkFlags: 4)
        let dt: Float = 1.0 / 30
        animator.advance(dt: Double(dt), forces: forces)
        #expect(simd_length(Self.position(animator, 2) - SIMD3(10, 0, -6 * dt * dt)) < 1e-6)
        #expect(simd_length(Self.position(animator, 3) - SIMD3(20, 0, 0)) < 1e-6)
    }

    @Test("Enabled wind pushes a rope joint by strength × max(0, simplex(time, x / width × 10)) × direction × dt²")
    func ropeJointFollowsSceneWind() {
        var forces = WPEParityPuppetAnimator.SceneForces()
        forces.gravityStrength = 0
        forces.windEnabled = true
        forces.windDirection = SIMD3(0, 1, 0)
        forces.windStrength = 2
        forces.orthogonalWidth = 64
        forces.time = 1.6
        let noise = WPEParityParticleNoise.simplex2(1.6, 10 / 64 * 10)
        #expect(noise > 0.05)
        #expect(WPEParityParticleNoise.simplex2(3.7, 10 / 64 * 10) < -0.05)
        let dt: Float = 1.0 / 30
        func joint(_ forces: WPEParityPuppetAnimator.SceneForces) -> SIMD3<Float> {
            var animator = Self.animator(sections: 2, target: SIMD3(12, 9, 0), endJSON: #"{"ik":true}"#, linkFlags: 4)
            animator.advance(dt: Double(dt), forces: forces)
            return Self.position(animator, 2)
        }
        #expect(simd_length(joint(forces) - SIMD3(10, 2 * noise * dt * dt, 0)) < 1e-6)
        forces.time = 3.7
        #expect(simd_length(joint(forces) - SIMD3(10, 0, 0)) < 1e-6)
        forces.time = 1.6
        forces.windEnabled = false
        #expect(simd_length(joint(forces) - SIMD3(10, 0, 0)) < 1e-6)
    }

    @Test("The solve pulls a stretched rope back to its section lengths in the history the next step integrates")
    func ropeHistoryKeepsSectionLengths() {
        var forces = WPEParityPuppetAnimator.SceneForces()
        forces.gravityStrength = 9000
        var animator = Self.animator(sections: 2, target: SIMD3(12, 9, 0), endJSON: #"{"ik":true,"ge":true,"m":1}"#,
                                     linkFlags: 4)
        animator.advance(dt: 1.0 / 30, forces: forces)
        #expect(simd_length(Self.position(animator, 2) - SIMD3(10, -10, 0)) < 1e-3)
        animator.advance(dt: 1.0 / 30, forces: forces)
        let s = Float(0.5).squareRoot(), backward = SIMD3(10, -10, 0) + (Float(200).squareRoot() - 10) * SIMD3(s, s, 0)
        let constrained = simd_normalize(backward) * 10
        let expected = constrained + constrained - SIMD3(10, 0, 0) + SIMD3(0, -10, 0)
        #expect(simd_length(Self.position(animator, 2) - expected) < 1e-2)
    }

    @Test("A rope joint integrates gravity over the whole frame delta, not the 1/15 s bone spring cap")
    func ropeIntegratesTheUncappedDelta() {
        var forces = WPEParityPuppetAnimator.SceneForces()
        forces.gravityDirection = SIMD3(0, 0, -1)
        forces.gravityStrength = 3
        var animator = Self.animator(sections: 2, target: SIMD3(12, 9, 0), endJSON: #"{"ik":true,"ge":true,"m":2}"#,
                                     linkFlags: 4)
        animator.advance(dt: 0.1, forces: forces)
        #expect(simd_length(Self.position(animator, 2) - SIMD3(10, 0, -6 * 0.01)) < 1e-6)
    }

    @Test("A held zero-delta update keeps a moving rope in place and does not change how it resumes")
    func heldUpdateFreezesTheRope() {
        var forces = WPEParityPuppetAnimator.SceneForces()
        forces.gravityDirection = SIMD3(0, 0, -1)
        forces.gravityStrength = 3
        func animator() -> WPEParityPuppetAnimator {
            var animator = Self.animator(sections: 2, target: SIMD3(12, 9, 0),
                                         endJSON: #"{"ik":true,"ge":true,"m":2}"#, linkFlags: 4)
            animator.advance(dt: 1.0 / 30, forces: forces)
            animator.advance(dt: 1.0 / 30, forces: forces)
            return animator
        }
        var held = animator(), unheld = animator()
        let moving = Self.position(held, 2)
        held.advance(dt: 0, forces: forces)
        held.advance(dt: 0, forces: forces)
        #expect(simd_length(Self.position(held, 2) - moving) < 1e-6)
        held.advance(dt: 1.0 / 30, forces: forces)
        unheld.advance(dt: 1.0 / 30, forces: forces)
        #expect(held.boneWorld == unheld.boneWorld)
    }

    @Test("On the first pass a reach constraint reflects a joint bent toward the source axis onto the other side")
    func reachConstraintReflectsTheBend() {
        var animator = Self.animator(sections: 2, target: SIMD3(5, 12, 0), goalConstraint: (0x10000, 1),
                                     constraintSource: SIMD3(0, 12, 0))
        animator.advance(dt: 1.0 / 30)
        let shoulder = Self.position(animator, 1), elbow = Self.position(animator, 2), hand = Self.position(animator, 3)
        #expect(simd_length(hand - SIMD3(5, 12, 0)) < 0.32)
        #expect(simd_cross(hand - shoulder, elbow - shoulder).z > 1)
    }

    @Test("A flag-2 goal already on the source axis stays finite and in place")
    func axisGoalOnTheAxisStaysFinite() {
        var animator = Self.animator(sections: 2, target: SIMD3(12, 0, 0), goalConstraint: (2, 0.5))
        animator.advance(dt: 1.0 / 30)
        #expect(Self.finite(animator))
    }

    @Test("A goal on the chain root stays finite with a minimum distance or with zero-length sections")
    func degenerateChainsStayFinite() {
        var rooted = Self.animator(sections: 2, target: .zero, minimum: 5)
        rooted.advance(dt: 1.0 / 30)
        #expect(Self.finite(rooted))
        var folded = Self.animator(sections: 2, target: .zero, sectionLength: 0)
        folded.advance(dt: 1.0 / 30)
        #expect(Self.finite(folded))
    }

    private static func finite(_ animator: WPEParityPuppetAnimator) -> Bool {
        (animator.boneWorld + animator.palette).allSatisfy { matrix in
            [matrix.columns.0, matrix.columns.1, matrix.columns.2, matrix.columns.3].allSatisfy {
                $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite
            }
        }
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
                                 restTarget: SIMD3<Float>? = nil, animated: Bool = true,
                                 targetTrack: (flags: UInt32, translation: SIMD3<Float>)? = nil,
                                 goalConstraint: (flags: UInt32, weight: Float)? = nil,
                                 constraintSource: SIMD3<Float>? = nil, sectionLength: Float = 10, minimum: Float = 0,
                                 linkFlags: UInt32 = 1) -> WPEParityPuppetAnimator {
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
            bones.append(WPEPuppetBone(index: index, parentIndex: index - 1,
                                       rawMatrix: floats(translation(SIMD3(sectionLength, 0, 0))),
                                       name: "joint\(index)", simulationType: 2, simulationJSON: json,
                                       physics: WPEPuppetBonePhysics(json: json, mdlvVersion: 26)))
        }
        if let constraintSource {
            bones.append(WPEPuppetBone(index: end + 1, parentIndex: nil, rawMatrix: floats(translation(constraintSource)),
                                       name: "source"))
        }
        let link = WPEPuppetIK.Link(boneIndex: end, flags: linkFlags, reach: sectionLength * Float(sections),
                                    minimum: minimum, bones: Array(1 ... end))
        let ik = WPEPuppetIK(
            targets: [WPEPuppetIK.Target(name: "goal", boneIndex: end, kind: 0, matrix: translation(target),
                                         restMatrix: restTarget.map(translation))],
            lengths: [0, 0] + [Float](repeating: sectionLength, count: sections),
            restDirections: (0 ... end).map { $0 >= 1 && $0 < end ? [$0 + 1: SIMD3(1, 0, 0)] : [:] },
            chains: [WPEPuppetIK.Chain(boneIndex: 1, targets: goalConstraint == nil ? [] : [0],
                                       segments: [WPEPuppetIK.Segment(boneIndex: 1, links: [link])])],
            constraints: goalConstraint.map {
                [WPEPuppetIK.Constraint(boneIndex: end, weightIndex: 0, sourceBone: constraintSource == nil ? 0 : end + 1,
                                        flags: $0.flags, parameter: 0, value: 0)]
            } ?? []
        )
        let channels: [WPEPuppetAnimChannel] = targetTrack.map { track in
            let key = WPEPuppetAnimKey(frame: 0, translation: track.translation, euler: .zero, scale: .one)
            return [WPEPuppetAnimChannel(boneIndex: 0, keyframes: [key, key], flags: track.flags)]
        } ?? []
        let tail = WPEPuppetAnimationTail(mdlaVersion: 6, sourceRange: 0 ..< 0, blendCurves: nil, scalarCurves: nil,
                                          unknownSegments: [], targetChannels: channels,
                                          constraintCurves: goalConstraint.map {
                                              [WPEPuppetAnimationCurve(reserved: 0, values: [$0.weight, $0.weight],
                                                                       sourceRange: 0 ..< 0)]
                                          } ?? [])
        let idle = WPEPuppetAnimation(id: 1, name: "idle", mode: "loop", fps: 30, frameCount: 1, channels: [], tail: tail)
        return WPEParityPuppetAnimator(
            model: WPEPuppetModel(version: 26, meshes: [], bones: bones, animations: [idle], ik: ik),
            layers: animated ? [WPESceneAnimationLayer(id: 1, rate: 1, visible: true, blend: 1, animation: 1)] : []
        )
    }
}
