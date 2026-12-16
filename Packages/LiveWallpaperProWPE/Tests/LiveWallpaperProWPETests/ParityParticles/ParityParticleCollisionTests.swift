@testable import LiveWallpaperProWPE
import simd
import XCTest

final class ParityParticleCollisionTests: XCTestCase {
    private typealias Support = ParityParticleTestSupport
    private typealias System = WPEParityParticleSystem

    private struct Outcome {
        var position: SIMD3<Float>
        var velocity: SIMD3<Float>
        var deletes = false
    }

    private func system(at origin: SIMD3<Float>, velocity: SIMD3<Float>, size: Float = 2, operators: String,
                        extra: String = "", resolveChild: @escaping (String) -> WPESceneJSONValue? = { _ in nil })
        -> System {
        System(json: Support.json("""
        {"maxcount":1,"emitter":[{"name":"sphererandom","rate":0,"instantaneous":1,"distancemax":0,
          "origin":"\(origin.x) \(origin.y) \(origin.z)"}],
         "initializer":[{"name":"lifetimerandom","min":100,"max":100},
           {"name":"sizerandom","min":\(size * 2),"max":\(size * 2)},
           {"name":"velocityrandom","min":"\(velocity.x) \(velocity.y) \(velocity.z)",
            "max":"\(velocity.x) \(velocity.y) \(velocity.z)"},
           {"name":"angularvelocityrandom","min":"2 4 6","max":"2 4 6"}],
         "operator":[\(operators)]\(extra)}
        """), rng: WPEParityMT19937(seed: 7), is3D: true, resolveChild: resolveChild)
    }

    private func assertOutcome(_ system: System, _ expected: Outcome, clearsSpin: Bool = false,
                               _ message: String, line: UInt = #line) {
        XCTAssertEqual(system.liveCount, 1, message, line: line)
        for axis in 0 ..< 3 {
            XCTAssertEqual(system.position[0][axis], expected.position[axis], accuracy: 1e-5,
                           "\(message) position \(axis)", line: line)
            XCTAssertEqual(system.velocity[0][axis], expected.velocity[axis], accuracy: 1e-5,
                           "\(message) velocity \(axis)", line: line)
            XCTAssertEqual(system.angularVelocity[0][axis], clearsSpin ? 0 : Float(2 * (axis + 1)),
                           "\(message) angular \(axis)", line: line)
        }
        XCTAssertEqual(system.age[0] == system.lifetime[0], expected.deletes, message, line: line)
        XCTAssertTrue(system.diagnostics.isEmpty, "\(message) \(system.diagnostics)", line: line)
    }

    func testSphereDispatchesEveryBehaviorInsideAndLeavesOutsideParticlesAlone() {
        let inside = SIMD3<Float>(1, 0, 0), velocity = SIMD3<Float>(-1, 2, 0)
        let cases: [(name: String, outcome: Outcome)] = [
            ("bounce", Outcome(position: SIMD3(2, 0, 0), velocity: SIMD3(0.5, 2, 0))),
            ("slide", Outcome(position: SIMD3(2, 0, 0), velocity: SIMD3(0, 2, 0))),
            ("stop", Outcome(position: SIMD3(2, 0, 0), velocity: .zero)),
            ("delete", Outcome(position: inside, velocity: velocity, deletes: true)),
        ]
        for sample in cases {
            for flags in [0, 2] {
                let sphere = #"{"name":"collisionsphere","origin":"0 0 0","radius":2,"bouncefactor":0.5,"#
                    + #""collisionbehavior":"\#(sample.name)","flags":\#(flags)}"#
                var hit = system(at: inside, velocity: velocity, operators: sphere)
                hit.advance(dt: 0.25)
                assertOutcome(hit, sample.outcome, clearsSpin: flags == 2, "\(sample.name) flags \(flags)")

                var miss = system(at: SIMD3(3, 0, 0), velocity: velocity, operators: sphere)
                miss.advance(dt: 0.25)
                assertOutcome(miss, Outcome(position: SIMD3(3, 0, 0), velocity: velocity),
                              "\(sample.name) flags \(flags) outside")
            }
        }
    }

