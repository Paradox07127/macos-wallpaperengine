import Foundation
@testable import LiveWallpaperProWPE
import XCTest

final class ParityScriptCameraEventTests: XCTestCase {
    private final class MessageLog {
        var messages: [String] = []
    }

    private static func listener(_ label: String) -> String {
        "export function cameraEvent(e) { console.log('\(label) ' + JSON.stringify(e)); } export function init(v) { return v; }"
    }

    private func scene(_ script: String, log: MessageLog) throws -> ParityScriptTestScene {
        try ParityScriptTestScene([
            ["id": 1, "name": "L1", "image": "models/a.json", "size": "64 64", "alpha": ["value": 1, "script": script]],
            ["id": 2, "name": "CamA", "camera": "a", "fov": ["value": 50, "script": Self.listener("A")]],
            ["id": 3, "name": "CamB", "camera": "b", "fov": ["value": 50, "script": Self.listener("B")]],
        ]) { configuration in
            configuration.log = { _, message in log.messages.append(message) }
        }
    }

    func testSwitchingCamerasDeactivatesTheOldOneBeforeActivatingTheNew() throws {
        let script = """
        try { thisScene.getActiveCamera(); } catch (e) { console.log(e.name + ': ' + e.message); }
        try { thisScene.setActiveCamera(null); } catch (e) { console.log(e.name + ': ' + e.message); }
        export function cameraEvent(e) { console.log('image layer ' + JSON.stringify(e)); }
        export function update(value) {
          const name = () => { const c = thisScene.getActiveCamera(); return c === undefined ? 'none' : c.name; };
          console.log('active ' + name());
          console.log('by name ' + thisScene.setActiveCamera('CamA') + ' ' + name());
          console.log('by layer ' + thisScene.setActiveCamera(thisScene.getLayer('CamB')) + ' ' + name());
          console.log('same ' + thisScene.setActiveCamera('CamB'));
          console.log('image ' + thisScene.setActiveCamera(thisLayer) + ' number ' + thisScene.setActiveCamera(2)
            + ' missing ' + thisScene.setActiveCamera('Nope') + ' ' + name());
          console.log('null ' + thisScene.setActiveCamera(null) + ' ' + name());
          return value;
        }
        """
        let log = MessageLog()
        var scene = try scene(script, log: log)
        try scene.engine.start(state: &scene.state)
        XCTAssertEqual(scene.engine.activeCameraID, "3")
        scene.engine.tick(dt: 0.1, state: &scene.state)
        XCTAssertEqual(log.messages, [
            "SyntaxError: getActiveCamera cannot be called from global scope.",
            "SyntaxError: setActiveCamera cannot be called from global scope.",
            "active CamB",
            #"B {"type":"cameradeactivated"}"#, #"A {"type":"cameraactivated"}"#, "by name true CamA",
            #"A {"type":"cameradeactivated"}"#, #"B {"type":"cameraactivated"}"#, "by layer true CamB",
            "same true",
            "image false number false missing false CamB",
            #"B {"type":"cameradeactivated"}"#, "null true none",
        ])
        XCTAssertNil(scene.engine.activeCameraID)
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }

    func testCameraEventReachesOnlyTheScriptsOfThatCamera() throws {
        let log = MessageLog()
        var scene = try scene("export function cameraEvent(e) { console.log('image layer'); }", log: log)
        try scene.engine.start(state: &scene.state)
        XCTAssertEqual(scene.engine.bindings.map { $0.exportBits & WPEParityScriptEvent.cameraEvent.exportBit != 0 },
                       [true, true, true])
        XCTAssertEqual(WPEParityScriptEvent.cameraEvent.rawValue, 20)
        XCTAssertEqual(WPEParityScriptEvent.editorDraw.functionName, "editorDraw")
        scene.engine.cameraEvent("pathstarted", camera: "2", path: (name: "orbit", id: "7"), state: &scene.state)
        scene.engine.cameraEvent("allpathscompleted", camera: "3", state: &scene.state)
        scene.engine.cameraEvent("pathcompleted", camera: "9", state: &scene.state)
        let events = try log.messages.map { message -> [String: String] in
            let parts = message.split(separator: " ", maxSplits: 1).map(String.init)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(parts[1].utf8)) as? [String: String])
            return payload.merging(["camera": parts[0]]) { first, _ in first }
        }
        XCTAssertEqual(events, [
            ["camera": "A", "type": "pathstarted", "path": "orbit", "pathid": "7"],
            ["camera": "B", "type": "allpathscompleted"],
        ])
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }
}
