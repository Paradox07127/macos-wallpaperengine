import Foundation
@testable import LiveWallpaperProWPE
import XCTest

final class ParityScriptCursorPassTests: XCTestCase {
    func testEmptyCursorPassStartsAClickWhoseShortcutOnlyACursorCallbackCanUse() throws {
        var launches: [String] = []
        let (engine, original) = try engine("""
        export function update(v) {
          try { engine.openUserShortcut('update'); } catch (e) { globalThis.lastError = e.message; }
          return v;
        }
        export function cursorClick() { engine.openUserShortcut('click'); }
        """, openUserShortcut: { launches.append($0); return true })
        var state = original
        try engine.start(state: &state)

        engine.cursor([], input: .init(leftDown: true), state: &state)
        engine.tick(dt: 1 / 60, state: &state)
        XCTAssertEqual(launches, [], "update launched a shortcut in the frame of a press")
        XCTAssertEqual(engine.context.evaluateScript("globalThis.lastError")?.toString(),
                       "Cannot execute user command outside of cursor callbacks.")

        engine.cursor([.init(event: .cursorClick, id: "1")], input: .init(leftDown: false), state: &state)
        XCTAssertEqual(launches, ["click"], "cursorClick could not use the shortcut of a click its press began without events")
        XCTAssertEqual(engine.exceptionCount, 0, engine.exceptions.joined(separator: "\n"))
    }

    func testCursorPassDeliversItsEventsWithTheCursorPayloadAndAnOpenGate() throws {
        var launches: [String] = []
        let (engine, original) = try engine("""
        export function cursorDown(e) {
          thisLayer.brightness = e.worldPosition.x;
          engine.openUserShortcut('down');
        }
        """, openUserShortcut: { launches.append($0); return true })
        var state = original
        try engine.start(state: &state)

        engine.cursor([.init(event: .cursorDown, id: "1")], input: .init(cursorWorld: SIMD3(0.375, 0, 0), leftDown: true),
                      state: &state)
        XCTAssertEqual(state.object("1")?.brightness, 0.375, "cursorDown did not reach the layer with the cursor's world position")
        XCTAssertEqual(launches, ["down"], "cursorDown on the press saw a closed openUserShortcut gate")
        XCTAssertEqual(engine.exceptionCount, 0, engine.exceptions.joined(separator: "\n"))
    }

    func testTickAfterAnEmptyCursorPassReadsNativeWritesFromBeforeAndAfterThePass() throws {
        let (engine, original) = try engine("""
        export function update(v) { return thisLayer.brightness + thisLayer.origin.x; }
        """)
        var state = original
        try engine.start(state: &state)
        engine.tick(dt: 1 / 60, state: &state)

        _ = state.set(.brightness, of: "1", to: SIMD4(0.25, 0, 0, 0))
        engine.cursor([], input: .init(), state: &state)
        _ = state.set(.origin, of: "1", to: SIMD4(0.5, 0, 0, 0))
        engine.tick(dt: 1 / 60, state: &state)

        XCTAssertEqual(try XCTUnwrap(state.object("1")?.alpha), 0.75, accuracy: 0.0001,
                       "update read a stale brightness or origin after a cursor pass without events")
        XCTAssertEqual(engine.exceptionCount, 0, engine.exceptions.joined(separator: "\n"))
    }

    private func engine(_ script: String, openUserShortcut: @escaping (String) -> Bool = { _ in false })
        throws -> (WPEParityScriptEngine, WPEParitySceneState) {
        let document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: [
            "camera": ["eye": "0 0 0", "center": "0 0 -1", "up": "0 1 0"],
            "general": ["orthogonalprojection": ["width": 64, "height": 64]],
            "objects": [["id": 1, "image": "models/a.json", "size": "16 16",
                         "alpha": ["value": 1, "script": script]]],
        ]), userValues: [:])
        let state = WPEParitySceneState(document: document, hdr: false)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ParityScript/baseclasses.js")
        let baseClasses = try Data(contentsOf: fixture)
        let assets = WPEParityProgramAssets(sources: [.engine(.lookup(fixture.deletingLastPathComponent()) { path in
            path == "scripts/jsclasses/baseclasses.js" ? baseClasses : nil
        })])
        let engine = try WPEParityScriptEngine(document: document, state: state, configuration: .init(
            assets: assets, canvasSize: SIMD2(64, 64), screenResolution: SIMD2(64, 64),
            openUserShortcut: openUserShortcut
        ))
        return (engine, state)
    }
}
