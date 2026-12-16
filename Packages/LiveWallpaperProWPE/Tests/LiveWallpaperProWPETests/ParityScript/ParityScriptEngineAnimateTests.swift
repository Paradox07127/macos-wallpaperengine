import Foundation
@testable import LiveWallpaperProWPE
import XCTest

final class ParityScriptEngineAnimateTests: XCTestCase {
    private final class MessageLog {
        var messages: [String] = []
    }

    private func scene(_ script: String, log: MessageLog,
                       configure: (inout WPEParityScriptEngine.Configuration) -> Void = { _ in }) throws -> ParityScriptTestScene {
        try ParityScriptTestScene([
            ["id": 1, "name": "L1", "image": "models/a.json", "size": "64 64", "alpha": ["value": 1, "script": script]],
            ["id": 2, "name": "L2", "image": "models/b.json", "size": "64 64"],
        ]) { configuration in
            configuration.log = { _, message in log.messages.append(message) }
            configure(&configuration)
        }
    }

    private func frames(_ log: MessageLog) throws -> [[Double]] {
        try log.messages.filter { $0.hasPrefix("[") }.map { message in
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data(message.utf8)) as? [Double])
        }
    }

    func testEveryRejectedCallThrowsTheNativeTypeError() throws {
        let script = """
        const o = { v: 0 };
        const fail = (label, thunk) => {
          try { thunk(); console.log(label + ' passed'); } catch (e) { console.log(label + ' ' + e.name + ': ' + e.message); }
        };
        fail('scope', () => engine.animate(o, 'v', 1, { seconds: 1 }));
        export function init(value) {
          const nested = { v: new Vec3(1, 2, 3) };
          const handle = engine.animate(o, 'v', 0, 1, { seconds: 1 });
          const calls = [
            () => engine.animate(o, 'v', 1),
            () => engine.animate(o, 'v', 0, 1, 2, { seconds: 1 }),
            () => engine.animate(o, 'v', 1, 5),
            () => engine.animate(1, 'v', 1, { seconds: 1 }),
            () => engine.animate(o, 5, 1, { seconds: 1 }),
            () => engine.animate(Object.freeze({ v: 0 }), 'v', 1, { seconds: 1 }),
            () => engine.animate(thisLayer, 'visible', 1, { seconds: 1 }),
            () => engine.animate(thisLayer, 'bogus', 1, { seconds: 1 }),
            () => engine.animate(o, 'v', 1, {}),
            () => engine.animate(o, 'v', 1, { seconds: -1 }),
            () => engine.animate(o, 'v', 1, { milliseconds: NaN }),
            () => engine.animate(o, 'v', 1, { duration: '1' }),
            () => engine.animate(o, 'v', 1, { seconds: 1, delayseconds: -1 }),
            () => engine.animate(o, 'v', 1, { seconds: 1, onComplete: 5 }),
            () => engine.animate(o, 'v', 1, { seconds: 1, onCancelled: 'x' }),
            () => engine.animate(o, 'v', 1, { seconds: 1, easing: 'bounce' }),
            () => engine.animate(o, 'v', 1, { seconds: 1, easing: 3 }),
            () => engine.animate(o, 'v', Infinity, { seconds: 1 }),
            () => engine.animate(o, 'v', 'x', { seconds: 1 }),
            () => engine.animate(o, 'v', { x: 1, y: 2 }, { seconds: 1 }),
            () => engine.animate(o, 'v', new Vec2(1, NaN), { seconds: 1 }),
            () => engine.animate(o, 'v', new Vec2(0, 0), 1, { seconds: 1 }),
            () => engine.animate(nested, 'v', 1, { seconds: 1 }),
            () => engine.animate(thisLayer, 'origin', 1, { seconds: 1 }),
            () => engine.animate(thisLayer, 'origin', 1, 2, { seconds: 1 }),
            () => handle.then(),
            () => handle.then(1),
            () => handle.then(() => {}, () => {})
          ];
          calls.forEach((call, index) => fail(String(index), call));
          return value;
        }
        """
        let log = MessageLog()
        var scene = try scene(script, log: log)
        try scene.engine.start(state: &scene.state)
        let usage = "engine.animate requires a target and property, or getter and setter, followed by [from,] to and options."
        let target = "engine.animate requires an object and property name, or getter and setter functions."
        let duration = "Animation duration must be a finite, nonnegative number."
        let easing = "Animation easing must be linear, easeIn, easeOut or easeInOut."
        let kind = "Animation values must be numbers or Vec2, Vec3 or Vec4 objects."
        let same = "Animation endpoints must have the same numeric or vector type."
        let then = "Animation then requires one callback function."
        let expected = [
            "scope TypeError: engine.animate must be called from a running script event or callback.",
            "0 TypeError: \(usage)", "1 TypeError: \(usage)", "2 TypeError: \(usage)",
            "3 TypeError: \(target)", "4 TypeError: \(target)",
            "5 TypeError: The animation property is not writable.",
            "6 TypeError: The animation target must be a writable property.",
            "7 TypeError: The animation target must be a writable property.",
            "8 TypeError: Animation options require milliseconds, seconds or duration.",
            "9 TypeError: \(duration)", "10 TypeError: \(duration)", "11 TypeError: \(duration)",
            "12 TypeError: Animation delay must be a finite, nonnegative number.",
            "13 TypeError: Animation callbacks must be functions.", "14 TypeError: Animation callbacks must be functions.",
            "15 TypeError: \(easing)", "16 TypeError: \(easing)",
            "17 TypeError: Animation values must be finite.", "18 TypeError: \(kind)", "19 TypeError: \(kind)",
            "20 TypeError: Animation vector components must be finite numbers.",
            "21 TypeError: \(same)", "22 TypeError: \(same)", "23 TypeError: \(same)",
            "24 TypeError: Animation endpoints must match the target property's numeric or vector type.",
            "25 TypeError: \(then)", "26 TypeError: \(then)", "27 TypeError: \(then)",
        ]
        XCTAssertEqual(log.messages, expected)
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }

    func testADestroyedLayerIsNoLongerAnAnimationTarget() throws {
        let script = """
        let saved;
        export function init(value) { saved = thisScene.getLayer('L2'); thisScene.destroyLayer(saved); return value; }
        export function update(value) {
          try { engine.animate(saved, 'alpha', 0, { seconds: 1 }); } catch (e) { console.log(e.name + ': ' + e.message); }
          return value;
        }
        """
        let log = MessageLog()
        var scene = try scene(script, log: log) { configuration in
            configuration.destroyLayer = { id, state in state.removeObject(id) }
        }
        try scene.engine.start(state: &scene.state)
        scene.engine.tick(dt: 0.1, state: &scene.state)
        scene.engine.tick(dt: 0.1, state: &scene.state)
        XCTAssertEqual(log.messages.last, "TypeError: The animation target no longer exists.")
    }

    func testEachEasingCurveStepsBeforeTheUpdateEvent() throws {
        let script = """
        const curves = ['linear', 'easeIn', 'easeOut', 'easeInOut'].map(easing => ({ easing, v: -1 }));
        export function init(value) {
          for (const c of curves) engine.animate(c, 'v', 0, 10, { milliseconds: 1000, easing: c.easing });
          return value;
        }
        export function update(value) { console.log(JSON.stringify(curves.map(c => c.v))); return value; }
        """
        let log = MessageLog()
        var scene = try scene(script, log: log)
        try scene.engine.start(state: &scene.state)
        for _ in 0 ..< 6 {
            scene.engine.tick(dt: 0.25, state: &scene.state)
        }
        XCTAssertEqual(try frames(log), [
            [0, 0, 0, 0],
            [2.5, 0.625, 4.375, 1.25],
            [5, 2.5, 7.5, 5],
            [7.5, 5.625, 9.375, 8.75],
            [10, 10, 10, 10],
            [10, 10, 10, 10],
        ])
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }

    func testFromIsReadWhenTheDelayEnds() throws {
        let script = """
        const delayed = { v: 1 }, immediate = { v: 1 };
        let frame = 0;
        export function init(value) {
          engine.animate(delayed, 'v', 5, { seconds: 4, delaymilliseconds: 500 });
          engine.animate(immediate, 'v', 5, { duration: 1000 });
          immediate.v = 3;
          return value;
        }
        export function update(value) {
          console.log(JSON.stringify([delayed.v, immediate.v]));
          if (++frame === 1) delayed.v = 4;
          return value;
        }
        """
        let log = MessageLog()
        var scene = try scene(script, log: log)
        try scene.engine.start(state: &scene.state)
        for _ in 0 ..< 5 {
            scene.engine.tick(dt: 0.25, state: &scene.state)
        }
        XCTAssertEqual(try frames(log), [[1, 3], [4, 2], [4, 3], [4.0625, 4], [4.125, 5]])
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }

    func testANewAnimationCancelsTheOneOnTheSameTargetOrAccessorPair() throws {
        let script = """
        const o = { v: 0 };
        let x = 0;
        const get = () => x, set = v => { x = v; }, other = v => {};
        export function init(value) {
          const first = engine.animate(o, 'v', 0, 10, { seconds: 1, onCancelled() { console.log('first cancelled'); } });
          const second = engine.animate(o, 'v', 100, 200, { seconds: 1 });
          const pair = engine.animate(get, set, 0, 1, { seconds: 1, onCancelled() { console.log('pair cancelled'); } });
          const kept = engine.animate(get, other, 0, 1, { seconds: 1, onCancelled() { console.log('kept cancelled'); } });
          engine.animate(get, set, 0, 1, { seconds: 1 });
          console.log('cancel ' + [first(), second(), second(), pair(), kept()].join(' ') + ' v=' + o.v);
          return value;
        }
        export function update(value) { console.log('update'); return value; }
        """
        let log = MessageLog()
        var scene = try scene(script, log: log)
        try scene.engine.start(state: &scene.state)
        scene.engine.tick(dt: 0.25, state: &scene.state)
        XCTAssertEqual(log.messages, ["cancel false true false false true v=100", "first cancelled", "pair cancelled",
                                      "kept cancelled", "update"])
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }

    func testCompletionCallbacksRunInOrderAfterEveryAnimationStepped() throws {
        let script = """
        const a = { v: 0 }, b = { v: 0 }, c = { v: 0 };
        let handle;
        export function init(value) {
          handle = engine.animate(a, 'v', 0, 1, { seconds: 0.25,
            onComplete() { console.log('a complete b=' + b.v); },
            onCancelled() { console.log('a cancelled'); } });
          const chained = handle.then(() => console.log('a then 1')).then(() => console.log('a then 2'));
          console.log('same handle ' + (chained === handle));
          engine.animate(b, 'v', 0, 1, { seconds: 0.25, onComplete() { console.log('b complete'); } });
          const cancelled = engine.animate(c, 'v', 0, 1, { seconds: 1, onComplete() { console.log('c complete'); } });
          cancelled();
          cancelled.then(() => console.log('c then'));
          return value;
        }
        let frame = 0;
        export function update(value) {
          console.log('update ' + ++frame);
          if (frame === 3) {
            console.log('late ' + handle());
            handle.then(() => console.log('late then'));
            console.log('after late then');
          }
          return value;
        }
        """
        let log = MessageLog()
        var scene = try scene(script, log: log)
        try scene.engine.start(state: &scene.state)
        for _ in 0 ..< 3 {
            scene.engine.tick(dt: 0.25, state: &scene.state)
        }
        XCTAssertEqual(log.messages, [
            "same handle true", "update 1", "a complete b=1", "a then 1", "a then 2", "b complete", "update 2",
            "update 3", "late false", "late then", "after late then",
        ])
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }

    func testAnInstantAnimationIsNotHeldBackInItsFirstFrame() throws {
        let script = """
        const instant = { v: new Vec2(0, 0) }, timed = { v: 0 };
        export function init(value) {
          engine.animate(instant, 'v', new Vec2(3, 4), { seconds: 0,
            onComplete() { console.log('done ' + (instant.v instanceof Vec2)); } });
          engine.animate(timed, 'v', 1, 2, { seconds: 0 });
          return value;
        }
        export function update(value) {
          console.log('update ' + instant.v.x + ',' + instant.v.y + ' ' + timed.v);
          return value;
        }
        """
        let log = MessageLog()
        var scene = try scene(script, log: log)
        try scene.engine.start(state: &scene.state)
        scene.engine.tick(dt: 0.25, state: &scene.state)
        scene.engine.tick(dt: 0.25, state: &scene.state)
        XCTAssertEqual(log.messages, ["done true", "update 3,4 1", "update 3,4 2"])
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }

    func testAnimatingALayerPropertyWritesTheNativeField() throws {
        let script = """
        export function init(value) {
          engine.animate(thisLayer, 'origin', new Vec3(0, 0, 0), new Vec3(4, 8, 12), { seconds: 0.5 });
          engine.animate(thisLayer, 'angles', new Vec3(0, 90, 0), { seconds: 0.5 });
          return value;
        }
        """
        let log = MessageLog()
        var scene = try scene(script, log: log)
        try scene.engine.start(state: &scene.state)
        XCTAssertEqual(scene.state.object("1")?.origin, .zero)
        scene.engine.tick(dt: 0.25, state: &scene.state)
        scene.engine.tick(dt: 0.25, state: &scene.state)
        XCTAssertEqual(scene.state.object("1")?.origin, SIMD3(2, 4, 6))
        scene.engine.tick(dt: 0.25, state: &scene.state)
        XCTAssertEqual(scene.state.object("1")?.origin, SIMD3(4, 8, 12))
        XCTAssertEqual(try XCTUnwrap(scene.state.object("1")?.angles.y), .pi / 2, accuracy: 0.00001)
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }
}
