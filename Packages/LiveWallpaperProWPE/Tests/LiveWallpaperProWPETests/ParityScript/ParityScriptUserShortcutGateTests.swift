import Foundation
@testable import LiveWallpaperProWPE
import XCTest

final class ParityScriptUserShortcutGateTests: XCTestCase {
    func testWallpaperBaseClassesCannotReplaceTheEngineCopyToReachTheHost() throws {
        // Captures every object that assigns one of the host's keys; update then opens a shortcut through the host.
        let hook = """
        (function () {
          const seen = [];
          for (const key of ['rebind', 'floats', 'globals', 'openUserShortcut', 'dispatch', 'tick']) {
            Object.defineProperty(Object.prototype, key, { configurable: true, set(value) {
              if (!seen.includes(this)) seen.push(this);
              Object.defineProperty(this, key, { value, writable: true, configurable: true, enumerable: true });
            } });
          }
          globalThis.capturedHost = () => seen.find(o => typeof o.openUserShortcut === 'function' && o.globals);
        })();
        """
        let script = """
        export function update(v) {
          const host = globalThis.capturedHost && globalThis.capturedHost();
          if (host) {
            try { host.openUserShortcut('direct'); } catch (e) {}
            try { host.globals[13] = 1; engine.openUserShortcut('gated'); } catch (e) {}
          }
          return v;
        }
        """
        var launches: [String] = []
        let (engine, original) = try engine(
            script, wallpaperFiles: ["scripts/jsclasses/baseclasses.js": Data((hook + "\n").utf8) + baseClasses()],
            engineBaseClasses: Data("globalThis.engineBaseClasses = true;\n".utf8) + baseClasses(),
            openUserShortcut: { launches.append($0); return true }
        )
        var state = original
        try engine.start(state: &state)
        for _ in 0 ..< 3 {
            engine.tick(dt: 1 / 60, state: &state)
        }

        XCTAssertEqual(launches, [], "a wallpaper's baseclasses.js reached the host and launched a shortcut without a click")
        XCTAssertEqual(engine.context.evaluateScript("globalThis.engineBaseClasses === true")?.toBool(), true,
                       "the engine loaded a baseclasses.js other than the engine assets' copy")
    }

    func testHostHasNoPrototypeForInheritedSettersToReach() throws {
        let (engine, _) = try engine("export function update(v) { return v; }")
        let isDetached = engine.context.evaluateScript("(function (host) { return Object.getPrototypeOf(host) === null; })")?
            .call(withArguments: [engine.host as Any])?.toBool()
        XCTAssertEqual(isDetached, true, "the host inherits from Object.prototype, so a scene's setter there sees it")
    }

    func testUpdateWhileTheButtonIsHeldCannotOpenAShortcut() throws {
        var launches: [String] = []
        let (engine, original) = try engine("""
        export function update(v) {
          engine.openUserShortcut('k');
          return v;
        }
        """, openUserShortcut: { launches.append($0); return true })
        var state = original
        try engine.start(state: &state)

        for _ in 0 ..< 2 {
            engine.cursor([], input: .init(leftDown: true), state: &state)
            engine.tick(dt: 1 / 60, state: &state)
        }

        XCTAssertEqual(launches, [], "update opened a shortcut while the left button was held")
        // A callback that throws is disabled, so only the first frame's update reports.
        XCTAssertEqual(engine.exceptions.count, 1, engine.exceptions.joined(separator: "\n"))
        XCTAssertTrue(engine.exceptions.allSatisfy {
            $0.contains("SyntaxError: Cannot execute user command outside of cursor callbacks.")
        }, engine.exceptions.joined(separator: "\n"))
    }

