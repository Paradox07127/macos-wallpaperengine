import Foundation
@testable import LiveWallpaperProWPE
import XCTest

/// IScene clearcolor is a script field seeded from `general` and written into the scene state.
final class ParityScriptSceneClearColorTests: XCTestCase {
    func testScriptReadsTheAuthoredClearColorAndWritesANewOne() throws {
        let script = """
        export function init(v) {
          thisLayer.color = thisScene.clearcolor;
          thisScene.clearcolor = new Vec3(0.25, 0.5, 1);
          return v;
        }
        """
        let json: [String: Any] = [
            "camera": ["eye": "0 0 0", "center": "0 0 -1", "up": "0 1 0"],
            "general": ["orthogonalprojection": ["width": 64, "height": 64], "clearcolor": "0.1 0.2 0.3"],
            "objects": [["id": 1, "image": "models/a.json", "size": "64 64", "alpha": ["value": 1, "script": script]]],
        ]
        let document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: json), userValues: [:])
        var state = WPEParitySceneState(document: document, hdr: false)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ParityScript/baseclasses.js")
        let baseClasses = try Data(contentsOf: fixture)
        let assets = WPEParityProgramAssets(sources: [.engine(.lookup(fixture.deletingLastPathComponent()) { path in
            path == "scripts/jsclasses/baseclasses.js" ? baseClasses : nil
        })])
        let engine = try WPEParityScriptEngine(document: document, state: state, configuration: .init(
            assets: assets, canvasSize: SIMD2(64, 64), screenResolution: SIMD2(64, 64)
        ))
        try engine.start(state: &state)
        XCTAssertEqual(engine.exceptionCount, 0, engine.exceptions.joined(separator: "\n"))
        XCTAssertEqual(state.object("1")?.color, SIMD3(0.1, 0.2, 0.3))
        XCTAssertEqual(state.scriptField("clearcolor", of: ""), .vector(SIMD4(0.25, 0.5, 1, 0)))
    }
}
