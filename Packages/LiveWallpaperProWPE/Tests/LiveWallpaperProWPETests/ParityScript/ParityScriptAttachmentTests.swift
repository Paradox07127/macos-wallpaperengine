import Foundation
@testable import LiveWallpaperProWPE
import simd
import XCTest

/// ILayer.setParent with adjustTransforms or a puppet attachment, the attachment queries and rotateObjectSpace.
final class ParityScriptAttachmentTests: XCTestCase {
    func testAdjustTransformsKeepsTheWorldUnderTheNewParent() throws {
        let scene = try Scene(script: "export function init(v) { thisLayer.setParent(thisScene.getLayer('B'), true); return v; }")
        let before = scene.worlds().world("1")
        try scene.start()
        XCTAssertEqual(scene.state.parentID(of: "1"), "2")
        XCTAssertNotEqual(scene.state.object("1")?.origin, SIMD3(4, 5, 0), "the local transform was not recomputed")
        Self.assertEqual(scene.worlds().world("1"), before)
    }

    func testAdjustTransformsWithoutAParentMakesTheWorldLocal() throws {
        let scene = try Scene(script: "export function init(v) { thisLayer.setParent(undefined, true); return v; }",
                              parentOfA: 2)
        let before = scene.worlds().world("1")
        try scene.start()
        XCTAssertNil(scene.state.parentID(of: "1"))
        Self.assertEqual(scene.worlds().world("1"), before)
    }

    func testAttachedChildFollowsTheAttachmentPoint() throws {
        let script = """
        export function init(v) {
          const p = thisScene.getLayer('P'), out = thisScene.getLayer('Out');
          thisLayer.setParent(p, 'hand');
          out.color = p.getAttachmentOrigin('hand');
          out.scale = p.getAttachmentAngles('hand');
          out.brightness = p.getAttachmentIndex('hand') * 10 + p.getAttachmentIndex('missing');
          return v;
        }
        export function update(v) {
          const p = thisScene.getLayer('P');
          p.setLocalBoneOrigin(1, new Vec3(20, 0, 0));
          thisScene.getLayer('Out').origin = p.getAttachmentOrigin(0);
          const m = p.getAttachmentMatrix('hand').m;
          thisScene.getLayer('Out').angles = new Vec3(m[12], m[13], m[14]);
          return v;
        }
        """
        let scene = try Scene(script: script)
        try scene.start()
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
        XCTAssertEqual(scene.state.parentID(of: "1"), "3")
        XCTAssertEqual(scene.state.attachment(of: "1"), "hand")
        XCTAssertEqual(scene.state.object("4")?.color, SIMD3(110, 55, 0))
        Self.assertEqual(scene.state.object("4")?.scale ?? .zero, SIMD3(0, 0, 90))
        XCTAssertEqual(scene.state.object("4")?.brightness, -1)
        let local = try XCTUnwrap(scene.local("1"))
        Self.assertEqual(scene.worlds().world("1"), Self.attachment(at: SIMD3(110, 55, 0)) * local)

        scene.engine.tick(dt: 1 / 30, state: &scene.state)
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
        XCTAssertEqual(scene.state.object("4")?.origin, SIMD3(120, 55, 0))
        XCTAssertEqual(scene.state.object("4")?.angles ?? .zero, SIMD3(120, 55, 0) * WPEParityScriptProperty.degreesToRadians,
                       "getAttachmentMatrix's translation column did not move with the bone")
        Self.assertEqual(scene.worlds().world("1"), Self.attachment(at: SIMD3(120, 55, 0)) * local)
    }

    func testNumericAttachmentAndAdjustTransforms() throws {
        let scene = try Scene(script: "export function init(v) { thisLayer.setParent('P', 0, true); return v; }")
        let before = scene.worlds().world("1")
        try scene.start()
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
        XCTAssertEqual(scene.state.attachment(of: "1"), "hand")
        Self.assertEqual(scene.worlds().world("1"), before)
    }

    func testReparentingWithoutAnAttachmentDetaches() throws {
        let script = "export function init(v) { thisLayer.setParent('P', 'hand'); thisLayer.setParent('P'); return v; }"
        let scene = try Scene(script: script)
        try scene.start()
        XCTAssertEqual(scene.state.parentID(of: "1"), "3")
        XCTAssertNil(scene.state.attachment(of: "1"))
    }

    func testRotateObjectSpaceTurnsAboutTheLayersOwnAxes() throws {
        let scene = try Scene(script: "export function init(v) { thisLayer.rotateObjectSpace(new Vec3(0, 0, 90)); return v; }",
                              anglesOfA: SIMD3(.pi / 2, 0, 0))
        try scene.start()
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
        let angles = try XCTUnwrap(scene.state.object("1")?.angles)
        let rotation = WPEParityLayerTransform(id: "", origin: .zero, angles: angles).local
        let expected = simd_float4x4(simd_quatf(angle: .pi / 2, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: .pi / 2, axis: SIMD3(0, 0, 1)))
        Self.assertEqual(rotation, expected)
    }

    // MARK: Scene

    /// A (1) carries the script; B (2) is a rotated, scaled parent; P (3) a puppet whose bone 1 sits 10 along x and
    /// whose "hand" adds 5 along y and a quarter turn about z; Out (4) receives script results.
    private final class Scene {
        let engine: WPEParityScriptEngine
        let document: WPESceneDocument
        var state: WPEParitySceneState
        var puppet: WPEParityPuppetAnimator
        let model: WPEPuppetModel