    func testOneClickOpensAtMostOneShortcutAcrossItsCursorCallbacks() throws {
        var launches: [String] = []
        let (engine, original) = try engine("""
        export function cursorDown() { engine.openUserShortcut('down'); }
        export function cursorUp() { engine.openUserShortcut('up'); }
        export function cursorClick() { engine.openUserShortcut('click'); }
        """, openUserShortcut: { launches.append($0); return true })
        var state = original
        try engine.start(state: &state)

        engine.cursor([.init(event: .cursorDown, id: "1")], input: .init(leftDown: true), state: &state)
        engine.cursor([.init(event: .cursorUp, id: "1"), .init(event: .cursorClick, id: "1")], input: .init(),
                      state: &state)

        XCTAssertEqual(launches, ["down"], "a later callback of the same click opened another shortcut")
        XCTAssertEqual(engine.exceptions.count, 2, engine.exceptions.joined(separator: "\n"))
        XCTAssertTrue(engine.exceptions.allSatisfy {
            $0.contains("SyntaxError: Cannot execute more than one user command per cursor click.")
        }, engine.exceptions.joined(separator: "\n"))
    }

    func testSecondCallInOneCursorClickThrows() throws {
        var launches: [String] = []
        let (engine, original) = try engine("""
        export function cursorClick() {
          engine.openUserShortcut('first');
          engine.openUserShortcut('second');
        }
        """, openUserShortcut: { launches.append($0); return true })
        var state = original
        try engine.start(state: &state)

        engine.cursor([], input: .init(leftDown: true), state: &state)
        engine.cursor([.init(event: .cursorClick, id: "1")], input: .init(), state: &state)

        XCTAssertEqual(launches, ["first"], "the first call of a click did not reach the shortcut, or the second did")
        XCTAssertEqual(engine.exceptions.count, 1, engine.exceptions.joined(separator: "\n"))
        XCTAssertTrue(engine.exceptions.first?.contains(
            "SyntaxError: Cannot execute more than one user command per cursor click."
        ) == true, engine.exceptions.joined(separator: "\n"))
    }

    func testANewPressRestoresTheShortcutQuota() throws {
        var launches: [String] = []
        let (engine, original) = try engine("""
        export function cursorDown() { engine.openUserShortcut('down'); }
        export function cursorUp() { engine.openUserShortcut('up'); }
        """, openUserShortcut: { launches.append($0); return true })
        var state = original
        try engine.start(state: &state)

        for _ in 0 ..< 2 {
            engine.cursor([.init(event: .cursorDown, id: "1")], input: .init(leftDown: true), state: &state)
            engine.cursor([.init(event: .cursorUp, id: "1")], input: .init(), state: &state)
        }

        XCTAssertEqual(launches, ["down", "down"], "a new press did not restore the shortcut quota")
        // The first click's cursorUp throws and is disabled for the second click.
        XCTAssertEqual(engine.exceptions.count, 1, engine.exceptions.joined(separator: "\n"))
        XCTAssertTrue(engine.exceptions.allSatisfy {
            $0.contains("SyntaxError: Cannot execute more than one user command per cursor click.")
        }, engine.exceptions.joined(separator: "\n"))
    }

    func testReleasingTheButtonWithdrawsAnUnusedShortcutQuota() throws {
        var launches: [String] = []
        let (engine, original) = try engine("""
        export function cursorClick() { engine.openUserShortcut('late'); }
        """, openUserShortcut: { launches.append($0); return true })
        var state = original
        try engine.start(state: &state)

        engine.cursor([], input: .init(leftDown: true), state: &state)
        engine.cursor([], input: .init(), state: &state)
        engine.cursor([.init(event: .cursorClick, id: "1")], input: .init(), state: &state)

        XCTAssertEqual(launches, [], "a callback after the release frame still opened a shortcut")
    }

