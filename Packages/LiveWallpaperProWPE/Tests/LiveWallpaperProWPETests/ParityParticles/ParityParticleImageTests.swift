import Foundation
@testable import LiveWallpaperProWPE
import simd
import XCTest

final class ParityParticleImageTests: XCTestCase {
    private static func translation(_ x: Float, _ y: Float = 0) -> simd_float4x4 {
        var matrix = matrix_identity_float4x4
        matrix.columns.3 = SIMD4(x, y, 0, 1)
        return matrix
    }

    private static func system(_ keys: String, count: Int = 1) -> WPEParityParticleSystem {
        WPEParityParticleSystem(json: ParityParticleTestSupport.json("""
        {"maxcount":8,"emitter":[{"name":"layerimage","rate":0,"instantaneous":\(count)\(keys)}],
         "initializer":[{"name":"lifetimerandom","min":10,"max":10}]}
        """), rng: WPEParityMT19937(seed: 3))
    }

    private static func image(_ points: [WPEParityParticleImagePoint], world: simd_float4x4 = translation(100))
        -> [Int: WPEParityParticleImage] {
        [0: WPEParityParticleImage(points: points, world: world)]
    }

    private static let redPoint = WPEParityParticleImagePoint(color: SIMD3(255, 0, 0), position: SIMD2(10, 20))

    func testLayerImageReadsItsNativeDefaults() throws {
        let entry = #"{"maxcount":1,"emitter":[{"name":"layerimage"}]}"#
        let flat = WPEParityParticleConfig(json: ParityParticleTestSupport.json(entry), is3D: false) { _ in nil }
        let emitter = try XCTUnwrap(flat.emitters.first)
        let image = try XCTUnwrap(emitter.image)
        XCTAssertEqual(image.flags, 0x10000)
        XCTAssertEqual([emitter.speedMin, emitter.speedMax], [0.1, 0.2])
        XCTAssertEqual(image.offsetMin, SIMD3(-5, -5, 0))
        XCTAssertEqual(image.offsetMax, SIMD3(5, 5, 0))
        XCTAssertEqual(flat.controlPointCount, 0)
        XCTAssertTrue(flat.diagnostics.isEmpty, "\(flat.diagnostics)")
        let deep = WPEParityParticleConfig(json: ParityParticleTestSupport.json(
            #"{"maxcount":1,"emitter":[{"name":"layerimage","flags":0}]}"#
        ), is3D: true) { _ in nil }
        XCTAssertEqual(deep.emitters.first?.image?.flags, 0)
        XCTAssertEqual(deep.emitters.first?.image?.offsetMax, .zero)
    }

    func testSampleSizeFitsTheLayerInto4KThenQuarters() {
        let cases: [(SIMD2<Int>, SIMD2<Int>, Float)] = [
            (SIMD2(2600, 1482), SIMD2(650, 370), 4),
            (SIMD2(5000, 2000), SIMD2(960, 384), Float(5000) / 960),
            (SIMD2(4000, 3000), SIMD2(720, 540), Float(4000) / 720),
            (SIMD2(5, 3), SIMD2(2, 2), 2.5),
        ]
        for (layer, size, scale) in cases {
            let sample = WPEParityParticleImage.sampleSize(layer: layer)
            XCTAssertEqual(sample.size, size, "\(layer)")
            XCTAssertEqual(sample.scale, scale, "\(layer)")
        }
    }

    func testPointsKeepTexelsAboveAlpha126ColumnByColumnAroundTheLayerCenter() {
        let alphas: [UInt8] = [127, 126, 255, 0, 200, 255]
        var rgba: [UInt8] = []
        for (index, alpha) in alphas.enumerated() {
            rgba += [UInt8(index), UInt8(index * 2), UInt8(index * 3), alpha]
        }
        let points = WPEParityParticleImage.points(rgba: rgba, size: SIMD2(3, 2), scale: 4, layer: SIMD2(12, 8))
        XCTAssertEqual(points, [
            WPEParityParticleImagePoint(color: SIMD3(0, 0, 0), position: SIMD2(-4, -2)),
            WPEParityParticleImagePoint(color: SIMD3(4, 8, 12), position: SIMD2(0, 2)),
            WPEParityParticleImagePoint(color: SIMD3(2, 4, 6), position: SIMD2(4, -2)),
            WPEParityParticleImagePoint(color: SIMD3(5, 10, 15), position: SIMD2(4, 2)),
        ])
    }