        init(script: String, parentOfA: Int? = nil, anglesOfA: SIMD3<Float> = SIMD3(0, 0, 0.5)) throws {
            var a: [String: Any] = ["id": 1, "name": "A", "image": "models/a.json", "size": "16 16", "origin": "4 5 0",
                                    "angles": "\(anglesOfA.x) \(anglesOfA.y) \(anglesOfA.z)", "scale": "1 2 1",
                                    "alpha": ["value": 1, "script": script]]
            if let parentOfA {
                a["parent"] = parentOfA
            }
            let json: [String: Any] = [
                "camera": ["eye": "0 0 0", "center": "0 0 -1", "up": "0 1 0"],
                "general": ["orthogonalprojection": ["width": 64, "height": 64]],
                "objects": [
                    a,
                    ["id": 2, "name": "B", "image": "models/b.json", "size": "16 16", "origin": "10 -3 0",
                     "angles": "0 0 1.5707964", "scale": "2 2 2"],
                    ["id": 3, "name": "P", "image": "models/p.json", "size": "16 16", "origin": "100 50 0"],
                    ["id": 4, "name": "Out", "image": "models/o.json", "size": "16 16"],
                ],
            ]
            document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: json), userValues: [:])
            state = WPEParitySceneState(document: document, hdr: false)
            let identity = (0 ..< 16).map { Float($0 % 5 == 0 ? 1 : 0) }
            var bone = identity
            bone[12] = 10
            let hand: [Float] = [0, 1, 0, 0, -1, 0, 0, 0, 0, 0, 1, 0, 0, 5, 0, 1]
            model = WPEPuppetModel(version: 23, meshes: [],
                                   bones: [WPEPuppetBone(index: 0, parentIndex: nil, rawMatrix: identity),
                                           WPEPuppetBone(index: 1, parentIndex: 0, rawMatrix: bone)],
                                   attachments: [WPEPuppetAttachment(name: "hand", boneIndex: 1, bindMatrix: hand)])
            puppet = WPEParityPuppetAnimator(model: model, layers: [])
            let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Fixtures/ParityScript/baseclasses.js")
            let baseClasses = try Data(contentsOf: fixture)
            let assets = WPEParityProgramAssets(sources: [.engine(.lookup(fixture.deletingLastPathComponent()) { path in
                path == "scripts/jsclasses/baseclasses.js" ? baseClasses : nil
            })])
            engine = try WPEParityScriptEngine(document: document, state: state, configuration: .init(
                assets: assets, canvasSize: SIMD2(64, 64), screenResolution: SIMD2(64, 64)
            ))
            engine.puppetHandler = { [unowned self] id, body in
                guard id == "3" else { return false }
                body(&puppet)
                return true
            }
            engine.worldMatrixHandler = { [unowned self] id, state in worlds(state).world(id) }
            engine.transformMatrixHandler = { [unowned self] id, kind, state in
                let worlds = worlds(state)
                return kind == .image ? worlds.model(id) : worlds.world(id)
            }
        }

        func start() throws {
            try engine.start(state: &state)
        }

        func local(_ id: String) -> simd_float4x4? {
            state.object(id).map { WPEParityLayerTransform(id: id, origin: $0.origin, angles: $0.angles, scale: $0.scale).local }
        }

        func worlds(_ state: WPEParitySceneState? = nil) -> WPEParityLayerTransformSet {
            let state = state ?? self.state
            let layers = state.ids.compactMap { id -> WPEParityLayerTransform? in
                state.object(id).map {
                    WPEParityLayerTransform(id: id, parentID: state.parentID(of: id), origin: $0.origin, angles: $0.angles,
                                            scale: $0.scale, size: SIMD2(16, 16), attachment: state.attachment(of: id))
                }
            }
            var set = WPEParityLayerTransformSet(camera: WPEParityCamera(document: document, renderTargetSize: SIMD2(64, 64)),
                                                 layers: layers, puppetModels: ["3": model])
            set.refreshWorlds { $0 == "3" ? self.puppet.boneWorld : nil }
            return set
        }
    }

    /// The "hand" point's world when it sits at `origin`: its bind matrix turns a quarter about z.
    private static func attachment(at origin: SIMD3<Float>) -> simd_float4x4 {
        var matrix = simd_float4x4(simd_quatf(angle: .pi / 2, axis: SIMD3(0, 0, 1)))
        matrix.columns.3 = SIMD4(origin, 1)
        return matrix
    }

    private static func assertEqual(_ actual: simd_float4x4, _ expected: simd_float4x4, file: StaticString = #filePath,
                                    line: UInt = #line) {
        for column in 0 ..< 4 {
            for row in 0 ..< 4 {
                XCTAssertEqual(actual[column][row], expected[column][row], accuracy: 1e-3,
                               "column \(column) row \(row)", file: file, line: line)
            }
        }
    }

    private static func assertEqual(_ actual: SIMD3<Float>, _ expected: SIMD3<Float>, file: StaticString = #filePath,
                                    line: UInt = #line) {
        for lane in 0 ..< 3 {
            XCTAssertEqual(actual[lane], expected[lane], accuracy: 1e-3, "lane \(lane)", file: file, line: line)
        }
    }
}
