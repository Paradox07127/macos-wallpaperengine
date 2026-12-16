import Foundation
@testable import LiveWallpaperProWPE
import simd
import XCTest

final class ParityParticleNestedTests: XCTestCase {
    /// Original collisionbox case 0x17 is a no-op. Treating it as an unknown component incorrectly drops a
    /// follow child's complete simulation and draw stream, even though its native collision record does nothing.
    func testNativeCollisionBoxNoOpAdmitsTheActualFollowChild() throws {
        let parent = ParityParticleTestSupport.json(#"{"maxcount":1,"emitter":[{"name":"boxrandom","rate":0,"instantaneous":1,"distancemin":"1 1 1","distancemax":"1 1 1"}],"initializer":[{"name":"lifetimerandom","min":10,"max":10}],"renderer":[],"children":[{"name":"child","type":"eventfollow"}]}"#)
        func system(box: Bool) -> WPEParityParticleSystem {
            let child = ParityParticleTestSupport.json("""
            {"maxcount":1,"emitter":[{"name":"boxrandom","rate":0,"instantaneous":1,
              "distancemin":"1 1 1","distancemax":"1 1 1"}],
             "initializer":[{"name":"lifetimerandom","min":10,"max":10}],
             "operator":[\(box ? "{\"name\":\"collisionbox\",\"collisionbehavior\":\"delete\",\"flags\":3}" : "")],
             "renderer":[{"name":"sprite"}]}
            """)
            return WPEParityParticleSystem(json: parent, rng: WPEParityMT19937(seed: 7),
                                           resolveChild: { $0 == "child" ? child : nil })
        }
        var ordinary = system(box: false), box = system(box: true)
        ordinary.advance(dt: 0.01)
        box.advance(dt: 0.01)
        let expected = try XCTUnwrap(ordinary.drawBatches(objectID: "5").first)
        let actual = try XCTUnwrap(box.drawBatches(objectID: "5").first)
        XCTAssertEqual(actual.key.path, [.eventGroup(0)])
        XCTAssertEqual(actual.vertices.count, 1)
        XCTAssertEqual(actual.vertices.bytes, expected.vertices.bytes)
        XCTAssertEqual(box.eventChildren[0].first?.liveCount, 1)
        XCTAssertEqual(box.rng.next(), ordinary.rng.next())
        XCTAssertTrue(box.config.unsupportedChildren.isEmpty)
    }

    func testChildImageResamplingReachesTheRootSystem() {
        let child = ParityParticleTestSupport.json("""
        {"maxcount":64,"emitter":[{"name":"layerimage","rate":10,"flags":131072}],
         "initializer":[{"name":"lifetimerandom","min":10,"max":10}]}
        """)
        for type in ["static", "eventspawn"] {
            var root = WPEParityParticleSystem(json: ParityParticleTestSupport.json("""
            {"maxcount":1,"emitter":[{"name":"sphererandom","rate":0,"instantaneous":1,"distancemax":0}],
             "initializer":[{"name":"lifetimerandom","min":100,"max":100}],
             "children":[{"name":"child","type":"\(type)"}]}
            """), rng: WPEParityMT19937(seed: 3), resolveChild: { $0 == "child" ? child : nil })
            var stale: [Set<Int>] = []
            for _ in 0 ..< 6 {
                root.advance(dt: 0.375)
                stale.append(root.staleImages)
                root.staleImages.removeAll()
            }
            XCTAssertEqual(stale, [[], [], [0], [], [], [0]], type)
        }
    }

    /// Starttime prewarm clears +0x41, so its births create no spawn/follow child and draw no probability word
    /// (14022ebe0.c:352-367, 1402378a0.c:1796-1800); the first normal update does both.
    func testStartTimePrewarmCreatesNoSpawnOrFollowChildren() {
        let child = ParityParticleTestSupport.json("""
        {"maxcount":1,"emitter":[{"name":"boxrandom","rate":0,"instantaneous":1,
          "distancemin":"1 1 1","distancemax":"1 1 1"}],
         "initializer":[{"name":"lifetimerandom","min":10,"max":10}],
         "operator":[],
         "renderer":[{"name":"sprite"}]}
        """)
        func parent(_ children: String) -> WPEParityParticleSystem {
            let json = ParityParticleTestSupport.json("""
            {"maxcount":40,"starttime":1,"emitter":[{"name":"boxrandom","rate":20,
              "distancemin":"0 0 0","distancemax":"0 0 0"}],
             "initializer":[{"name":"lifetimerandom","min":10,"max":10}],
             "renderer":[]\(children)}
            """)
            return WPEParityParticleSystem(json: json, rng: WPEParityMT19937(seed: 7),
                                           resolveChild: { $0 == "child" ? child : nil })
        }
        for type in ["eventfollow", "eventspawn"] {
            var system = parent(#","children":[{"name":"child","type":"\#(type)"}]"#)
            let plain = parent("")
            XCTAssertGreaterThan(system.liveCount, 0, type)
            XCTAssertTrue(system.eventChildren[0].isEmpty, type)
            XCTAssertEqual(system.eventChildConstructions, 0, type)
            XCTAssertEqual(system.rng.next(), plain.rng.next(), type)
            let before = system.liveCount
            system.advance(dt: 0.05)
            XCTAssertGreaterThan(system.liveCount - before, 0, type)
            XCTAssertEqual(system.eventChildren[0].count, system.liveCount - before, type)
        }
    }

    /// Native 22ebe0/22f890 permit the root and ten descendants, including repeated resource paths.
    /// Exercise the public scene producer, actual simulation, prototype lookup and packed draw stream together.
    func testRepeatedStaticAndEventAssetsProduceEveryDepthThroughTen() throws {
        for event in [false, true] {
            let definition = """
            {"maxcount":1,"material":"materials/plain.json",
             "emitter":[{"name":"sphererandom","rate":0,"instantaneous":1,"distancemax":0}],
             "initializer":[{"name":"lifetimerandom","min":10,"max":10}],
             "children":[{"name":"particles/repeated.json"\(event ? ",\"type\":\"eventspawn\"" : "")}],
             "renderer":[{"name":"sprite"}]}
            """
            let files = [
                "particles/repeated.json": Data(definition.utf8),
                "materials/plain.json": Data(#"{"passes":[{"shader":"genericparticle"}]}"#.utf8),
            ]
            let assets = WPEParityProgramAssets(sources: [.lookup(URL(fileURLWithPath: "/")) { files[$0] }])
            let document = try WPESceneDocumentParser.parse(
                data: Data(#"{"camera":{"center":"0 0 0"},"general":{"orthogonalprojection":{"width":64,"height":64}},"objects":[{"id":5,"name":"fx","particle":"particles/repeated.json"}]}"#.utf8),
                userValues: [:]
            )
            var diagnostics: [WPEParitySceneDiagnostic] = []
            let prototypes = WPEParityProgramScene.particleDraws(objectID: "5", path: "particles/repeated.json",
                                                                 assets: assets, diagnostics: &diagnostics)
            let element: WPEParityParticlePathElement = event ? .eventGroup(0) : .staticChild(0)
            let expected = (0 ... 10).map { Array(repeating: element, count: $0) }
            XCTAssertEqual(prototypes.map(\.key.path), expected)

            var scene = WPEParityParticleScene(document: document, assets: assets,
                                               engineFlags: WPEEngineComboFlags(), seed: 7)
            scene.advance(dt: 0.1, frames: ["5": WPEParityParticleFrameContext()])
            XCTAssertEqual(scene.liveCount("5"), 11)
            let batches: [WPEParityParticleDrawBatch] = ParityParticleTestSupport.drawBatches(&scene, "5")
            XCTAssertEqual(batches.map(\.key.path), expected)
            for batch in batches {
                let prototype = try XCTUnwrap(WPEParityParticleScene.prototype(for: batch.key,
                                                                               document: document, assets: assets))
                XCTAssertEqual(prototype.slotCount, 1)
                XCTAssertEqual(batch.vertices.count, 1)
                XCTAssertEqual(ParityParticleTestSupport.floats(batch.vertices.bytes, at: 0, count: 3), [0, 0, 0])
            }
            let beyond = WPEParityParticleDrawKey(objectID: "5", path: expected[10] + [element], renderer: 0)
            XCTAssertNil(WPEParityParticleScene.prototype(for: beyond, document: document, assets: assets))
        }
    }

    func testSelfListingFanOutStopsAtTheSharedNodeBudget() throws {
        executionTimeAllowance = 60
        let children = Array(repeating: #"{"name":"particles/p.json"}"#, count: 6).joined(separator: ",")
        let files = ["particles/p.json": Data(#"{"maxcount":1,"children":[\#(children)]}"#.utf8)]
        let assets = WPEParityProgramAssets(sources: [.lookup(URL(fileURLWithPath: "/")) { files[$0] }])
        let config = try XCTUnwrap(WPEParityParticleConfig(path: "particles/p.json", assets: assets, is3D: false))
        func nodes(_ config: WPEParityParticleConfig) -> Int {
            1 + config.children.map { nodes($0.config) }.reduce(0, +)
        }
        XCTAssertLessThanOrEqual(nodes(config), WPEParityProgramScene.particleNodeLimit)
        XCTAssertFalse(config.omittedChildPaths.isEmpty)
    }

    private func ropeTrailTree(children: String, maxCount: Int, segments: Int) throws -> WPEParityParticleConfig {
        let files = [
            "particles/p.json": Data(#"{"maxcount":1,"children":[\#(children)]}"#.utf8),
            "particles/c.json": Data(#"{"maxcount":\#(maxCount),"renderer":[{"name":"ropetrail","segments":\#(segments)}]}"#.utf8),
        ]
        let assets = WPEParityProgramAssets(sources: [.lookup(URL(fileURLWithPath: "/")) { files[$0] }])
        return try XCTUnwrap(WPEParityParticleConfig(path: "particles/p.json", assets: assets, is3D: false))
    }

    func testEventGroupRopeTrailIsChargedForEveryInstanceTheGroupCanHold() throws {
        executionTimeAllowance = 60
        let bomb = try ropeTrailTree(children: #"{"name":"particles/c.json","type":"eventspawn","maxcount":1024}"#,
                                     maxCount: 1000, segments: 1000)
        XCTAssertTrue(bomb.children.isEmpty)
        XCTAssertEqual(bomb.unsupportedChildren.map(\.field), ["renderer ropetrail"])
        let legit = try ropeTrailTree(children: #"{"name":"particles/c.json","type":"eventspawn","maxcount":50}"#,
                                      maxCount: 200, segments: 50)
        XCTAssertEqual(legit.children.map { $0.config.renderers.map(\.kind) }, [[.ropeTrail]])
        XCTAssertTrue(legit.unsupportedChildren.isEmpty)
    }

    func testSiblingRopeTrailsShareOneTreeByteBudget() throws {
        executionTimeAllowance = 60
        let child = #"{"name":"particles/c.json"}"#
        let tree = try ropeTrailTree(children: [child, child].joined(separator: ","), maxCount: 1000, segments: 2000)
        XCTAssertEqual(tree.children.count, 1)
        XCTAssertEqual(tree.unsupportedChildren.map(\.field), ["renderer ropetrail"])
    }

    func testTrailCarryingDeathGroupsStayWithinTheChargedInstanceCount() {
        let child = ParityParticleTestSupport.json("""
        {"maxcount": 1, "starttime": 0.05,
         "emitter": [{"name": "boxrandom", "rate": 0, "instantaneous": 1,
                      "distancemin": "1 1 1", "distancemax": "1 1 1", "directions": "1 1 1"}],
         "initializer": [{"name": "lifetimerandom", "min": 10, "max": 10}],
         "renderer": [{"name": "ropetrail", "segments": 4}]}
        """)
        var particles = WPEParityParticleSystem(json: ParityParticleTestSupport.json("""
        {"maxcount": 2,
         "emitter": [{"name": "boxrandom", "rate": 0, "instantaneous": 2,
                      "distancemin": "1 1 1", "distancemax": "1 1 1", "directions": "1 1 1"}],
         "initializer": [{"name": "lifetimerandom", "min": 0.05, "max": 0.05}],
         "children": [{"name": "a", "type": "eventdeath", "maxcount": 1, "probability": 1},
                      {"name": "b", "type": "eventdeath", "maxcount": 1, "probability": 1}]}
        """), rng: WPEParityMT19937(seed: 7), resolveChild: { _ in child })
        particles.advance(dt: 0.1)
        particles.advance(dt: 0.1)
        XCTAssertEqual(particles.eventChildren.map(\.count), [1, 1])
    }
}
