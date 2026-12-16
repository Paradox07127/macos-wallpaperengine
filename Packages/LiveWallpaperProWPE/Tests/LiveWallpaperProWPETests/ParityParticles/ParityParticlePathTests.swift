import Foundation
@testable import LiveWallpaperProWPE
import simd
import XCTest

final class ParityParticlePathTests: XCTestCase {
    private static let line = WPEParityPath(
        points: [.init(id: 1, mode: .sharp, position: .zero), .init(id: 2, mode: .sharp, position: SIMD3(100, 0, 0))],
        closed: false, quality: 1
    )

    private static func frame(objectMatrix: simd_float4x4 = matrix_identity_float4x4,
                              path: WPEParityPath? = line) -> WPEParityParticleFrameContext {
        var frame = WPEParityParticleFrameContext(objectMatrix: objectMatrix)
        frame.path = path.map { WPEParityParticlePath(path: $0, world: matrix_identity_float4x4) }
        return frame
    }

    private static func system(origin: String = "0 0 0", count: Int = 1, velocity: String = "0 0 0",
                               emitter: String? = nil, operators: String) -> WPEParityParticleSystem {
        let emitterJSON = emitter ?? """
        {"name":"boxrandom","rate":0,"instantaneous":\(count),"distancemax":0,"origin":"\(origin)"}
        """
        return WPEParityParticleSystem(json: ParityParticleTestSupport.json("""
        {"maxcount":\(max(count, 8)),"emitter":[\(emitterJSON)],
         "initializer":[{"name":"lifetimerandom","min":10,"max":10},
           {"name":"velocityrandom","min":"\(velocity)","max":"\(velocity)"}],
         "operator":[\(operators)]}
        """), rng: WPEParityMT19937(seed: 3))
    }

    private static func movementPath(_ keys: String) -> String {
        #"{"name":"movementpath","speedmin":1000,"speedmax":1000,"travelmode":1"# + keys + "}"
    }

    private func assertClose(_ value: SIMD3<Float>, _ expected: SIMD3<Float>, accuracy: Float = 1e-3,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThan(simd_distance(value, expected), accuracy, "\(value) vs \(expected)", file: file, line: line)
    }

    func testMovementPathDefaultsFollowTheParser() {
        let field = WPEParityParticleMovementPath(WPEParityParticleEntry(ParityParticleTestSupport.json(
            #"{"name":"movementpath","start":-2,"end":7,"travelmode":9,"mode":-1,"endbehavior":12,"drag":3}"#
        )))
        XCTAssertEqual(field.start, 0)
        XCTAssertEqual(field.end, 1)
        XCTAssertEqual(field.speedMin, 100)
        XCTAssertEqual(field.speedRange, 0)
        XCTAssertEqual(field.laps, 1)
        XCTAssertEqual(field.travelMode, 2)
        XCTAssertEqual(field.mode, 0)
        XCTAssertEqual(field.endBehavior, 5)
        XCTAssertEqual(field.drag, 0.999_999_9)
        let force = WPEParityParticleForcePath(WPEParityParticleEntry(ParityParticleTestSupport.json(
            #"{"name":"forcepath","damping":-1}"#
        )))
        XCTAssertEqual([force.strength, force.attraction, force.damping, force.radius, force.start, force.end],
                       [10, 10, 0, 0, 0, 1])
        let layer = WPEParityParticleLayerPath(ParityParticleTestSupport.json(
            #"{"name":"layerpath","exponent":0,"direction":"0 0 0","sequential":true,"limitbehavior":"mirror"}"#
        ))
        XCTAssertEqual(layer.exponent, 1e-4)
        XCTAssertEqual(layer.sequenceCount, 32)
        XCTAssertEqual(layer.direction, SIMD3(1, 0, 0))
        XCTAssertTrue(layer.sequential && layer.mirror)
    }

