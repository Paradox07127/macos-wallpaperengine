import Foundation
@testable import LiveWallpaperProWPE
import XCTest

final class ParityScriptDynamicAnimationLayerTests: XCTestCase {
    func testPlaySingleAnimationPlaysOnceThenRemovesItself() throws {
        let scene = try Scene(script: """
        let single;
        export function init(v) {
          single = thisLayer.playSingleAnimation('a8');
          single.addEndedCallback(() => { thisLayer.alpha = thisLayer.alpha + 1; });
          thisLayer.brightness = thisLayer.getAnimationLayerCount();
          return v;
        }
        export function update(v) {
          thisLayer.color = new Vec3(thisLayer.getAnimationLayerCount(), single.isPlaying() === undefined ? 1 : 0, 0);
          return v;
        }
        """)
        try scene.start()
        XCTAssertEqual(scene.state.object("1")?.brightness, 2)
        XCTAssertEqual(scene.animator.layers.count, 2)
        scene.run(seconds: 2)
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
        XCTAssertEqual(scene.animator.layers.map(\.name), ["idle"], "the single animation was not removed")
        XCTAssertEqual(scene.state.object("1")?.alpha, 2, "the ended callback did not fire exactly once")
        XCTAssertEqual(scene.state.object("1")?.color, SIMD3(1, 1, 0))
    }

    func testEndedCallbackFiresOnEveryLoop() throws {
        let scene = try Scene(script: """
        export function init(v) {
          thisLayer.getAnimationLayer('idle').addEndedCallback(() => { thisLayer.alpha = thisLayer.alpha + 1; });
          return v;
        }
        """)
        try scene.start()
        scene.run(seconds: 3.5)
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
        XCTAssertEqual(scene.state.object("1")?.alpha, 4)
    }

    func testEnumeratingInsideAnEndedCallbackKeepsTheOtherFinishedSingleCallbacks() throws {
        let scene = try Scene(script: """
        export function init(v) {
          const a = thisLayer.playSingleAnimation('a8', { name: 'a' });
          const b = thisLayer.playSingleAnimation('a8', { name: 'b' });
          a.addEndedCallback(() => { thisLayer.brightness = thisLayer.getAnimationLayerCount(); thisLayer.alpha += 1; });
          b.addEndedCallback(() => { thisLayer.alpha += 10; });
          return v;
        }
        """)
        try scene.start()
        scene.run(seconds: 1.5)
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
        XCTAssertEqual(scene.state.object("1")?.brightness, 1)
        XCTAssertEqual(scene.state.object("1")?.alpha, 12, "a single that ended in the same frame lost its ended callback")
    }

    func testAutosortedLayerTakesItsPuppetPositionInTheScriptList() throws {
        let scene = try Scene(script: """
        export function init(v) {
          thisLayer.createAnimationLayer('a7', { name: 'add', additive: true });
          const sorted = thisLayer.createAnimationLayer('a8', { name: 'sorted', autosort: true });
          const names = [0, 1, 2].map(i => thisLayer.getAnimationLayer(i).name).join(',');
          if (names !== 'idle,sorted,add' || thisLayer.getAnimationLayer(1) !== sorted) throw new Error(names);
          return v;
        }
        """)
        try scene.start()
        XCTAssertEqual(scene.animator.layers.map(\.name), ["idle", "sorted", "add"])
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
    }

    func testLoopEndedCallbackFiresWhenOneStepPassesTheEnd() throws {
        let scene = try Scene(script: """
        export function init(v) {
          thisLayer.getAnimationLayer('idle').addEndedCallback(() => { thisLayer.alpha = thisLayer.alpha + 1; });
          return v;
        }
        """)
        try scene.start()
        scene.step(dt: 0.25)
        scene.step(dt: 1)
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
        XCTAssertEqual(scene.state.object("1")?.alpha, 2, "a loop that wrapped past its start position did not end")
    }

    func testReverseLoopEndedCallbackFiresOncePerCycle() throws {
        let scene = try Scene(script: """
        export function init(v) {
          thisLayer.createAnimationLayer('a8', { name: 'back', rate: -1 })
            .addEndedCallback(() => { thisLayer.alpha = thisLayer.alpha + 1; });
          return v;
        }
        """)
        try scene.start()
        scene.run(seconds: 3.5)
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
        let ended = try XCTUnwrap(scene.state.object("1")?.alpha) - 1
        XCTAssertTrue((3 ... 4).contains(ended), "a reverse loop ended \(ended) times in 3.5 cycles")
    }

    func testDestroyingLayersInsideAnEndedCallback() throws {
        let scene = try Scene(script: """
        export function init(v) {
          const a = thisLayer.createAnimationLayer('a8', { name: 'x' });
          const b = thisLayer.createAnimationLayer({ animation: 8, name: 'y' });
          a.addEndedCallback(() => {
            thisLayer.alpha = thisLayer.alpha + 1;
            thisLayer.destroyAnimationLayer(b);
            thisLayer.destroyAnimationLayer('x');
          });
          b.addEndedCallback(() => { thisLayer.alpha = thisLayer.alpha + 10; });
          return v;
        }
        """)
        try scene.start()
        XCTAssertEqual(scene.animator.layers.count, 3)
        scene.run(seconds: 2.5)
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
        XCTAssertEqual(scene.state.object("1")?.alpha, 2)
        XCTAssertEqual(scene.animator.layers.map(\.name), ["idle"])
    }

