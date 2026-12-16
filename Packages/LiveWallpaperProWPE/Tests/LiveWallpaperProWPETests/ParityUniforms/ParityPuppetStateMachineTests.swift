import Foundation
@testable import LiveWallpaperProWPE
import simd
import XCTest

final class ParityPuppetStateMachineTests: XCTestCase {
    private func clip(id: Int, x: [Float], flags: UInt32 = 0, y: [Float]? = nil) -> WPEPuppetAnimation {
        let keys = x.enumerated().map { frame, value in
            WPEPuppetAnimKey(frame: frame, translation: SIMD3(value, y?[frame] ?? 0, 0), euler: .zero, scale: .one)
        }
        return WPEPuppetAnimation(id: id, name: "a\(id)", mode: "loop", fps: 4, frameCount: x.count - 1,
                                  channels: [WPEPuppetAnimChannel(boneIndex: 0, keyframes: keys)], flags: flags)
    }

    private let speed = WPEPuppetBlendParameter(id: 3, name: "speed", defaultValue: 0, minimum: 0, maximum: 4)

    private func model(machine: WPEPuppetStateMachine? = nil, blends: [WPEPuppetBlendAnimation] = [],
                       clips: [WPEPuppetAnimation]? = nil) -> WPEPuppetModel {
        WPEPuppetModel(version: 26, meshes: [],
                       bones: [WPEPuppetBone(index: 0, parentIndex: nil,
                                             rawMatrix: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1])],
                       animations: clips ?? [clip(id: 1, x: [0, 0, 0, 0, 0, 0, 0, 0, 0]), clip(id: 2, x: [8, 8, 8, 8, 8])],
                       stateMachines: machine.map { [$0] } ?? [], blendParameters: [speed], blendAnimations: blends)
    }

    private func machine(_ toRun: WPEPuppetStateMachine.Transition) -> WPEPuppetStateMachine {
        WPEPuppetStateMachine(
            id: 5, name: "walk", initialTarget: 0,
            targets: [.init(id: 1, name: "idle", state: 0), .init(id: 2, name: "run", state: 1)],
            states: [
                .init(id: 10, name: "Idle", motion: 0, speed: 1, loops: 0 ... 0, flags: 0, transitions: 0 ..< 1),
                .init(id: 11, name: "Run", motion: 1, speed: 1, loops: 0 ... 0, flags: 0, transitions: 1 ..< 2),
            ],
            transitions: [toRun, .init(id: 21, target: -1, destination: 0, blend: 0)]
        )
    }

    private func animator(_ machine: WPEPuppetStateMachine) -> WPEParityPuppetAnimator {
        WPEParityPuppetAnimator(model: model(machine: machine), layers: [
            WPESceneAnimationLayer(id: 1, rate: 1, visible: true, blend: 1, animation: -1, stateMachine: 5),
        ])
    }

    private func rootX(_ animator: WPEParityPuppetAnimator) -> Float {
        animator.boneWorld[0].columns.3.x
    }

    func testImmediateTransitionEntersTheTargetStateAtOnce() {
        var animator = animator(machine(.init(id: 20, target: 1, destination: 1, blend: 0)))
        XCTAssertEqual(animator.stateName(at: 0), "Idle")
        XCTAssertTrue(animator.requestTarget(at: 0, named: "run", force: false, blend: -1))
        XCTAssertEqual(animator.stateName(at: 0), "Run")
        animator.advance(dt: 0)
        XCTAssertEqual(rootX(animator), 8)
        XCTAssertFalse(animator.requestTarget(at: 0, named: "missing", force: false, blend: -1))
    }

    func testEndTriggeredTransitionWaitsForTheClipEndThenTheAutomaticOneReturns() {
        var animator = animator(machine(.init(id: 20, target: 1, destination: 1, blend: 0, flags: 2)))
        XCTAssertTrue(animator.requestTarget(at: 0, named: "run", force: false, blend: -1))
        XCTAssertEqual(animator.stateName(at: 0), "Idle")
        animator.advance(dt: 1.5)
        XCTAssertEqual(animator.stateName(at: 0), "Idle")
        animator.advance(dt: 0.75)
        XCTAssertEqual(animator.stateName(at: 0), "Run")
        animator.advance(dt: 1.0)
        XCTAssertEqual(animator.stateName(at: 0), "Idle")
    }

    func testCrossfadeEasesFromThePreviousStateOverTheBlendTime() {
        var animator = animator(machine(.init(id: 20, target: 1, destination: 1, blend: 0.4, flags: 0x20)))
        XCTAssertTrue(animator.requestTarget(at: 0, named: "run", force: false, blend: -1))
        animator.advance(dt: 0.2)
        XCTAssertEqual(rootX(animator), 8 * 0.25, accuracy: 1e-4)
        animator.advance(dt: 0.2)
        XCTAssertEqual(rootX(animator), 8, accuracy: 1e-4)
    }

    func testForcedRequestSkipsTheTransitionAndTheFade() {
        var animator = animator(machine(.init(id: 20, target: 1, destination: 1, blend: 0.4, flags: 2)))
        XCTAssertTrue(animator.requestTarget(at: 0, named: "run", force: true, blend: -1))
        XCTAssertEqual(animator.stateName(at: 0), "Run")
        animator.advance(dt: 0)
        XCTAssertEqual(rootX(animator), 8)
    }

    func testPhaseStartCarriesTheNormalizedTimeOfThePreviousState() {
        var animator = animator(machine(.init(id: 20, target: 1, destination: 1, blend: 0, flags: 0x400)))
        animator.advance(dt: 0.5)
        XCTAssertTrue(animator.requestTarget(at: 0, named: "run", force: false, blend: -1))
        XCTAssertEqual(animator.stateName(at: 0), "Run")
        XCTAssertEqual(animator.layers[0].time, 0.25, accuracy: 1e-6)
    }

    func testEnteringAStateEmitsTheOldExitThenTheNewEnterEventsOnce() {
        var animator = WPEParityPuppetAnimator(model: model(machine: WPEPuppetStateMachine(
            id: 5, name: "walk", initialTarget: 0,
            targets: [.init(id: 1, name: "idle", state: 0), .init(id: 2, name: "run", state: 1)],
            states: [
                .init(id: 10, name: "Idle", motion: 0, speed: 1, loops: 0 ... 0, flags: 0, transitions: 0 ..< 1,
                      enterEvents: ["idleIn"], exitEvents: ["idleOut"]),
                .init(id: 11, name: "Run", motion: 1, speed: 1, loops: 0 ... 0, flags: 0, transitions: 1 ..< 1,
                      enterEvents: ["runIn", "runGo"], exitEvents: ["runOut"]),
            ],
            transitions: [.init(id: 20, target: 1, destination: 1, blend: 0)]
        )), layers: [WPESceneAnimationLayer(id: 1, rate: 1, visible: true, blend: 1, animation: -1, stateMachine: 5)])
        XCTAssertTrue(animator.requestTarget(at: 0, named: "run", force: false, blend: -1))
        animator.advance(dt: 0)
        XCTAssertEqual(animator.stateEvents.map(\.name), ["idleOut", "runIn", "runGo"])
        XCTAssertEqual(animator.stateEvents.map(\.sceneIndex), [0, 0, 0])
        animator.advance(dt: 0)
        XCTAssertTrue(animator.stateEvents.isEmpty)
        XCTAssertTrue(animator.requestTarget(at: 0, named: "run", force: true, blend: -1))
        animator.advance(dt: 0)
        XCTAssertTrue(animator.stateEvents.isEmpty)
    }

    func testRootMotionMovesTheOriginAlongTheLayerAxesAndTurnsTheYaw() {
        let world = simd_float4x4(simd_quatf(angle: .pi / 2, axis: SIMD3(0, 0, 1)))
        let upright = WPEParityPuppetAnimator.applyRootMotion(SIMD4(1, 0, 0, 0.5), origin: SIMD3(10, 0, 0),
                                                              angles: SIMD3(0, 0.2, 0), world: world)
        XCTAssertEqual(simd_distance(upright.origin, SIMD3(10, 1, 0)), 0, accuracy: 1e-5)
        XCTAssertEqual(upright.angles.y, 0.7, accuracy: 1e-6)
        let tilted = WPEParityPuppetAnimator.applyRootMotion(SIMD4(0, 0, 0, 0.5), origin: .zero,
                                                             angles: SIMD3(0.3, 0, 0), world: matrix_identity_float4x4)
        func rotation(_ angles: SIMD3<Float>) -> simd_float3x3 {
            simd_float3x3(simd_quatf(angle: angles.z, axis: SIMD3(0, 0, 1)) * simd_quatf(angle: angles.y, axis: SIMD3(0, 1, 0))
                * simd_quatf(angle: angles.x, axis: SIMD3(1, 0, 0)))
        }
        let expected = rotation(SIMD3(0.3, 0, 0)) * rotation(SIMD3(0, 0.5, 0))
        let actual = rotation(tilted.angles)
        for column in 0 ..< 3 {
            XCTAssertEqual(simd_distance(actual[column], expected[column]), 0, accuracy: 1e-5)
        }
    }

    func testOneDimensionalBlendInterpolatesNeighbouringSamples() {
        let blend = WPEPuppetBlendAnimation(id: 4, name: "move", parameterX: 0, parameterY: nil, samples: [
            .init(animation: 0, position: SIMD2(0, 0)), .init(animation: 1, position: SIMD2(0.5, 0)),
            .init(animation: 2, position: SIMD2(1, 0)),
        ], referenceSample: 0)
        func weights(_ value: Float) -> [Float] {
            let picks = WPEParityPuppetBlendTree.weights(blend, parameters: [speed], values: [value])
            return (0 ..< 3).map { sample in picks.first { $0.sample == sample }?.weight ?? 0 }
        }
        XCTAssertEqual(weights(1), [0.5, 0.5, 0])
        XCTAssertEqual(weights(0), [1, 0, 0])
        XCTAssertEqual(weights(5), [0, 0, 1])
        XCTAssertEqual(weights(3), [0, 0.5, 0.5])
    }

    func testTwoDimensionalBlendUsesBarycentricWeightsThenTheNearestEdge() {
        let blend = WPEPuppetBlendAnimation(
            id: 4, name: "aim", parameterX: 0, parameterY: 1,
            samples: [.init(animation: 0, position: SIMD2(0, 0)), .init(animation: 1, position: SIMD2(1, 0)),
                      .init(animation: 2, position: SIMD2(0, 1))],
            referenceSample: 0, triangles: [SIMD3(0, 1, 2)], edges: [SIMD2(0, 1), SIMD2(1, 2), SIMD2(2, 0)]
        )
        let parameters = [speed, WPEPuppetBlendParameter(id: 6, name: "aim", defaultValue: 0, minimum: 0, maximum: 4)]
        func weights(_ x: Float, _ y: Float) -> [Float] {
            let picks = WPEParityPuppetBlendTree.weights(blend, parameters: parameters, values: [x, y])
            return (0 ..< 3).map { sample in picks.first { $0.sample == sample }?.weight ?? 0 }
        }
        XCTAssertEqual(weights(1, 1), [0.5, 0.25, 0.25])
        XCTAssertEqual(weights(4, 4), [0, 0.5, 0.5])
    }

    func testBlendAnimationLayerFollowsItsParameter() {
        let blend = WPEPuppetBlendAnimation(id: 4, name: "move", parameterX: 0, parameterY: nil, samples: [
            .init(animation: 0, position: SIMD2(0, 0)), .init(animation: 1, position: SIMD2(1, 0)),
        ], referenceSample: 0)
        var animator = WPEParityPuppetAnimator(model: model(blends: [blend]), layers: [
            WPESceneAnimationLayer(id: 1, rate: 1, visible: true, blend: 1, animation: -1, blendAnimation: 4,
                                   parameters: [3: 1]),
        ])
        XCTAssertEqual(rootX(animator), 2, accuracy: 1e-4)
        XCTAssertTrue(animator.setBlendParameter(9, named: "speed", at: 0))
        animator.advance(dt: 0)
        XCTAssertEqual(rootX(animator), 8, accuracy: 1e-4)
        XCTAssertFalse(animator.setBlendParameter(.nan, named: "speed", at: 0))
    }

    func testRootMotionExtractsOnlyTheFlaggedAxes() {
        let walk = clip(id: 1, x: [0, 4], flags: 0x800, y: [0, 2])
        var animator = WPEParityPuppetAnimator(model: model(clips: [walk]), layers: [
            WPESceneAnimationLayer(id: 1, rate: 1, visible: true, blend: 1, animation: 1),
        ])
        animator.advance(dt: 0.125)
        XCTAssertEqual(animator.rootMotion.x, 2, accuracy: 1e-5)
        XCTAssertEqual(animator.rootMotion.y, 0)
        animator.advance(dt: 0.2)
        XCTAssertEqual(animator.rootMotion.x, 3.2, accuracy: 1e-5)
        var still = WPEParityPuppetAnimator(model: model(clips: [clip(id: 1, x: [0, 4])]), layers: [
            WPESceneAnimationLayer(id: 1, rate: 1, visible: true, blend: 1, animation: 1),
        ])
        still.advance(dt: 0.125)
        XCTAssertEqual(still.rootMotion, .zero)
    }

    func testShadowHeightsFollowParentOrderAndOffsets() {
        let heights = WPEParityPuppetAnimator.shadowHeights(parents: [nil, 0, 1], orders: [50, 52, 51], offsets: nil)
        XCTAssertEqual(heights, [0.5, 1.5, 0.5])
        let offset = WPEParityPuppetAnimator.shadowHeights(parents: [nil, 0], orders: [0, 1], offsets: [10, 20])
        XCTAssertEqual(offset[0], 0.1, accuracy: 1e-6)
        XCTAssertEqual(offset[1], 1.3, accuracy: 1e-6)
    }

    func testShadowHeightScaleClampsTheDepthAndUsesTheShorterSide() {
        let animator = WPEParityPuppetAnimator(model: model(), layers: [], shadowDepth: 1.5, size: SIMD2(100, -40))
        guard case let .float(scale)? = animator.values["g_PuppetShadowHeightScale"] else {
            return XCTFail("g_PuppetShadowHeightScale missing")
        }
        XCTAssertEqual(scale, 40)
    }
}
