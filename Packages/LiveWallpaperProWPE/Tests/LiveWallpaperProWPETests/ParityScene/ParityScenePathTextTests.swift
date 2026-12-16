import Foundation
@testable import LiveWallpaperProWPE
import XCTest

final class ParityScenePathTextTests: XCTestCase {
    private typealias Fixtures = ParitySceneFixtures

    private func pathText(opaqueBackground: Bool = false, path: Bool = true) -> WPEParityTextObject {
        var object = ParityTextPlannerTests.textObject(opaqueBackground: opaqueBackground)
        object.pathDeform = true
        object.pathDeformMode = 3
        object.alpha = 0.5
        object.backgroundColor = SIMD3(0.25, 0.5, 0.75)
        object.path = path ? WPEParityPath(points: [
            WPEParityPath.Point(id: 1, mode: .automatic, position: SIMD3(0, 0, 0)),
            WPEParityPath.Point(id: 2, mode: .automatic, position: SIMD3(200, 0, 0)),
        ], closed: false, quality: 1) : nil
        return object
    }

    private func frame(_ object: WPEParityTextObject) throws -> (WPEParitySceneFrame, WPEParitySceneText) {
        let planner = try ParityTextPlannerTests.makePlanner()
        let (layout, key) = try planner.plan(object, effectCount: 1)
        let text = WPEParitySceneText(object: object, effectCount: 1, layout: layout, atlasKey: key, hdr: false,
                                      orthographic: true)
        return (WPEParitySceneFrameBuilder.build(Fixtures.scene([.text(text, effects: [Fixtures.effect("E")])])), text)
    }

    private func steps(_ frame: WPEParitySceneFrame) -> [String] {
        frame.operations.dropFirst(3).map { operation in
            switch operation.kind {
            case let .setTargets(color, _): "bind \(color.map(\.resource.rawValue).joined(separator: "|"))"
            case let .clearColor(view, color):
                "clear \(view.resource) \(color.red),\(color.green),\(color.blue),\(color.alpha)"
            case let .copy(source, destination): "copy \(source)->\(destination)"
            case .draw:
                frame.draws[operation.pass].map { "draw \($0.shader) \($0.target) \($0.blend.rawValue)" } ?? "draw ?"
            default: "\(operation.kind)"
            }
        }
    }

    func testPathTextDrawsItsGlyphsIntoThePathTargetAndUnpremultipliesItIntoTheComposite() throws {
        let (frame, text) = try frame(pathText())
        let fbo = "sc.\(max(4, text.layout.fboSize.x)).\(max(4, text.layout.fboSize.y)).bc0"
        XCTAssertEqual(steps(frame), [
            "bind _rt_PathText_T", "clear _rt_PathText_T 0.0,0.0,0.0,0.0",
            "bind _rt_PathText_T", "draw font _rt_PathText_T translucent",
            "bind \(fbo)", "draw passthrough \(fbo) normal",
            "bind backbuffer", "draw E backbuffer translucent",
        ])
        let target = try XCTUnwrap(frame.resources.first { $0.id.rawValue == "_rt_PathText_T" })
        XCTAssertEqual(SIMD2(target.width, target.height), text.layout.fboSize)
        let composite = try XCTUnwrap(frame.draws["T/pathtext/composite"])
        XCTAssertEqual(composite.source?.materialPath, "materials/util/passthrough.json")
        XCTAssertEqual(composite.source?.combos, ["UNPREMULTIPLY": 1])
        XCTAssertEqual(composite.source?.textures[0], "_rt_PathText_T")
        XCTAssertEqual(composite.reads, ["_rt_PathText_T"])
        XCTAssertTrue(composite.colorRole.usesLayerColor)
        XCTAssertNil(frame.draws["T/clearalpha"])
    }

    func testOpaquePathTextClearsThePathTargetToTheBackgroundAtFullAlpha() throws {
        let (frame, _) = try frame(pathText(opaqueBackground: true))
        XCTAssertEqual(Array(steps(frame).prefix(2)),
                       ["bind _rt_PathText_T", "clear _rt_PathText_T 0.25,0.5,0.75,1.0"])
    }

    func testTextWithoutAResolvedPathKeepsItsFrame() throws {
        let (unresolved, _) = try frame(pathText(path: false))
        var plain = pathText(path: false)
        plain.pathDeform = false
        XCTAssertEqual(unresolved.operations, try frame(plain).0.operations)
        XCTAssertFalse(unresolved.resources.contains { $0.id.rawValue.hasPrefix("_rt_PathText_") })
        XCTAssertNotNil(unresolved.draws["T/clearalpha"])
    }
}