    func testCreateFindAndDestroyByEveryKey() throws {
        let scene = try Scene(script: """
        export function init(v) {
          const l = thisLayer;
          const x = l.createAnimationLayer('a7', { name: 'x', rate: 2 });
          const ok = l.createAnimationLayer('missing') === null && l.getAnimationLayerCount() === 2
            && l.getAnimationLayer('x') === x && l.getAnimationLayer(1) === x && x.name === 'x' && x.rate === 2
            && x.frameCount === 360 && l.destroyAnimationLayer('nope') === false && l.destroyAnimationLayer(5) === false
            && l.destroyAnimationLayer(x) === true && x.frameCount === undefined && l.destroyAnimationLayer(x) === false
            && l.destroyAnimationLayer(0) === true && l.getAnimationLayerCount() === 0;
          if (ok) l.alpha = 0.5;
          return v;
        }
        """)
        try scene.start()
        XCTAssertEqual(scene.engine.exceptionCount, 0, scene.engine.exceptions.joined(separator: "\n"))
        XCTAssertEqual(scene.state.object("1")?.alpha, 0.5)
        XCTAssertTrue(scene.animator.layers.isEmpty)
    }

    func testConfigBlendsInAndOutAndFieldsWriteThePuppet() throws {
        let scene = try Scene(script: """
        export function init(v) {
          const l = thisLayer.createAnimationLayer('a8', { name: 'in', blendin: true, blendtime: 0.25 });
          thisLayer.playSingleAnimation({ animation: 8, name: 'out' }, { blendout: true, blendtime: 0.25 });
          l.blend = 0.5;
          thisLayer.getAnimationLayer(2).visible = false;
          return v;
        }
        """)
        try scene.start()
        scene.animator.advance(dt: 0.1)
        let blendIn = try XCTUnwrap(scene.animator.layers.first { $0.name == "in" })
        XCTAssertEqual(blendIn.weight, 0.5 * 0.4, accuracy: 1e-4)
        XCTAssertEqual(scene.animator.layers.first { $0.name == "out" }?.time, 0, "a script-hidden layer still advanced")
        _ = scene.animator.updateLayer(at: 2, enabled: true)
        scene.animator.advance(dt: 0.9)
        let blendOut = try XCTUnwrap(scene.animator.layers.first { $0.name == "out" })
        XCTAssertEqual(blendOut.weight, 0.4, accuracy: 1e-3)
    }

    private final class Scene {
        let engine: WPEParityScriptEngine
        var state: WPEParitySceneState
        var animator: WPEParityPuppetAnimator

        init(script: String) throws {
            let json: [String: Any] = [
                "camera": ["eye": "0 0 0", "center": "0 0 -1", "up": "0 1 0"],
                "general": ["orthogonalprojection": ["width": 64, "height": 64]],
                "objects": [["id": 1, "image": "models/a.json", "size": "64 64", "alpha": 1,
                             "visible": ["value": true, "script": script],
                             "animationlayers": [["id": 10, "animation": 8, "name": "idle"]]]],
            ]
            let document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: json),
                                                            userValues: [:])
            state = WPEParitySceneState(document: document, hdr: false)
            let animations = [(7, 360), (8, 30)].map { id, frameCount in
                let keys = (0 ... frameCount).map {
                    WPEPuppetAnimKey(frame: $0, translation: .zero, euler: .zero, scale: SIMD3(1, 1, 1))
                }
                return WPEPuppetAnimation(id: id, name: "a\(id)", mode: "loop", fps: 30, frameCount: frameCount,
                                          channels: [WPEPuppetAnimChannel(boneIndex: 0, keyframes: keys)])
            }
            let identity = (0 ..< 16).map { Float($0 % 5 == 0 ? 1 : 0) }
            let model = WPEPuppetModel(version: 23, meshes: [],
                                       bones: [WPEPuppetBone(index: 0, parentIndex: nil, rawMatrix: identity)],
                                       animations: animations)
            animator = WPEParityPuppetAnimator(model: model, layers: document.imageObjects[0].animationLayers)
            let assets = try ParityScriptTestScene.fixedAssets()
            engine = try WPEParityScriptEngine(document: document, state: state, configuration: .init(
                assets: assets, canvasSize: SIMD2(64, 64), screenResolution: SIMD2(64, 64)
            ))
            engine.puppetHandler = { [unowned self] id, body in
                guard id == "1" else { return false }
                body(&animator)
                return true
            }
            engine.animationLayerHandler = { [unowned self] id, index, command, value in
                guard id == "1", let layer = animator.layers.first(where: { $0.sceneIndex == index }) else { return nil }
                switch command {
                case .play: animator.controlLayer(at: index, action: .play)
                case .pause: animator.controlLayer(at: index, action: .pause)
                case .stop: animator.controlLayer(at: index, action: .stop)
                case .setFrame: animator.controlLayer(at: index, action: .setFrame(Float(value)))
                case .isPlaying: return layer.isPlaying ? 1 : 0
                case .getFrame: return Double(layer.frame)
                case .fps: return Double(layer.fps)
                case .frameCount: return Double(layer.animation.frameCount)
                case .duration: return Double(layer.duration)
                default: return nil
                }
                return 0
            }
        }

        func start() throws {
            try engine.start(state: &state)
        }

        func run(seconds: Double) {
            for _ in 0 ..< Int((seconds * 30).rounded()) {
                step(dt: 1.0 / 30)
            }
        }

        func step(dt: Double) {
            animator.advance(dt: dt)
            engine.animationLayersEnded(animator.endedLayers.map { (objectID: "1", index: $0) }, state: &state)
            engine.tick(dt: Float(dt), state: &state)
        }
    }
}
