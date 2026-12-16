import Foundation
@testable import LiveWallpaperProWPE
import simd
import XCTest

final class ParityScriptLookAtSmoothTests: XCTestCase {
    private final class MessageLog {
        var messages: [String] = []
    }

    private func scene(_ update: String, log: MessageLog) throws -> ParityScriptTestScene {
        let script = "export function update(value) { \(update) return value; }"
        return try ParityScriptTestScene([
            ["id": 1, "name": "L1", "image": "models/a.json", "size": "64 64", "alpha": ["value": 1, "script": script]],
        ]) { configuration in
            configuration.log = { _, message in log.messages.append(message) }
        }
    }

    private static func rotation(_ angles: SIMD3<Float>) -> simd_quatf {
        simd_quatf(WPEParityLayerTransform(id: "", origin: .zero, angles: angles).local)
    }

    private static func turn(from: SIMD3<Float>, to: SIMD3<Float>) -> Float {
        let dot = abs(simd_dot(rotation(from).vector, rotation(to).vector))
        return 2 * acos(min(dot, 1))
    }

    func testEachFrameTurnsBySpeedTimesFrametimeUntilFacingTheTarget() throws {
        let log = MessageLog()
        var scene = try scene("thisLayer.lookAtSmooth(new Vec3(10, 0, 0), 30);", log: log)
        let target = try XCTUnwrap(WPEParityLayerTransform.lookAtAngles(
            origin: .zero, target: SIMD3(10, 0, 0), up: SIMD3(0, 1, 0), camera: false, yawOnly: false
        ))
        try scene.engine.start(state: &scene.state)
        scene.engine.tick(dt: 0.5, state: &scene.state)
        let first = try XCTUnwrap(scene.state.object("1")?.angles)
        let step = Float(15) * .pi / 180
        XCTAssertEqual(Self.turn(from: .zero, to: first), step, accuracy: 0.0001)
        XCTAssertEqual(Self.turn(from: first, to: target), Self.turn(from: .zero, to: target) - step, accuracy: 0.0001)
        for _ in 0 ..< 12 {
            scene.engine.tick(dt: 0.5, state: &scene.state)
        }
        let last = try XCTUnwrap(scene.state.object("1")?.angles)
        XCTAssertEqual(last.x, target.x, accuracy: 0.00001)
        XCTAssertEqual(last.y, target.y, accuracy: 0.00001)
        XCTAssertEqual(last.z, target.z, accuracy: 0.00001)
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }

    func testDefaultSpeedReachesAYawTargetAndZeroSpeedStays() throws {
        let log = MessageLog()
        var scene = try scene("""
        if (thisLayer.origin.x === 0) thisLayer.lookAtYawSmooth(new Vec3(10, 5, 0));
        else thisLayer.lookAtSmooth(new Vec3(0, 0, 10), 0);
        thisLayer.origin = new Vec3(1, 0, 0);
        """, log: log)
        let target = try XCTUnwrap(WPEParityLayerTransform.lookAtAngles(
            origin: .zero, target: SIMD3(10, 5, 0), up: SIMD3(0, 1, 0), camera: false, yawOnly: true
        ))
        try scene.engine.start(state: &scene.state)
        scene.engine.tick(dt: 0.5, state: &scene.state)
        let reached = try XCTUnwrap(scene.state.object("1")?.angles)
        XCTAssertEqual(simd_distance(reached, target), 0, accuracy: 0.00001)
        scene.engine.tick(dt: 0.5, state: &scene.state)
        XCTAssertEqual(scene.state.object("1")?.angles, reached)
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }

    func testAnInvalidTurnSpeedThrows() throws {
        let log = MessageLog()
        var scene = try scene("""
        for (const speed of [-1, NaN, Infinity]) {
          try { thisLayer.lookAtSmooth(new Vec3(10, 0, 0), speed); } catch (e) { console.log(e.message); }
          try { thisLayer.lookAtYawSmooth(new Vec3(10, 0, 0), speed); } catch (e) { console.log(e.message); }
        }
        """, log: log)
        try scene.engine.start(state: &scene.state)
        scene.engine.tick(dt: 0.5, state: &scene.state)
        XCTAssertEqual(log.messages, Array(repeating: "Turn speed must be a finite non-negative number.", count: 6))
        XCTAssertEqual(scene.state.object("1")?.angles, .zero)
    }
}