    func testSpherePushesAParticleAtItsCenterBackAlongItsMotion() {
        let sphere = #"{"name":"collisionsphere","origin":"0 0 0","radius":2,"collisionbehavior":"bounce"}"#
        var centered = system(at: .zero, velocity: SIMD3(-1, 2, 0), operators: sphere)
        centered.advance(dt: 0.25)
        assertOutcome(centered, Outcome(position: SIMD3(1, -2, 0) * (2 / Float(5).squareRoot()),
                                        velocity: SIMD3(0.5, -1, 0)), "center")
    }

    func testSphereSizeVariantsMeasureFromTheParticleEdgeAndOnlyReflectApproach() {
        let cases: [(name: String, outcome: Outcome)] = [
            ("bounce", Outcome(position: SIMD3(3, 0, 0), velocity: SIMD3(0.5, 2, 0))),
            ("slide", Outcome(position: SIMD3(3, 0, 0), velocity: SIMD3(0, 2, 0))),
            ("stop", Outcome(position: SIMD3(3, 0, 0), velocity: .zero)),
            ("delete", Outcome(position: SIMD3(2.5, 0, 0), velocity: SIMD3(-1, 2, 0), deletes: true)),
        ]
        for sample in cases {
            let sphere = #"{"name":"collisionsphere","origin":"0 0 0","radius":2,"flags":4,"#
                + #""collisionbehavior":"\#(sample.name)"}"#
            var hit = system(at: SIMD3(2.5, 0, 0), velocity: SIMD3(-1, 2, 0), operators: sphere)
            hit.advance(dt: 0.25)
            assertOutcome(hit, sample.outcome, sample.name)

            var clear = system(at: SIMD3(3.5, 0, 0), velocity: SIMD3(-1, 2, 0), operators: sphere)
            clear.advance(dt: 0.25)
            assertOutcome(clear, Outcome(position: SIMD3(3.5, 0, 0), velocity: SIMD3(-1, 2, 0)), "\(sample.name) clear")
        }
        let bounce = #"{"name":"collisionsphere","origin":"0 0 0","radius":2,"flags":4}"#
        var receding = system(at: SIMD3(2.5, 0, 0), velocity: SIMD3(1, 2, 0), operators: bounce)
        receding.advance(dt: 0.25)
        assertOutcome(receding, Outcome(position: SIMD3(3, 0, 0), velocity: SIMD3(1, 2, 0)), "receding")

        var centered = system(at: .zero, velocity: SIMD3(0, -2, 0), operators: bounce)
        centered.advance(dt: 0.25)
        assertOutcome(centered, Outcome(position: SIMD3(0, 3, 0), velocity: SIMD3(0, 1, 0)), "centered")
    }

