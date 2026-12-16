import Foundation
@testable import LiveWallpaperProWPE
import XCTest

final class ParityScriptSceneMethodsTests: XCTestCase {
    private final class MessageLog {
        var messages: [String] = []
        var created: [[String: Any]] = []
    }

    private func scene(_ script: String, log: MessageLog,
                       configure: (inout WPEParityScriptEngine.Configuration) -> Void = { _ in }) throws -> ParityScriptTestScene {
        try ParityScriptTestScene([
            ["id": 1, "name": "L1", "image": "models/a.json", "size": "64 64", "alpha": ["value": 1, "script": script]],
            ["id": 2, "name": "L2", "image": "models/b.json", "size": "64 64"],
        ]) { configuration in
            configuration.log = { _, message in log.messages.append(message) }
            configuration.createLayer = { text, candidate in
                log.created.append((try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:])
                guard let number = try? candidate.appendImageLayer(cloning: "2", id: nil, configure: { _ in }) else {
                    return nil
                }
                return .init(id: String(number), configJSON: #"{"id":\#(number),"image":"models/b.json"}"#)
            }
            configuration.sortLayer = { id, position, state in
                guard let position = Int32(exactly: position) else { return false }
                return state.sortObject(id, to: position)
            }
            configure(&configuration)
        }
    }

    func testRemovedAndRenamedMembersFollowTheCurrentScriptApi() throws {
        let script = """
        export function init(value) {
          const p = IModelData.prototype;
          console.log([typeof p.applyData, typeof p.replaceData, typeof p.update, typeof p.replace,
            typeof engine.requestFeatures, typeof globalThis.requestFeatures, typeof globalThis.context,
            typeof engine.animate].join(' '));
          return value;
        }
        """
        let log = MessageLog()
        var scene = try scene(script, log: log)
        try scene.engine.start(state: &scene.state)
        XCTAssertEqual(log.messages, ["function function undefined undefined undefined undefined undefined function"])
    }

    func testDuplicateLayerCreatesFromTheInitialConfigOnlyInsideEvents() throws {
        let script = """
        try { thisScene.duplicateLayer('L2'); } catch (e) { console.log(e.name + ': ' + e.message); }
        export function init(value) {
          const copy = thisScene.duplicateLayer('L2');
          console.log('copy ' + (copy !== null && copy !== undefined) + ' at ' + thisScene.getLayerIndex(copy)
            + ' missing ' + thisScene.duplicateLayer('Nope') + ' none ' + thisScene.duplicateLayer());
          return value;
        }
        """
        let log = MessageLog()
        var scene = try scene(script, log: log)
        try scene.engine.start(state: &scene.state)
        XCTAssertEqual(log.messages, ["SyntaxError: duplicateLayer cannot be called from global scope.",
                                      "copy true at 2 missing null none null"])
        XCTAssertEqual(log.created.count, 1)
        XCTAssertEqual(log.created.first as NSDictionary?,
                       ["name": "L2", "image": "models/b.json", "size": "64 64"] as NSDictionary)
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }

    func testSceneAndModelMethodsThrowSyntaxErrorFromGlobalScope() throws {
        let script = """
        for (const call of [() => thisScene.getLayer('L2'), () => thisScene.getLayerCount(),
          () => thisScene.enumerateLayers(), () => thisScene.createModelData({})]) {
          try { call(); } catch (e) { console.log(e.name + ': ' + e.message); }
        }
        """
        let log = MessageLog()
        var scene = try scene(script, log: log)
        try scene.engine.start(state: &scene.state)
        XCTAssertEqual(log.messages, ["SyntaxError: getLayer cannot be called from global scope.",
                                      "SyntaxError: getLayerCount cannot be called from global scope.",
                                      "SyntaxError: enumerateLayers cannot be called from global scope.",
                                      "SyntaxError: createModelData cannot be called from global scope."])
    }

    func testCreateLayerPlacesTheNewLayerAtAnIndexOrBeforeOrAfterTheCallingLayer() throws {
        let script = """
        export function init(value) {
          const atZero = thisScene.createLayer('models/a.json', 0);
          const after = thisScene.createLayer({ image: 'models/b.json' }, 'after');
          const rejected = thisScene.createLayer('models/a.json', 'sideways');
          const before = thisScene.createLayer('models/a.json', 'before');
          console.log([atZero, after, before].map(l => thisScene.getLayerIndex(l)).join(' ') + ' ' + rejected);
          return value;
        }
        """
        let log = MessageLog()
        var scene = try scene(script, log: log)
        try scene.engine.start(state: &scene.state)
        XCTAssertEqual(log.messages, ["0 3 1 null"])
        XCTAssertEqual(log.created.count, 3)
        XCTAssertEqual(log.created.first as NSDictionary?, ["image": "models/a.json"] as NSDictionary)
        let ids = scene.engine.createdLayers.map(\.id)
        XCTAssertEqual(scene.state.commonOrder, [ids[0], ids[2], "1", ids[1], "2"])
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }

    func testPerspectiveCanvasReturnsTheCornersAndDistanceOfTheProductCamera() throws {
        let script = """
        try { thisScene.getPerspectiveCanvas(); } catch (e) { console.log(e.name + ': ' + e.message); }
        export function update(value) {
          const c = thisScene.getPerspectiveCanvas();
          console.log(c === null ? 'null' : JSON.stringify(c));
          return value;
        }
        """
        let log = MessageLog()
        var scene = try scene(script, log: log)
        try scene.engine.start(state: &scene.state)
        scene.engine.tick(dt: 0.1, state: &scene.state)
        scene.engine.perspectiveCanvasHandler = { _ in
            (eye: SIMD3(0, 0, 5), bottomLeft: SIMD3(-1, -2, 0), bottomRight: SIMD3(1, -2, 0), topLeft: SIMD3(-1, 2, 0),
             distance: 5)
        }
        scene.engine.tick(dt: 0.1, state: &scene.state)
        XCTAssertEqual(log.messages.first, "SyntaxError: getPerspectiveCanvas cannot be called from global scope.")
        XCTAssertTrue(log.messages.contains("null"))
        let shape = try XCTUnwrap(log.messages.last.flatMap {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as? NSDictionary
        })
        XCTAssertEqual(shape, [
            "eye": ["x": 0, "y": 0, "z": 5], "bottomLeft": ["x": -1, "y": -2, "z": 0],
            "bottomRight": ["x": 1, "y": -2, "z": 0], "topLeft": ["x": -1, "y": 2, "z": 0], "distance": 5,
        ] as NSDictionary)
    }
}
