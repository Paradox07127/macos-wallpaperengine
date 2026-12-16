import Foundation
@testable import LiveWallpaperProWPE
import simd
import XCTest

extension ParityParticlePathTests {
    private static func previewScene(_ name: String) throws
        -> (scene: WPEParityParticleScene, frame: WPEParityParticleFrameContext, path: WPEParityPath, id: String) {
        let assetsRoot = try CorpusFixtures.url("WPE_ASSETS_DIR")
        let directory = assetsRoot.appendingPathComponent("scenes/particleelementpreviews/\(name)")
        let document = try WPESceneDocumentParser.parse(
            data: Data(contentsOf: directory.appendingPathComponent("scene.json")), userValues: [:]
        )
        let particle = try XCTUnwrap(document.particleObjects.first)
        let pathObject = try XCTUnwrap(document.pathObjects.first)
        var placement = matrix_identity_float4x4
        placement.columns.3 = SIMD4(128, 128, 0, 1)
        let frame = WPEParityParticleFrameContext(
            objectMatrix: placement,
            paths: [pathObject.id: WPEParityParticlePath(path: pathObject.path, world: placement)]
        )
        let assets = WPEParityProgramAssets(sceneDirectory: directory, assetRoots: [assetsRoot])
        var flags = WPEEngineComboFlags()
        flags.orthographicProjection = true
        let scene = WPEParityParticleScene(document: document, assets: assets, engineFlags: flags, seed: 9,
                                           frames: [particle.id: frame])
        return (scene, frame, pathObject.path, particle.id)
    }

    private static func distances(_ system: WPEParityParticleSystem, to path: WPEParityPath) -> [Float] {
        ParityParticleTestSupport.liveSlots(system).map { slot in
            let t = path.closestPoint(to: system.position[slot]) ?? 0
            return simd_distance(path.sample(at: t, wrap: false).position, system.position[slot])
        }
    }

    func testLayerPathPreviewEmitsOntoItsPath() throws {
        var (scene, frame, path, id) = try Self.previewScene("layerpath")
        let config = try XCTUnwrap(ParityParticleSceneTests.root(scene, id)?.config)
        XCTAssertNotNil(config.emitters.first?.path)
        for _ in 0 ..< 30 {
            scene.advance(objectID: id, dt: 1.0 / 30, frame: frame)
        }
        let system = try XCTUnwrap(ParityParticleSceneTests.root(scene, id))
        XCTAssertGreaterThan(system.liveCount, 20)
        XCTAssertLessThan(Self.distances(system, to: path).max() ?? .infinity, 0.5)
    }

    func testMovementPathPreviewTravelsAlongItsPath() throws {
        var (scene, frame, path, id) = try Self.previewScene("movementpath")
        let config = try XCTUnwrap(ParityParticleSceneTests.root(scene, id)?.config)
        guard case let .movementPath(field)? = config.operators.first?.kind else {
            return XCTFail("\(config.operators)")
        }
        XCTAssertEqual([field.travelMode, field.endBehavior, field.mode], [2, 2, 0])
        XCTAssertEqual(field.laps, 3)
        for _ in 0 ..< 60 {
            scene.advance(objectID: id, dt: 1.0 / 30, frame: frame)
        }
        let system = try XCTUnwrap(ParityParticleSceneTests.root(scene, id))
        XCTAssertGreaterThan(system.liveCount, 0)
        XCTAssertLessThan(Self.distances(system, to: path).max() ?? .infinity, 0.5)
        let start = path.sample(at: 0, wrap: false).position
        XCTAssertTrue(ParityParticleTestSupport.liveSlots(system).contains {
            simd_distance(system.position[$0], start) > 10
        })
    }

    func testForcePathPreviewDrawsParticlesTowardItsPath() throws {
        var (scene, frame, path, id) = try Self.previewScene("forcepath")
        let config = try XCTUnwrap(ParityParticleSceneTests.root(scene, id)?.config)
        guard case let .forcePath(field)? = config.operators.last?.kind else {
            return XCTFail("\(config.operators)")
        }
        XCTAssertEqual([field.strength, field.attraction, field.damping, field.radius], [10, 10, 2, 0])
        for _ in 0 ..< 10 {
            scene.advance(objectID: id, dt: 1.0 / 30, frame: frame)
        }
        let early = try Self.distances(XCTUnwrap(ParityParticleSceneTests.root(scene, id)), to: path)
        for _ in 0 ..< 50 {
            scene.advance(objectID: id, dt: 1.0 / 30, frame: frame)
        }
        let late = try Self.distances(XCTUnwrap(ParityParticleSceneTests.root(scene, id)), to: path)
        XCTAssertFalse(early.isEmpty)
        XCTAssertLessThan(late.reduce(0, +) / Float(late.count), early.reduce(0, +) / Float(early.count))
    }
}
