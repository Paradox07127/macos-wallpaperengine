import Foundation
@testable import LiveWallpaperProWPE
import simd
import Testing

@Suite("WPEParityPuppetAnimator bone physics")
struct ParityPuppetBonePhysicsTests {
    private static let swing = #"{"r":true,"se":true,"ge":true,"gd":"0 -1 0","m":1,"tp":"10 0 0","rs":100,"rf":30}"#
    private static let dt = 1.0 / 30

    @Test("The first update only records the scene pose; the second one moves the simulated bone")
    func firstUpdateOnlyRecords() throws {
        var animator = try Self.animator(armJSON: Self.swing)
        let rest = animator.boneWorld
        animator.advance(dt: Self.dt)
        #expect(animator.boneWorld == rest)
        animator.advance(dt: Self.dt)
        #expect(Self.hand(animator).y < Self.hand(rest).y)
    }

    @Test("Gravity pulls the tip down until the rest spring and friction hold it still")
    func gravitySettles() throws {
        var animator = try Self.animator(armJSON: Self.swing)
        var heights: [Float] = []
        for _ in 0 ..< 600 {
            animator.advance(dt: Self.dt)
            heights.append(Self.hand(animator).y)
        }
        #expect(try #require(heights.min()) < -0.5)
        #expect(abs(heights[599] - heights[598]) < 1e-4)
        #expect(abs(Self.armAngles(animator).z) > 0.05)
    }

    @Test("Angle limits clamp the simulated offset rotation")
    func angleLimitsClamp() throws {
        let limited = #"{"r":true,"se":true,"ge":true,"gd":"0 -1 0","m":1,"tp":"10 0 0","rs":100,"rf":30,"la":true,"#
            + #""lamin":"-0.05 -0.05 -0.05","lamax":"0.05 0.05 0.05"}"#
        var animator = try Self.animator(armJSON: limited)
        for _ in 0 ..< 600 {
            animator.advance(dt: Self.dt)
            let angles = Self.armAngles(animator)
            #expect(simd_reduce_max(simd_abs(angles)) <= 0.05 + 1e-5)
        }
        #expect(abs(Self.armAngles(animator).z + 0.05) < 1e-5)
    }

    @Test("A child without physics follows its simulated parent and an unsimulated root stays put")
    func childInheritsAndRootStays() throws {
        var animator = try Self.animator(armJSON: Self.swing)
        for _ in 0 ..< 30 {
            animator.advance(dt: Self.dt)
        }
        #expect(animator.boneWorld[0] == matrix_identity_float4x4)
        #expect(simd_almost_equal_elements(animator.boneWorld[2], animator.boneWorld[1] * Self.translation(10, 0, 0), 1e-5))
        #expect(animator.boneWorld[1] != Self.translation(1, 0, 0))
    }