    func testStopEndBehaviorClampsAndHoldsAtTheEnd() {
        var particles = Self.system(operators: Self.movementPath(#","endbehavior":1"#))
        particles.advance(dt: 0.05, frame: Self.frame())
        assertClose(particles.position[0], SIMD3(50, 0, 0))
        assertClose(particles.velocity[0], SIMD3(1000, 0, 0), accuracy: 0.1)
        particles.advance(dt: 0.1, frame: Self.frame())
        assertClose(particles.position[0], SIMD3(100, 0, 0))
        particles.advance(dt: 0.1, frame: Self.frame())
        assertClose(particles.position[0], SIMD3(100, 0, 0))
        XCTAssertEqual(particles.velocity[0], .zero)
    }

    func testOpenPathDefaultEndBehaviorStops() {
        var particles = Self.system(operators: Self.movementPath(""))
        particles.advance(dt: 0.2, frame: Self.frame())
        particles.advance(dt: 0.1, frame: Self.frame())
        assertClose(particles.position[0], SIMD3(100, 0, 0))
        XCTAssertEqual(particles.velocity[0], .zero)
    }

    func testWrapEndBehaviorRestartsWithTheTangentVelocity() {
        var particles = Self.system(operators: Self.movementPath(#","endbehavior":2"#))
        particles.advance(dt: 0.05, frame: Self.frame())
        particles.advance(dt: 0.07, frame: Self.frame())
        assertClose(particles.position[0], SIMD3(20, 0, 0), accuracy: 0.01)
        assertClose(particles.velocity[0], SIMD3(1000, 0, 0), accuracy: 0.1)
    }

    func testPingPongEndBehaviorReflectsAndReversesSpeed() {
        var particles = Self.system(operators: Self.movementPath(#","endbehavior":3"#))
        particles.advance(dt: 0.05, frame: Self.frame())
        particles.advance(dt: 0.07, frame: Self.frame())
        assertClose(particles.position[0], SIMD3(80, 0, 0), accuracy: 0.01)
        particles.advance(dt: 0.05, frame: Self.frame())
        assertClose(particles.position[0], SIMD3(30, 0, 0), accuracy: 0.01)
    }

    func testKillEndBehaviorEndsTheParticleOnTheNextUpdate() {
        var particles = Self.system(operators: Self.movementPath(#","endbehavior":4"#))
        particles.advance(dt: 0.2, frame: Self.frame())
        XCTAssertEqual(particles.liveCount, 1)
        XCTAssertEqual(particles.age[0], particles.lifetime[0])
        particles.advance(dt: 0.01, frame: Self.frame())
        XCTAssertEqual(particles.liveCount, 0)
    }

    func testReleaseEndBehaviorLetsTheParticleMoveFreely() {
        var particles = Self.system(operators: Self.movementPath(#","endbehavior":5"#))
        particles.advance(dt: 0.2, frame: Self.frame())
        assertClose(particles.position[0], SIMD3(100, 0, 0))
        assertClose(particles.velocity[0], SIMD3(1000, 0, 0), accuracy: 0.1)
        particles.advance(dt: 0.1, frame: Self.frame())
        assertClose(particles.position[0], SIMD3(200, 0, 0), accuracy: 0.01)
    }

    func testTravelModesScaleTheSpeed() {
        var lengths = Self.system(operators: #"{"name":"movementpath","speedmin":50,"speedmax":50}"#)
        lengths.advance(dt: 0.2, frame: Self.frame())
        assertClose(lengths.position[0], SIMD3(10, 0, 0))
        var lifetime = Self.system(operators: #"{"name":"movementpath","travelmode":2}"#)
        lifetime.advance(dt: 1, frame: Self.frame())
        assertClose(lifetime.position[0], SIMD3(10, 0, 0))
        var reversed = Self.system(origin: "100 0 0", operators: Self.movementPath(#","start":1,"end":0"#))
        reversed.advance(dt: 0.05, frame: Self.frame())
        assertClose(reversed.position[0], SIMD3(50, 0, 0))
    }

    func testMissingPathHoldsModeZeroParticlesStill() {
        var particles = Self.system(velocity: "5 0 0", operators: Self.movementPath(""))
        particles.advance(dt: 0.1, frame: Self.frame(path: nil))
        XCTAssertEqual(particles.velocity[0], .zero)
        XCTAssertEqual(particles.position[0], .zero)
    }

    func testFirstModeOneMovementPathAddsVelocitySaveAndRestore() {
        let operators = Self.movementPath(#","mode":1"#)
        var particles = Self.system(velocity: "0 5 0", operators: operators)
        guard case .restorePathVelocity(1) = particles.config.operators.first?.kind,
              case .addPathVelocity(1) = particles.config.operators.last?.kind else {
            return XCTFail("\(particles.config.operators)")
        }
        particles.advance(dt: 0.05, frame: Self.frame())
        assertClose(particles.position[0], SIMD3(50, 0.25, 0))
        assertClose(particles.velocity[0], SIMD3(1000, 5, 0), accuracy: 0.1)
        particles.advance(dt: 0.05, frame: Self.frame())
        assertClose(particles.position[0], SIMD3(100, 0.5, 0))
        assertClose(particles.velocity[0], SIMD3(1000, 5, 0), accuracy: 0.1)
        let later = Self.system(operators: #"{"name":"alphafade"},"# + operators)
        XCTAssertEqual(later.config.operators.count, 2)
        let modeZero = Self.system(operators: Self.movementPath(""))
        XCTAssertEqual(modeZero.config.operators.count, 1)
    }

    func testMovementPathUpdatesMutateTheirSlotBuffersInPlace() throws {
        var particles = Self.system(velocity: "0 5 0", operators: """
        {"name":"movementpath","speedmin":100,"speedmax":100,"travelmode":1,"mode":1}
        """)
        particles.advance(dt: 0.01, frame: Self.frame())
        func buffers() throws -> [UnsafeRawPointer?] {
            let state = try XCTUnwrap(particles.movementPathStates[1])
            return [
                state.t.withUnsafeBufferPointer { UnsafeRawPointer($0.baseAddress) },
                state.speed.withUnsafeBufferPointer { UnsafeRawPointer($0.baseAddress) },
                state.lastPath.withUnsafeBufferPointer { UnsafeRawPointer($0.baseAddress) },
                state.flags.withUnsafeBufferPointer { UnsafeRawPointer($0.baseAddress) },
                state.saved.withUnsafeBufferPointer { UnsafeRawPointer($0.baseAddress) },
            ]
        }
        let before = try buffers()
        let flagsBefore = try XCTUnwrap(particles.movementPathStates[1]).flags[0]
        particles.advance(dt: 0.01, frame: Self.frame())
        XCTAssertEqual(flagsBefore & 5, 5)
        XCTAssertEqual(try buffers(), before)
        assertClose(particles.position[0], SIMD3(2, 0.1, 0))
    }

    func testForcePathPullsTowardAndAlongThePath() {
        func velocity(_ keys: String) -> SIMD3<Float> {
            var particles = Self.system(origin: "50 10 0",
                                        operators: #"{"name":"forcepath","damping":2"# + keys + "}")
            particles.advance(dt: 0.1, frame: Self.frame())
            return particles.velocity[0]
        }
        assertClose(velocity(""), SIMD3(1, -10, 0))
        assertClose(velocity(#","radius":20"#), SIMD3(0.5, -5, 0))
        XCTAssertEqual(velocity(#","radius":5"#), .zero)
        assertClose(velocity(#","start":1,"end":0"#), SIMD3(-1, -10, 0))
    }

    func testSequentialLayerPathEmitsAcrossThePath() {
        func positions(_ keys: String, count: Int) -> [Float] {
            var particles = Self.system(count: count, emitter: """
            {"name":"layerpath","rate":0,"instantaneous":\(count),"speedmin":10,"speedmax":10,
             "direction":"0 1 0","sequential":true,"sequencecount":3\(keys)}
            """, operators: "")
            particles.advance(dt: 0.01, frame: Self.frame())
            for slot in 0 ..< count {
                assertClose(particles.velocity[slot], SIMD3(0, 10, 0))
            }
            return (0 ..< count).map { (particles.position[$0].x * 1000).rounded() / 1000 }
        }
        XCTAssertEqual(positions("", count: 4), [0, 50, 100, 0])
        XCTAssertEqual(positions(#","limitbehavior":"mirror""#, count: 5), [0, 50, 100, 50, 0])
    }

    func testLayerPathEmitsInTheSystemSpaceAndNeedsAPath() {
        let emitter = #"{"name":"layerpath","rate":0,"instantaneous":2,"end":0}"#
        var local = Self.system(count: 2, emitter: emitter, operators: "")
        var moved = matrix_identity_float4x4
        moved.columns.3 = SIMD4(10, 0, 0, 1)
        local.advance(dt: 0.01, frame: Self.frame(objectMatrix: moved))
        XCTAssertEqual(local.liveCount, 2)
        assertClose(local.position[0], SIMD3(-10, 0, 0))
        var missing = Self.system(count: 2, emitter: emitter, operators: "")
        missing.advance(dt: 0.01, frame: Self.frame(path: nil))
        XCTAssertEqual(missing.liveCount, 0)
    }

    func testLayerPathParticlesStartTheirMovementPathAtTheEmissionPoint() {
        var particles = Self.system(count: 3, emitter: """
        {"name":"layerpath","rate":0,"instantaneous":3,"sequential":true,"sequencecount":3}
        """, operators: Self.movementPath(#","endbehavior":1"#))
        particles.advance(dt: 0.01, frame: Self.frame())
        assertClose(particles.position[1], SIMD3(60, 0, 0))
        assertClose(particles.position[2], SIMD3(100, 0, 0))
    }
}