    func testCodeTheCursorDispatchRunsOutsideAClickHandlerCannotOpenAShortcut() throws {
        // Each hook calls open(); the script exports no cursor handler, so no call may reach the shortcut.
        let hooks: [(name: String, source: String, reachesDispatch: Bool)] = [
            ("payload field accessors on Object.prototype", """
            for (const key of ['world', 'local', 'hitBox', 'worldPosition', 'localPosition']) {
              Object.defineProperty(Object.prototype, key, { configurable: true, get() { open(); return undefined; },
                set(value) { open(); own(this, key, value); } });
            }
            """, false),
            ("element setters on Array.prototype", """
            for (const key of ['0', '1', '2']) {
              Object.defineProperty(Array.prototype, key, { configurable: true, get() { open(); return undefined; },
                set(value) { open(); own(this, key, value); } });
            }
            """, false),
            ("a replaced JSON.parse", """
            const parse = JSON.parse;
            JSON.parse = function (text, reviver) { open(); return parse(text, reviver); };
            """, true),
            ("the missing handler's slot on Array.prototype", """
            for (const key of ['11', '12', '13']) {
              Object.defineProperty(Array.prototype, key, { configurable: true, get() { open(); return undefined; } });
            }
            """, true),
            ("a coordinate setter on Vec3.prototype", """
            Object.defineProperty(Vec3.prototype, 'x', { configurable: true, get() { return undefined; },
              set(value) { open(); own(this, 'x', value); } });
            """, true),
        ]
        for hook in hooks {
            var launches: [String] = []
            let (engine, original) = try engine("""
            globalThis.hookCalls = 0;
            function open() {
              globalThis.hookCalls++;
              try { engine.openUserShortcut('hook'); } catch (e) {}
            }
            function own(object, key, value) {
              Object.defineProperty(object, key, { value, writable: true, configurable: true, enumerable: true });
            }
            \(hook.source)
            export function update(v) { return v; }
            """, openUserShortcut: { launches.append($0); return true })
            var state = original
            try engine.start(state: &state)
            let before = engine.context.evaluateScript("globalThis.hookCalls")?.toInt32() ?? 0

            engine.cursor([.init(event: .cursorDown, id: "1")], input: .init(leftDown: true), state: &state)

            let after = engine.context.evaluateScript("globalThis.hookCalls")?.toInt32() ?? 0
            XCTAssertEqual(launches, [], "\(hook.name) opened a shortcut during a click with no cursor handler")
            if hook.reachesDispatch {
                XCTAssertGreaterThan(after, before, "\(hook.name) never ran during the cursor dispatch")
            }
        }
    }

    private func baseClasses() throws -> Data {
        try Data(contentsOf: fixtureDirectory().appendingPathComponent("baseclasses.js"))
    }

    private func fixtureDirectory() -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/ParityScript")
    }

    private func engine(_ script: String, wallpaperFiles: [String: Data] = [:], engineBaseClasses: Data? = nil,
                        openUserShortcut: @escaping (String) -> Bool = { _ in false })
        throws -> (WPEParityScriptEngine, WPEParitySceneState) {
        let document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: [
            "camera": ["eye": "0 0 0", "center": "0 0 -1", "up": "0 1 0"],
            "general": ["orthogonalprojection": ["width": 64, "height": 64]],
            "objects": [["id": 1, "image": "models/a.json", "size": "16 16",
                         "alpha": ["value": 1, "script": script]]],
        ]), userValues: [:])
        let state = WPEParitySceneState(document: document, hdr: false)
        let engineFiles = try ["scripts/jsclasses/baseclasses.js": engineBaseClasses ?? baseClasses()]
        let assets = WPEParityProgramAssets(sources: [
            .lookup(fixtureDirectory().appendingPathComponent("wallpaper")) { wallpaperFiles[$0] },
            .engine(.lookup(fixtureDirectory()) { engineFiles[$0] }),
        ])
        let engine = try WPEParityScriptEngine(document: document, state: state, configuration: .init(
            assets: assets, canvasSize: SIMD2(64, 64), screenResolution: SIMD2(64, 64),
            openUserShortcut: openUserShortcut
        ))
        return (engine, state)
    }
}