    func testBirthsSitOnThePointThroughTheLayerAndObjectMatricesWithItsColor() {
        var particles = Self.system("")
        particles.advance(dt: 0.01, frame: WPEParityParticleFrameContext(objectMatrix: Self.translation(40),
                                                                         images: Self.image([Self.redPoint])))
        XCTAssertEqual(particles.liveCount, 1)
        XCTAssertEqual(particles.position[0], SIMD3(70, -20, 0))
        XCTAssertEqual(particles.velocity[0], .zero)
        XCTAssertEqual(particles.initialColor[0], SIMD3(1, 0, 0))

        var plain = Self.system(#","flags":0"#)
        plain.advance(dt: 0.01, frame: WPEParityParticleFrameContext(images: Self.image([Self.redPoint])))
        XCTAssertEqual(plain.initialColor[0], SIMD3(repeating: 1))
    }

    func testNoPointTableEmitsNothing() {
        for images in [[:], Self.image([])] {
            var particles = Self.system("")
            particles.advance(dt: 0.01, frame: WPEParityParticleFrameContext(images: images))
            XCTAssertEqual(particles.liveCount, 0)
        }
    }

    func testRandomOffsetAppliesOnlyWithItsFlag() {
        let offset = #","offsetmin":"3 4 1","offsetmax":"3 4 1""#
        var shifted = Self.system(#","flags":524288"# + offset)
        shifted.advance(dt: 0.01, frame: WPEParityParticleFrameContext(images: Self.image([Self.redPoint])))
        XCTAssertEqual(shifted.position[0], SIMD3(113, -16, 1))
        var fixed = Self.system(#","flags":0"# + offset)
        fixed.advance(dt: 0.01, frame: WPEParityParticleFrameContext(images: Self.image([Self.redPoint])))
        XCTAssertEqual(fixed.position[0], SIMD3(110, -20, 0))
    }

    func testLayerMotionFlagTurnsTheLayerDisplacementIntoVelocity() {
        var particles = WPEParityParticleSystem(json: ParityParticleTestSupport.json("""
        {"maxcount":8,"emitter":[{"name":"layerimage","rate":10,"flags":262144,"speedmin":2,"speedmax":2}],
         "initializer":[{"name":"lifetimerandom","min":10,"max":10}]}
        """), rng: WPEParityMT19937(seed: 3))
        particles.advance(dt: 0.125, frame: WPEParityParticleFrameContext(images: Self.image([Self.redPoint],
                                                                                             world: Self.translation(0))))
        XCTAssertEqual(particles.liveCount, 1)
        XCTAssertEqual(particles.velocity[0], .zero)
        particles.advance(dt: 0.125, frame: WPEParityParticleFrameContext(images: Self.image([Self.redPoint],
                                                                                             world: Self.translation(5, 1))))
        XCTAssertEqual(particles.liveCount, 2)
        XCTAssertEqual(particles.velocity[1], SIMD3(80, 16, 0))
    }

    private static func follower() -> WPEParityParticleSystem {
        WPEParityParticleSystem(json: ParityParticleTestSupport.json("""
        {"maxcount":8,"emitter":[{"name":"layerimage","rate":10,"flags":262144,"speedmin":2,"speedmax":2}],
         "initializer":[{"name":"lifetimerandom","min":10,"max":10}]}
        """), rng: WPEParityMT19937(seed: 3))
    }

    func testLayerMotionFollowsTheSampleBoneFromItsPreviousPose() {
        let point = WPEParityParticleImagePoint(color: SIMD3(255, 0, 0), position: SIMD2(10, 20), bone: 0)
        var particles = Self.follower()
        for bone in [Self.translation(0), Self.translation(5, 1)] {
            let image = WPEParityParticleImage(points: [point], world: Self.translation(0), bones: [bone])
            particles.advance(dt: 0.125, frame: WPEParityParticleFrameContext(images: [0: image]))
        }
        XCTAssertEqual(particles.liveCount, 2)
        XCTAssertEqual(particles.velocity[1], SIMD3(80, 16, 0))
    }

    func testLayerMotionOnAHeldFrameLaunchesWithoutVelocity() {
        var particles = Self.follower()
        for world in [Self.translation(0), Self.translation(5, 1)] {
            particles.advance(dt: 0.125, frame: WPEParityParticleFrameContext(frametime: 0,
                                                                              images: Self.image([Self.redPoint], world: world)))
        }
        XCTAssertEqual(particles.liveCount, 2)
        XCTAssertEqual(particles.velocity[1], .zero)
    }

    func testUnassignedSamplesIgnoreBone255OfALargePalette() {
        var particles = Self.system("")
        let bones = (0 ..< 256).map { Self.translation(Float($0)) }
        let image = WPEParityParticleImage(points: [Self.redPoint], world: Self.translation(100), bones: bones)
        particles.advance(dt: 0.01, frame: WPEParityParticleFrameContext(images: [0: image]))
        XCTAssertEqual(particles.position[0], SIMD3(110, -20, 0))
    }

    func testExpiredResampleSuppressesBirthsUntilTheOwnerRefreshes() {
        var particles = WPEParityParticleSystem(json: ParityParticleTestSupport.json("""
        {"maxcount":64,"emitter":[{"name":"layerimage","rate":10,"flags":131072}],
         "initializer":[{"name":"lifetimerandom","min":10,"max":10}]}
        """), rng: WPEParityMT19937(seed: 3))
        let frame = WPEParityParticleFrameContext(images: Self.image([Self.redPoint]))
        particles.advance(dt: 0.375, frame: frame)
        particles.advance(dt: 0.375, frame: frame)
        XCTAssertEqual(particles.liveCount, 7)
        particles.advance(dt: 0.375, frame: frame)
        XCTAssertEqual(particles.staleImages, [0])
        XCTAssertEqual(particles.liveCount, 7)
        particles.staleImages.removeAll()
        particles.advance(dt: 0.375, frame: frame)
        XCTAssertGreaterThan(particles.liveCount, 7)
    }

    func testResampleFlagMarksTheImageStaleOncePerSecondOfEmittingFrames() {
        func emitter(rate: Int, flags: Int) -> WPEParityParticleSystem {
            WPEParityParticleSystem(json: ParityParticleTestSupport.json("""
            {"maxcount":64,"emitter":[{"name":"layerimage","rate":\(rate),"flags":\(flags)}],
             "initializer":[{"name":"lifetimerandom","min":10,"max":10}]}
            """), rng: WPEParityMT19937(seed: 3))
        }
        let frame = WPEParityParticleFrameContext(images: Self.image([Self.redPoint]))
        var particles = emitter(rate: 10, flags: 0x20000)
        var stale: [Set<Int>] = []
        for _ in 0 ..< 6 {
            particles.advance(dt: 0.375, frame: frame)
            stale.append(particles.staleImages)
            particles.staleImages.removeAll()
        }
        XCTAssertEqual(stale, [[], [], [0], [], [], [0]])
        var plain = emitter(rate: 10, flags: 0)
        var idle = emitter(rate: 0, flags: 0x20000)
        for _ in 0 ..< 6 {
            plain.advance(dt: 0.375, frame: frame)
            idle.advance(dt: 0.375, frame: frame)
        }
        XCTAssertEqual(plain.staleImages, [])
        XCTAssertEqual(idle.staleImages, [])
    }

    func testHiddenResetKeepsTheResampleTimer() {
        var particles = WPEParityParticleSystem(json: ParityParticleTestSupport.json("""
        {"maxcount":64,"emitter":[{"name":"layerimage","rate":10,"flags":131072}],
         "initializer":[{"name":"lifetimerandom","min":10,"max":10}]}
        """), rng: WPEParityMT19937(seed: 3))
        let frame = WPEParityParticleFrameContext(images: Self.image([Self.redPoint]))
        particles.advance(dt: 0.75, frame: frame)
        particles.reset()
        XCTAssertEqual(particles.liveCount, 0)
        particles.advance(dt: 0.375, frame: frame)
        XCTAssertEqual(particles.staleImages, [0])
    }

    func testPointIndexDrawsFromTheSceneGeneratorWithoutBias() {
        let points = (0 ..< 3).map { WPEParityParticleImagePoint(color: SIMD3(255, 255, 255), position: SIMD2(Int16($0), 0)) }
        var particles = Self.system("", count: 6)
        particles.advance(dt: 0.01, frame: WPEParityParticleFrameContext(images: Self.image(points, world: Self.translation(0))))
        let reference = WPEParityMT19937(seed: 3)
        var expected: [Float] = []
        for _ in 0 ..< 6 {
            expected.append(Float(reference.integer(0, 2)))
            _ = reference.unit()
            _ = reference.unit()
        }
        XCTAssertEqual((0 ..< 6).map { particles.position[$0].x }, expected)
    }

    func testBindingsReadEmitterImageDependencies() throws {
        let objects: [[String: Any]] = [
            ["id": 27, "image": "models/bg.json"],
            ["id": 105, "particle": "particles/snow.json", "dependencies": [
                ["id": 27, "index": 0, "mask": "masks/snow", "type": "emitterimage"],
                ["id": 27, "type": "emitterimage"],
                ["id": 28, "index": 1, "type": "collisionmodel"],
                ["id": 29, "index": 2, "type": "emitterimage"],
            ]],
        ]
        let document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: [
            "camera": ["center": "0 0 0"], "general": ["orthogonalprojection": ["width": 64, "height": 64]],
            "objects": objects,
        ]), userValues: [:])
        XCTAssertEqual(WPEParityParticleImageBinding.all(in: document), [
            WPEParityParticleImageBinding(objectID: "105", emitter: 0, layerID: "27", mask: "masks/snow"),
            WPEParityParticleImageBinding(objectID: "105", emitter: 2, layerID: "29", mask: nil),
        ])
    }
}