    func testSphereFollowsItsControlPointForNonBounceBehaviors() {
        let sphere = #"{"name":"collisionsphere","radius":2,"flags":1,"controlpoint":1,"collisionbehavior":"slide"}"#
        var hit = system(at: SIMD3(4, 0, 0), velocity: SIMD3(-1, 2, 0), operators: sphere,
                         extra: #", "controlpoint": [{"id": 1, "offset": "5 0 0"}]"#)
        hit.advance(dt: 0.25)
        assertOutcome(hit, Outcome(position: SIMD3(3, 0, 0), velocity: SIMD3(0, 2, 0)), "control point")
    }

    func testSphereDeleteRaisesTheDeathEventOnTheNextExpiryPass() throws {
        let child = Support.json("""
        {"maxcount":1,"emitter":[{"name":"sphererandom","rate":0,"instantaneous":1,"distancemax":0}],
         "initializer":[{"name":"lifetimerandom","min":100,"max":100},
           {"name":"inheritinitialvaluefromevent","input":"setvelocity"}]}
        """)
        var parent = system(
            at: SIMD3(1, 0, 0), velocity: SIMD3(-1, 2, 0),
            operators: #"{"name":"collisionsphere","origin":"0 0 0","radius":2,"collisionbehavior":"delete"}"#,
            extra: #", "children":[{"name":"child.json","type":"eventdeath"}]"#, resolveChild: { _ in child }
        )
        parent.advance(dt: 0.25)
        XCTAssertEqual(parent.liveCount, 1)
        XCTAssertTrue(try XCTUnwrap(parent.eventChildren.first).isEmpty)
        parent.advance(dt: 0.125)
        XCTAssertEqual(parent.liveCount, 0)
        let spawned = try XCTUnwrap(parent.eventChildren.first?.first)
        XCTAssertEqual(spawned.liveCount, 1)
        XCTAssertEqual(spawned.velocity[0], SIMD3(-1, 2, 0))
    }

    private func bounds(at origin: SIMD3<Float>, velocity: SIMD3<Float>, behavior: String = "bounce",
                        flags: Int = 0, size: Float = 2,
                        objectMatrix: simd_float4x4 = matrix_identity_float4x4) -> System {
        var frame = WPEParityParticleFrameContext(objectMatrix: objectMatrix)
        frame.sceneSize = SIMD2(100, 50)
        var particles = system(
            at: origin, velocity: velocity, size: size,
            operators: #"{"name":"collisionbounds","bouncefactor":0.5,"collisionbehavior":"\#(behavior)","#
                + #""flags":\#(flags)}"#
        )
        particles.advance(dt: 0.25, frame: frame)
        return particles
    }

    func testBoundsBounceBackFromOutsideEachSceneEdgeAndIgnoreTheInsideOfIt() {
        let cases: [(origin: SIMD3<Float>, velocity: SIMD3<Float>, position: SIMD3<Float>, reflected: SIMD3<Float>)] = [
            (SIMD3(-1, 10, 0), SIMD3(-2, 1, 0), SIMD3(0, 10, 0), SIMD3(1, 1, 0)),
            (SIMD3(10, -1, 0), SIMD3(1, -2, 0), SIMD3(10, 0, 0), SIMD3(1, 1, 0)),
            (SIMD3(101, 10, 0), SIMD3(2, 1, 0), SIMD3(100, 10, 0), SIMD3(-1, 1, 0)),
            (SIMD3(10, 51, 0), SIMD3(1, 2, 0), SIMD3(10, 50, 0), SIMD3(1, -1, 0)),
        ]
        for sample in cases {
            assertOutcome(bounds(at: sample.origin, velocity: sample.velocity),
                          Outcome(position: sample.position, velocity: sample.reflected), "outside \(sample.origin)")
            let inside = sample.position + (sample.position - sample.origin)
            assertOutcome(bounds(at: inside, velocity: sample.velocity),
                          Outcome(position: inside, velocity: sample.velocity), "inside \(inside)")
        }
    }

    func testBoundsSlideStopAndDeleteUseTheSameEdge() {
        let cases: [(name: String, outcome: Outcome)] = [
            ("slide", Outcome(position: SIMD3(100, 10, 0), velocity: SIMD3(0, 1, 0))),
            ("stop", Outcome(position: SIMD3(100, 10, 0), velocity: .zero)),
            ("delete", Outcome(position: SIMD3(101, 10, 0), velocity: SIMD3(2, 1, 0), deletes: true)),
        ]
        for sample in cases {
            assertOutcome(bounds(at: SIMD3(101, 10, 0), velocity: SIMD3(2, 1, 0), behavior: sample.name),
                          sample.outcome, sample.name)
        }
    }

    func testBoundsConvertTheSceneRectangleIntoTheObjectSpace() {
        let object = System.translation(SIMD3(10, 0, 0))
        assertOutcome(bounds(at: SIMD3(-11, 5, 0), velocity: SIMD3(-2, 1, 0), objectMatrix: object),
                      Outcome(position: SIMD3(-10, 5, 0), velocity: SIMD3(1, 1, 0)), "left")
        assertOutcome(bounds(at: SIMD3(95, 5, 0), velocity: SIMD3(2, 1, 0), objectMatrix: object),
                      Outcome(position: SIMD3(90, 5, 0), velocity: SIMD3(-1, 1, 0)), "right")
        assertOutcome(bounds(at: SIMD3(-1, 5, 0), velocity: SIMD3(-2, 1, 0), objectMatrix: object),
                      Outcome(position: SIMD3(-1, 5, 0), velocity: SIMD3(-2, 1, 0)), "inside")
    }

    func testBoundsSizeVariantsClampEachAxisByTheParticleRadius() {
        assertOutcome(bounds(at: SIMD3(0.5, 10, 0), velocity: SIMD3(-2, 1, 0), flags: 4),
                      Outcome(position: SIMD3(1, 10, 0), velocity: SIMD3(1, 1, 0)), "approaching")
        assertOutcome(bounds(at: SIMD3(0.5, 10, 0), velocity: SIMD3(2, 1, 0), flags: 4),
                      Outcome(position: SIMD3(1, 10, 0), velocity: SIMD3(2, 1, 0)), "receding")
        assertOutcome(bounds(at: SIMD3(99.5, 10, 0), velocity: SIMD3(2, 1, 0), behavior: "slide", flags: 4),
                      Outcome(position: SIMD3(99, 10, 0), velocity: SIMD3(0, 1, 0)), "slide")
        assertOutcome(bounds(at: SIMD3(10, 49.5, 0), velocity: SIMD3(2, 1, 0), behavior: "stop", flags: 4),
                      Outcome(position: SIMD3(10, 49, 0), velocity: .zero), "stop")
        assertOutcome(bounds(at: SIMD3(10, 49.5, 0), velocity: SIMD3(2, 1, 0), behavior: "delete", flags: 4),
                      Outcome(position: SIMD3(10, 49.5, 0), velocity: SIMD3(2, 1, 0), deletes: true), "delete")
        assertOutcome(bounds(at: SIMD3(10, 10, 3), velocity: SIMD3(2, 1, 4), flags: 4, size: 200),
                      Outcome(position: SIMD3(50, 25, 3), velocity: SIMD3(0, 0, 4)), "wider than the scene")
        assertOutcome(bounds(at: SIMD3(10, 10, 0), velocity: SIMD3(2, 1, 0), flags: 4),
                      Outcome(position: SIMD3(10, 10, 0), velocity: SIMD3(2, 1, 0)), "inside")
    }

    private func quad(from origin: SIMD3<Float>, _ fields: String, behavior: String = "bounce", flags: Int = 0,
                      extra: String = "") -> System {
        var particles = system(
            at: origin, velocity: SIMD3(0, -8, 0),
            operators: #"{"name":"movement"},{"name":"collisionquad","bouncefactor":0.5,"#
                + #""collisionbehavior":"\#(behavior)","flags":\#(flags),\#(fields)}"#,
            extra: extra
        )
        particles.advance(dt: 0.25)
        return particles
    }

    func testQuadCatchesOnlyCrossingsInsideItsTransformedEdges() {
        let axisAligned = #""origin":"0 0 0","plane":"0 1 0","forward":"0 0 1","size":"2 4""#
        let turned = #""origin":"0 0 0","plane":"0 1 0","forward":"1 0 1","size":"2 4""#
        let cases: [(fields: String, x: Float, z: Float, hits: Bool)] = [
            (axisAligned, 0.9, 0, true), (axisAligned, 1.1, 0, false),
            (axisAligned, 0, 1.9, true), (axisAligned, 0, 2.1, false),
            (turned, 1.2, 1.2, true), (turned, 0.9, -0.9, false),
            (turned, 1.5, 1.5, false), (turned, 0.6, -0.6, true),
        ]
        for sample in cases {
            let crossed = quad(from: SIMD3(sample.x, 1, sample.z), sample.fields)
            let expected = sample.hits
                ? Outcome(position: SIMD3(sample.x, 0.05, sample.z), velocity: SIMD3(0, 4, 0))
                : Outcome(position: SIMD3(sample.x, -1, sample.z), velocity: SIMD3(0, -8, 0))
            assertOutcome(crossed, expected, "\(sample.x) \(sample.z)")
        }
        let below = quad(from: SIMD3(0, -0.5, 0), axisAligned)
        assertOutcome(below, Outcome(position: SIMD3(0, -2.5, 0), velocity: SIMD3(0, -8, 0)), "already below")
    }

    func testSizedQuadSweepsTheParticleSphereThroughItsFaceEdgesAndCorners() {
        let fields = #""origin":"0 0 0","plane":"0 1 0","forward":"0 0 1","size":"2 4""#
        func swept(from origin: SIMD3<Float>, velocity: SIMD3<Float>, behavior: String = "bounce",
                   flags: Int = 4) -> System {
            var particles = system(
                at: origin, velocity: velocity, size: 0.5,
                operators: #"{"name":"movement"},{"name":"collisionquad","bouncefactor":0.5,"#
                    + #""collisionbehavior":"\#(behavior)","flags":\#(flags),\#(fields)}"#
            )
            particles.advance(dt: 0.25)
            return particles
        }
        let fast = SIMD3<Float>(16, -40, 0), start = SIMD3<Float>(-1.5, 5, 0)
        let cases: [(name: String, outcome: Outcome)] = [
            ("bounce", Outcome(position: SIMD3(2.5, 0.25, 0), velocity: SIMD3(16, 20, 0))),
            ("slide", Outcome(position: SIMD3(2.5, 0.25, 0), velocity: SIMD3(16, 0, 0))),
            ("stop", Outcome(position: SIMD3(0.4, 0.25, 0), velocity: .zero)),
            ("delete", Outcome(position: SIMD3(0.4, 0.25, 0), velocity: fast, deletes: true)),
        ]
        for sample in cases {
            for flags in [4, 6] {
                assertOutcome(swept(from: start, velocity: fast, behavior: sample.name, flags: flags), sample.outcome,
                              clearsSpin: flags == 6, "\(sample.name) flags \(flags)")
            }
        }
        assertOutcome(swept(from: SIMD3(1.2, 5, 0), velocity: SIMD3(0, -40, 0), behavior: "stop"),
                      Outcome(position: SIMD3(1.2, 0.15, 0), velocity: .zero), "edge")
        assertOutcome(swept(from: SIMD3(1.12, 5, 2.09), velocity: SIMD3(0, -40, 0), behavior: "stop"),
                      Outcome(position: SIMD3(1.12, 0.2, 2.09), velocity: .zero), "corner")
        assertOutcome(swept(from: SIMD3(1.3, 5, 0), velocity: SIMD3(0, -40, 0)),
                      Outcome(position: SIMD3(1.3, -5, 0), velocity: SIMD3(0, -40, 0)), "outside the edge")
        assertOutcome(swept(from: SIMD3(0, -0.5, 0), velocity: SIMD3(0, -40, 0)),
                      Outcome(position: SIMD3(0, -10.5, 0), velocity: SIMD3(0, -40, 0)), "starts behind")
    }

    func testSweptPolygonEdgeAndCornerContactsStayFiniteWithZeroSeparation() throws {
        let corners: [SIMD3<Float>] = [SIMD3(0, 0, 0), SIMD3(16, 0, 0), SIMD3(16, 16, 0), SIMD3(0, 16, 0)]
        let start = SIMD3<Float>(-16, -16, 0), motion = SIMD3<Float>(64, 64, 0)
        XCTAssertNil(System.sweptPolygonContact(start: start, motion: motion, radius: 0, corners: corners),
                     "a zero radius would sweep edges and corners")
        let contact = try XCTUnwrap(System.sweptPolygonContact(start: start, motion: motion, radius: 1e-6,
                                                               corners: corners))
        XCTAssertEqual(contact.time, 0.25)
        XCTAssertEqual(contact.normal, .zero, "a rounded-away separation would normalize to NaN")
    }

    func testQuadResponsesAndControlPointPlacement() {
        let fields = #""origin":"0 0 0","plane":"0 1 0","forward":"0 0 1","size":"2 4""#
        let cases: [(name: String, outcome: Outcome)] = [
            ("slide", Outcome(position: SIMD3(0.5, 0.05, 0), velocity: .zero)),
            ("stop", Outcome(position: SIMD3(0.5, 0.05, 0), velocity: .zero)),
            ("delete", Outcome(position: SIMD3(0.5, -1, 0), velocity: SIMD3(0, -8, 0), deletes: true)),
        ]
        for sample in cases {
            for flags in [0, 2] {
                assertOutcome(quad(from: SIMD3(0.5, 1, 0), fields, behavior: sample.name, flags: flags),
                              sample.outcome, clearsSpin: flags == 2, "\(sample.name) flags \(flags)")
            }
        }
        let anchored = #""plane":"0 1 0","forward":"0 0 1","size":"2 4","controlpoint":1"#
        let cp = #", "controlpoint": [{"id": 1, "offset": "5 0 0"}]"#
        assertOutcome(quad(from: SIMD3(5.5, 1, 0), anchored, flags: 1, extra: cp),
                      Outcome(position: SIMD3(5.5, 0.05, 0), velocity: SIMD3(0, 4, 0)), "anchored hit")
        assertOutcome(quad(from: SIMD3(0.5, 1, 0), anchored, flags: 1, extra: cp),
                      Outcome(position: SIMD3(0.5, -1, 0), velocity: SIMD3(0, -8, 0)), "anchored miss")
    }
}
