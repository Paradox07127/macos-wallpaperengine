import Foundation
@testable import LiveWallpaperProWPE
import simd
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

    func testSettingTheActiveCameraLeavesItsEventsToTheRenderer() throws {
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
            "by name true CamA",
            "by layer true CamB",
            "same true",
            "image false number false missing false CamB",
            "null true none",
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

    private func pathScene(_ paths: [[String: Any]], log: MessageLog,
                           assets: WPEParityProgramAssets? = nil) throws -> ParityScriptTestScene {
        let assets = try assets ?? ParityScriptTestScene.fixedAssets(files: ["cameras/a.json": ["paths": paths]])
        return try ParityScriptTestScene([
            ["id": 1, "name": "L1", "image": "models/a.json", "size": "64 64",
             "alpha": ["value": 1, "script": "export function cameraEvent(e) { console.log('L ' + e.type); }"]],
            ["id": 2, "name": "CamA", "camera": "a", "path": "cameras/a.json",
             "fov": ["value": 50, "script": "export function cameraEvent(e) { console.log('A ' + e.type + ' ' + e.path); }"]],
            ["id": 3, "name": "CamB", "camera": "b",
             "fov": ["value": 50, "script": "export function cameraEvent(e) { console.log('B ' + e.type); }"]],
        ], assets: assets) { configuration in
            configuration.log = { _, message in log.messages.append(message) }
        }
    }

    private static var pathOptions: [String: Any] {
        ["fps": 10, "length": 1, "mode": "single"]
    }

    func testCameraEventReachesTheCameraAndItsPathItemScriptsButNotOtherLayers() throws {
        let log = MessageLog()
        let item = """
        console.log('this ' + thisObject.name + ' ' + thisLayer.name);
        export function cameraEvent(e) { console.log('P ' + e.type + ' ' + e.path); }
        """
        var scene = try pathScene([["options": Self.pathOptions, "name": "orbit", "id": 7,
                                    "visible": ["value": true, "script": item]]], log: log)
        try scene.engine.start(state: &scene.state)
        scene.engine.cameraEvent("pathstarted", camera: "2", path: (name: "orbit", id: "7"), state: &scene.state)
        scene.engine.cameraEvent("cameraactivated", camera: "3", state: &scene.state)
        XCTAssertEqual(log.messages, ["this orbit CamA", "A pathstarted orbit", "P pathstarted orbit", "B cameraactivated"])
        XCTAssertEqual(scene.engine.bindings.map(\.objectID), ["1", "2", "2", "3"])
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }

    func testPathItemScriptsWriteTheirItemFieldsOnTheCamera() throws {
        let log = MessageLog()
        var scene = try pathScene([
            ["options": Self.pathOptions, "name": "first",
             "rate": ["value": 1, "script": "export function update(value) { return value + 1; }"]],
            ["options": Self.pathOptions, "name": "second",
             "visible": ["value": true, "script": "export function update(value) { thisObject.name = 'renamed'; return false; }"]],
        ], log: log)
        try scene.engine.start(state: &scene.state)
        scene.engine.tick(dt: 0.1, state: &scene.state)
        XCTAssertEqual(scene.state.scriptField("paths.0.rate", of: "2"), .vector(SIMD4(2, 0, 0, 0)))
        XCTAssertEqual(scene.state.scriptField("paths.0.visible", of: "2"), .vector(SIMD4(1, 0, 0, 0)))
        XCTAssertEqual(scene.state.scriptField("paths.1.visible", of: "2"), .vector(.zero))
        XCTAssertEqual(scene.state.scriptField("paths.1.name", of: "2"), .string("renamed"))
        XCTAssertEqual(scene.state.scriptField("paths.1.rate", of: "2"), .vector(SIMD4(1, 0, 0, 0)))
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }

    func testPathItemScriptWritesDriveTheCameraQueue() throws {
        func item(_ x: Int, _ extra: [String: Any]) -> [String: Any] {
            ["options": Self.pathOptions, "eye": ["c0": [["frame": 0, "value": x]]]].merging(extra) { _, new in new }
        }
        let paths = [
            item(10, ["visible": ["value": true, "script": "export function update(value) { return false; }"]]),
            item(20, ["rate": ["value": 1, "script": "export function update(value) { return 2; }"]]),
        ]
        let assets = try ParityScriptTestScene.fixedAssets(files: ["cameras/a.json": ["paths": paths]])
        var scene = try pathScene(paths, log: MessageLog(), assets: assets)
        let header = try XCTUnwrap(scene.document.paritySeeds.objects.first { $0.id == "2" })
        let queue = try XCTUnwrap(WPEParityCameraQueue(header: header, assets: assets) { _, _ in 0 })
        try scene.engine.start(state: &scene.state)
        scene.engine.tick(dt: 0.025, state: &scene.state)
        let output = try XCTUnwrap(queue.advance(dt: 0.025, daytime: 0, world: matrix_identity_float4x4, orthographic: true,
                                                 active: true, state: &scene.state))
        XCTAssertEqual(output.origin.x, 20, "the path its script hid must not be selected")
        XCTAssertEqual(queue.selectedTime, 0.05, "the scripted path rate scales the item clock")
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }

    private func queueScene(_ paths: [[String: Any]], log: MessageLog,
                            scripts: (image: String, camera: String) = ("", ""))
        throws -> (scene: ParityScriptTestScene, queue: WPEParityCameraQueue) {
        let assets = try ParityScriptTestScene.fixedAssets(files: ["cameras/a.json": ["paths": paths]])
        let scene = try ParityScriptTestScene([
            ["id": 1, "name": "L1", "image": "models/a.json", "size": "64 64",
             "alpha": ["value": 1, "script": scripts.image + "\nexport function init(v) { return v; }"]],
            ["id": 2, "name": "CamA", "camera": "a", "path": "cameras/a.json",
             "fov": ["value": 50, "script": scripts.camera + "\nexport function init(v) { return v; }"]],
        ], assets: assets) { configuration in
            configuration.log = { _, message in log.messages.append(message) }
            configuration.destroyLayer = { id, state in state.removeObject(id) }
        }
        let header = try XCTUnwrap(scene.document.paritySeeds.objects.first { $0.id == "2" })
        let queue = try XCTUnwrap(WPEParityCameraQueue(header: header, assets: assets) { _, _ in 0 })
        scene.engine.pathHandler = { _, item, command, value, visible, cameraVisible, daytime in
            queue.command(command, item: item, value: value, visible: visible, cameraVisible: cameraVisible,
                          daytime: daytime)
        }
        return (scene, queue)
    }

    private static func eyePath(_ x: Int, _ extra: [String: Any] = [:]) -> [String: Any] {
        ["options": ["fps": 10, "length": 10, "mode": "single"], "eye": ["c0": [["frame": 0, "value": x]]]]
            .merging(extra) { _, new in new }
    }

    func testPathItemMethodsAndReadOnlyFieldsDriveItsQueueItem() throws {
        let item = """
        let n = 0;
        export function update(value) {
          n++;
          const o = thisObject;
          if (n === 1) {
            console.log(['ro', o.id, o.clockSource, o.fps, o.frameCount, o.duration, o.isPlaying()].join(' '));
            o.play();
          } else if (n === 2) {
            console.log('playing ' + o.isPlaying() + ' ' + o.getFrame());
            o.pause();
          } else if (n === 3) {
            console.log('paused ' + o.isPlaying() + ' ' + o.getFrame());
            o.setFrame(5);
            console.log('set ' + o.getFrame());
            o.stop();
            console.log('stopped ' + o.getFrame() + ' ' + o.isPlaying());
          }
          return value;
        }
        """
        let log = MessageLog()
        var (scene, queue) = try queueScene([
            Self.eyePath(10),
            Self.eyePath(20, ["id": 8, "visible": ["value": true, "script": item]]),
        ], log: log)
        try scene.engine.start(state: &scene.state)
        func advance() throws -> WPEParityCameraQueue.Output? {
            queue.advance(dt: 0.1, daytime: 0, world: matrix_identity_float4x4, orthographic: true, active: true,
                          state: &scene.state)
        }
        XCTAssertEqual(try advance()?.origin.x, 10)
        scene.engine.tick(dt: 0.1, state: &scene.state)
        XCTAssertEqual(try advance()?.origin.x, 20, "play() switches the queue to the path")
        XCTAssertEqual(queue.firedEvents.map(\.type), ["pathstarted"])
        scene.engine.tick(dt: 0.1, state: &scene.state)
        _ = try advance()
        scene.engine.tick(dt: 0.1, state: &scene.state)
        XCTAssertEqual(log.messages, ["ro 8 local 10 10 1 false", "playing true 1", "paused false 1", "set 5",
                                      "stopped 0 false"])
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }

    func testPathItemRateSeedsFromItsOptionsNotTheRecord() throws {
        let log = MessageLog()
        let script = "export function update(value) { console.log('rate ' + thisObject.rate); return value; }"
        var (scene, _) = try queueScene([
            Self.eyePath(10, ["options": ["fps": 10, "length": 10, "mode": "single", "rate": 2], "rate": 3,
                              "visible": ["value": true, "script": script]]),
            Self.eyePath(20, ["rate": 3, "visible": ["value": true, "script": script]]),
        ], log: log)
        try scene.engine.start(state: &scene.state)
        scene.engine.tick(dt: 0.1, state: &scene.state)
        XCTAssertEqual(log.messages, ["rate 2", "rate 1"])
    }

    func testPathItemRateSeedRejectsNonfiniteAndStringOptionRates() throws {
        let log = MessageLog()
        let script = "export function update(value) { console.log('rate ' + thisObject.rate); return value; }"
        var (scene, _) = try queueScene([
            Self.eyePath(10, ["options": ["fps": 10, "length": 10, "mode": "loop", "rate": 1e40],
                              "visible": ["value": true, "script": script]]),
            Self.eyePath(20, ["options": ["fps": 10, "length": 10, "mode": "loop", "rate": "2"],
                              "visible": ["value": true, "script": script]]),
        ], log: log)
        try scene.engine.start(state: &scene.state)
        scene.engine.tick(dt: 0.1, state: &scene.state)
        XCTAssertEqual(log.messages, ["rate 1", "rate 1"])
    }

    func testPathSetFrameIgnoresAFiniteDoubleThatOverflowsSinglePrecision() throws {
        let item = """
        let n = 0;
        export function update(value) {
          n++;
          if (n === 1) { thisObject.setFrame(4); thisObject.setFrame(1e40); console.log('frame ' + thisObject.getFrame()); }
          return value;
        }
        """
        let log = MessageLog()
        var (scene, _) = try queueScene([Self.eyePath(10, ["visible": ["value": true, "script": item]])], log: log)
        try scene.engine.start(state: &scene.state)
        scene.engine.tick(dt: 0.1, state: &scene.state)
        XCTAssertEqual(log.messages, ["frame 4"])
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }

    func testIsPlayingSeesACameraHiddenEarlierInTheSameCallback() throws {
        let item = """
        let n = 0;
        export function update(value) {
          n++;
          if (n === 1) {
            console.log('before ' + thisObject.isPlaying());
            thisLayer.visible = false;
            console.log('after ' + thisObject.isPlaying());
          }
          return value;
        }
        """
        let log = MessageLog()
        var (scene, queue) = try queueScene([Self.eyePath(10, ["visible": ["value": true, "script": item]])], log: log)
        try scene.engine.start(state: &scene.state)
        _ = queue.advance(dt: 0.1, daytime: 0, world: matrix_identity_float4x4, orthographic: true, active: true,
                          state: &scene.state)
        scene.engine.tick(dt: 0.1, state: &scene.state)
        XCTAssertEqual(log.messages, ["before true", "after false"])
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }

    func testPathFieldWritesIgnoreAReassignedBaseAndForeignReceivers() throws {
        let item = """
        export function update(value) {
          Object.getOwnPropertyDescriptor(thisObject, 'rate').set.call({ __base: 0 }, 7);
          thisObject.__base = 0;
          thisObject.rate = 3;
          return value;
        }
        """
        var (scene, _) = try queueScene([Self.eyePath(10, ["visible": ["value": true, "script": item]])], log: MessageLog())
        try scene.engine.start(state: &scene.state)
        scene.engine.tick(dt: 0.1, state: &scene.state)
        XCTAssertEqual(scene.state.scriptField("paths.0.rate", of: "2"), .vector(SIMD4(3, 0, 0, 0)))
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }

    func testARetainedPathWrapperGoesDeadWithItsCamera() throws {
        let item = "export function init(value) { globalThis.savedPath = thisObject; return value; }"
        let image = """
        let n = 0;
        export function update(value) {
          n++;
          const p = globalThis.savedPath;
          if (n === 1) {
            thisScene.destroyLayer(thisScene.getLayer('CamA'));
          } else if (n === 2) {
            p.play();
            p.setFrame(5);
            p.rate = 3;
            console.log(['dead', p.isPlaying(), p.getFrame(), p.fps, p.frameCount, p.duration, p.rate, p.id,
                         p.clockSource].join(' '));
          }
          return value;
        }
        """
        let log = MessageLog()
        var (scene, _) = try queueScene([Self.eyePath(10, ["visible": ["value": true, "script": item]])], log: log,
                                        scripts: (image: image, camera: ""))
        var commands: [WPEParityScriptEngine.PathCommand] = []
        let forward = scene.engine.pathHandler
        scene.engine.pathHandler = { id, item, command, value, visible, cameraVisible, daytime in
            commands.append(command)
            return forward?(id, item, command, value, visible, cameraVisible, daytime)
        }
        try scene.engine.start(state: &scene.state)
        scene.engine.tick(dt: 0.1, state: &scene.state)
        XCTAssertFalse(scene.state.isAlive("2"))
        scene.engine.tick(dt: 0.1, state: &scene.state)
        XCTAssertEqual(log.messages, ["dead        "])
        XCTAssertEqual(commands, [], "a removed camera's path wrapper still reached the camera queue")
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }

    func testPathEventsCarryTheScriptWrittenName() throws {
        var (scene, queue) = try queueScene([
            Self.eyePath(10, ["id": 4,
                              "name": ["value": "orbit", "script": "export function update(v) { return 'renamed'; }"]]),
        ], log: MessageLog())
        try scene.engine.start(state: &scene.state)
        scene.engine.tick(dt: 0.1, state: &scene.state)
        _ = queue.advance(dt: 0.1, daytime: 0, world: matrix_identity_float4x4, orthographic: true, active: true,
                          state: &scene.state)
        XCTAssertEqual(queue.firedEvents.first?.path, WPEParityCameraQueue.PathLabel(name: "renamed", id: "4"))
    }

    func testCompletionDisableClearsTheSelectionOfTheDisabledCameraOnly() throws {
        let assets = try ParityScriptTestScene.fixedAssets(files: ["cameras/a.json": ["paths": [
            ["options": Self.pathOptions, "eye": ["c0": [["frame": 0, "value": 10]]]],
        ]]])
        let camera: [String: Any] = ["camera": "a", "path": "cameras/a.json", "queuemode": "sequential",
                                     "repeatsequence": false, "disableaftercompletion": ["value": true]]
        var scene = try ParityScriptTestScene([
            camera.merging(["id": 2, "name": "CamA"]) { _, new in new },
            camera.merging(["id": 3, "name": "CamB"]) { _, new in new },
        ], assets: assets)
        let queues = try scene.document.paritySeeds.objects.map { header in
            try XCTUnwrap(WPEParityCameraQueue(header: header, assets: assets) { _, _ in 0 })
        }
        try scene.engine.start(state: &scene.state)
        scene.engine.activeCameraIndex = 0
        for _ in 0 ..< 2 {
            for queue in queues {
                _ = queue.advance(dt: 0.1, daytime: 0, world: matrix_identity_float4x4, orthographic: true, active: true,
                                  state: &scene.state)
            }
        }
        XCTAssertEqual(queues.map { $0.firedEvents.map(\.type) }, [["allpathscompleted"], ["allpathscompleted"]])
        queues[1].applyCompletionDisable(state: &scene.state, engine: scene.engine)
        XCTAssertEqual(scene.engine.activeCameraID, "2", "disabling another camera must keep the selection")
        queues[0].applyCompletionDisable(state: &scene.state, engine: scene.engine)
        XCTAssertFalse(scene.state.isVisible("2"))
        XCTAssertNil(scene.engine.activeCameraID, "the hidden camera stayed selected after its completion disable")
    }

    func testTimeOfDayPathStartedHandlerReadsTheTimeOfDayPublishedBeforeThePathAdvanced() throws {
        let log = MessageLog()
        let item = "export function cameraEvent(e) { console.log(e.type + ' ' + thisObject.getFrame()); }"
        var (scene, queue) = try queueScene([
            ["options": ["fps": 10, "length": 10, "mode": "timeofday"], "eye": ["c0": [["frame": 0, "value": 1]]],
             "visible": ["value": true, "script": item]],
        ], log: log)
        try scene.engine.start(state: &scene.state)
        scene.engine.publishTimeOfDay(0.5)
        _ = queue.advance(dt: 0.1, daytime: 0.5, world: matrix_identity_float4x4, orthographic: true, active: true,
                          state: &scene.state)
        for event in queue.firedEvents {
            scene.engine.cameraEvent(event.type, camera: "2", path: event.path.map { ($0.name, $0.id) }, state: &scene.state)
        }
        XCTAssertEqual(log.messages, ["pathstarted 5"], "the handler read the previous frame's time of day")
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }

    func testPathAnimationEventsReachTheCameraAndItsPathScriptsOnly() throws {
        let log = MessageLog()
        let listener = { (label: String) in
            "export function animationEvent(e, v) { console.log('\(label) ' + e.name); return v; }"
        }
        var (scene, queue) = try queueScene([
            Self.eyePath(10, ["options": ["fps": 10, "length": 10, "mode": "single",
                                          "events": [["frame": 1, "name": "hit"]]],
                              "visible": ["value": true, "script": listener("P")]]),
        ], log: log, scripts: (listener("L"), listener("C")))
        try scene.engine.start(state: &scene.state)
        _ = queue.advance(dt: 0.15, daytime: 0, world: matrix_identity_float4x4, orthographic: true, active: true,
                          state: &scene.state)
        XCTAssertEqual(queue.firedEvents.map(\.type), ["pathstarted", "animationEvent"])
        for event in queue.firedEvents {
            if let payload = event.payloadJSON {
                scene.engine.pathAnimationEvent(camera: "2", payloadJSON: payload, state: &scene.state)
            }
        }
        XCTAssertEqual(log.messages, ["C hit", "P hit"])
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }
}