    @Test("A linear impulse moves the next pose by dt times the velocity and a reset clears it")
    func linearImpulseAndReset() throws {
        var animator = try Self.animator(armJSON: #"{"t":true,"se":true,"ti":100}"#)
        animator.advance(dt: Self.dt)
        animator.applyBonePhysicsImpulse(linear: SIMD3(6, 0, 0), angles: .zero, at: 1)
        animator.advance(dt: Self.dt)
        let moved = animator.boneWorld[1].columns.3
        #expect(abs(moved.x - (1 + Float(6.0 / 30))) < 1e-5)
        #expect(abs(moved.y) < 1e-6)
        animator.resetBonePhysics(at: 1)
        animator.advance(dt: Self.dt)
        #expect(animator.boneWorld[1] == Self.translation(1, 0, 0))
    }

    @Test("An angular impulse in degrees turns the next pose and a reset restores the rest pose")
    func angularImpulseAndReset() throws {
        var animator = try Self.animator(armJSON: #"{"r":true,"re":true,"tp":"10 0 0","ri":100}"#)
        animator.advance(dt: Self.dt)
        animator.advance(dt: Self.dt)
        #expect(simd_almost_equal_elements(animator.boneWorld[1], Self.translation(1, 0, 0), 1e-5))
        animator.applyBonePhysicsImpulse(linear: .zero, angles: SIMD3(0, 0, 10), at: 1)
        animator.advance(dt: Self.dt)
        #expect(abs(Self.armAngles(animator).z - 20 * .pi / 180) < 1e-4)
        animator.resetBonePhysics(at: 1)
        animator.advance(dt: Self.dt)
        #expect(simd_almost_equal_elements(animator.boneWorld[1], Self.translation(1, 0, 0), 1e-5))
    }

    @Test("With the default translation lag the bone keeps its scene position after a reset")
    func defaultLagHoldsTheScenePosition() throws {
        var animator = try Self.animator(armJSON: #"{"t":true,"se":true}"#)
        animator.advance(dt: Self.dt)
        animator.applyBonePhysicsImpulse(linear: SIMD3(6, 0, 0), angles: .zero, at: 1)
        animator.advance(dt: Self.dt)
        let moved = animator.boneWorld[1]
        animator.resetBonePhysics(at: 1)
        animator.advance(dt: Self.dt)
        #expect(simd_almost_equal_elements(animator.boneWorld[1], moved, 1e-5))
    }

    @Test("Moving the layer leaves a translating bone and its child behind in the scene")
    func layerMoveLeavesTranslatingBoneBehind() throws {
        var animator = try Self.animator(armJSON: #"{"t":true,"se":true}"#)
        animator.advance(dt: Self.dt)
        animator.advance(dt: Self.dt, model: Self.translation(5, 0, 0))
        #expect(simd_almost_equal_elements(animator.boneWorld[1], Self.translation(-4, 0, 0), 1e-5))
        #expect(simd_almost_equal_elements(animator.boneWorld[2], Self.translation(6, 0, 0), 1e-5))
    }

    @Test("Gravity keeps pointing down the scene when the layer is turned upside down")
    func gravityFollowsTheScene() throws {
        var animator = try Self.animator(armJSON: Self.swing)
        let flipped = simd_float4x4(simd_quatf(angle: .pi, axis: SIMD3(0, 0, 1)))
        for _ in 0 ..< 600 {
            animator.advance(dt: Self.dt, model: flipped)
        }
        #expect(Self.hand(animator).y > 0.5)
    }

    @Test("A layer squashed flat still yields finite bone matrices")
    func degenerateLayerStaysFinite() throws {
        var animator = try Self.animator(armJSON: #"{"r":true,"t":true,"se":true,"tp":"10 0 0","ti":50}"#)
        let squashed = simd_float4x4(diagonal: SIMD4(0, 1, 1, 1))
        animator.advance(dt: Self.dt, model: squashed)
        animator.advance(dt: Self.dt, model: Self.translation(0, 3, 0) * squashed)
        for world in animator.boneWorld {
            #expect([world.columns.0, world.columns.1, world.columns.2, world.columns.3].allSatisfy {
                $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite
            })
        }
    }

    @Test("A script world write on a displaced simulated bone lands exactly and carries its child")
    func scriptWriteIgnoresTheSimulatedOffset() throws {
        var animator = try Self.animator(armJSON: #"{"t":true,"se":true,"ti":100}"#)
        animator.advance(dt: Self.dt)
        animator.applyBonePhysicsImpulse(linear: SIMD3(6, 0, 0), angles: .zero, at: 1)
        animator.advance(dt: Self.dt)
        #expect(animator.boneWorld[1] != Self.translation(1, 0, 0))
        animator.setBoneWorld(Self.translation(20, 0, 0), at: 1)
        #expect(animator.boneWorld[1] == Self.translation(20, 0, 0))
        #expect(animator.boneWorld[2] == Self.translation(30, 0, 0))
    }

    @Test("With an enabled layer the local pose reports the simulated transform")
    func animatedLocalFollowsTheSimulation() throws {
        var animator = try Self.animator(armJSON: #"{"t":true,"se":true,"ti":100}"#, animated: true)
        animator.advance(dt: Self.dt)
        animator.applyBonePhysicsImpulse(linear: SIMD3(6, 0, 0), angles: .zero, at: 1)
        animator.advance(dt: Self.dt)
        #expect(abs(animator.boneLocal[1].columns.3.x - (1 + Float(6.0 / 30))) < 1e-5)
        #expect(simd_almost_equal_elements(animator.boneLocal[1], animator.boneWorld[1], 1e-6))
    }

    @Test("A script move of the parent after a step becomes the history of the next step")
    func scriptMoveFeedsTheNextStep() throws {
        var animator = try Self.animator(armJSON: #"{"t":true,"se":true}"#)
        animator.advance(dt: Self.dt)
        animator.setBoneWorld(Self.translation(3, 0, 0), at: 0)
        animator.advance(dt: Self.dt)
        #expect(simd_almost_equal_elements(animator.boneWorld[1], Self.translation(4, 0, 0), 1e-5))
    }

    @Test("Without a simulated bone there is no state to address")
    func noPhysicsAllocatesNoState() throws {
        let animator = try Self.animator(armJSON: "")
        #expect(animator.bonePhysicsCount == 0)
        #expect(try Self.animator(armJSON: Self.swing).bonePhysicsCount == 3)
    }

    private static func translation(_ x: Float, _ y: Float, _ z: Float) -> simd_float4x4 {
        var matrix = matrix_identity_float4x4
        matrix.columns.3 = SIMD4(x, y, z, 1)
        return matrix
    }

    private static func hand(_ worlds: [simd_float4x4]) -> SIMD4<Float> {
        worlds[2].columns.3
    }

    private static func hand(_ animator: WPEParityPuppetAnimator) -> SIMD4<Float> {
        hand(animator.boneWorld)
    }

    private static func armAngles(_ animator: WPEParityPuppetAnimator) -> SIMD3<Float> {
        WPEParityPuppetAnimator.angles(of: translation(1, 0, 0).inverse * animator.boneWorld[1])
    }

    private static func animator(armJSON: String, animated: Bool = false) throws -> WPEParityPuppetAnimator {
        func floats(_ matrix: simd_float4x4) -> [Float] {
            [matrix.columns.0, matrix.columns.1, matrix.columns.2, matrix.columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }
        }
        let bones = [
            WPEPuppetBone(index: 0, parentIndex: nil, rawMatrix: floats(matrix_identity_float4x4), name: "root"),
            WPEPuppetBone(index: 1, parentIndex: 0, rawMatrix: floats(translation(1, 0, 0)), name: "arm",
                          simulationJSON: armJSON, physics: WPEPuppetBonePhysics(json: armJSON, mdlvVersion: 26)),
            WPEPuppetBone(index: 2, parentIndex: 1, rawMatrix: floats(translation(10, 0, 0)), name: "hand"),
        ]
        let idle = WPEPuppetAnimation(id: 1, name: "idle", mode: "loop", fps: 30, frameCount: 1, channels: [])
        return WPEParityPuppetAnimator(
            model: WPEPuppetModel(version: 26, meshes: [], bones: bones, animations: [idle]),
            layers: animated ? [WPESceneAnimationLayer(id: 1, rate: 1, visible: true, blend: 1, animation: 1)] : []
        )
    }
}
