import Foundation
@testable import LiveWallpaperProWPE
import XCTest

final class ParityScriptStateMachineLayerTests: XCTestCase {
    func testRequestTargetReadsTheTargetAndStateAndRejectsBadOptions() throws {
        let scene = try Scene(script: """
        export function init(v) {
          const l = thisLayer.getAnimationLayer(0);
          const results = [
            l.getTarget(), l.getState(), l.getAvailableTargetRequests().join(','),
            l.getAvailableTargetRequests('run').join(','), l.getAvailableTargetRequests('missing'),
            l.requestTarget('run', { policy: 'later' }), l.requestTarget('run', { blend: -1 }),
            l.requestTarget('run', { blend: 'slow' }), l.requestTarget('missing'),
            l.getTarget(), l.getState(),
            l.requestTarget('run'), l.getTarget(), l.getState(),
            l.requestTarget('idle', { policy: 'force', blend: 0 }), l.getTarget(), l.getState(),
          ];
          throw new Error(JSON.stringify(results));
        }
        """)
        try scene.start()
        XCTAssertEqual(scene.engine.exceptionCount, 1, scene.engine.exceptions.joined(separator: "\n"))
        XCTAssertEqual(scene.result, """
        ["idle","Idle","run","idle",null,false,false,false,false,"idle","Idle",true,"run","Run",true,"idle","Idle"]
        """, "\(scene.engine.exceptions)")
    }

    func testBlendParametersClampResetAndReportMissingOnes() throws {
        let scene = try Scene(script: """
        export function init(v) {
          const l = thisLayer.getAnimationLayer(0);
          const results = [l.getBlendParameter('speed'), l.setBlendParameter('speed', 9), l.getBlendParameter('speed'),
            l.setBlendParameter('speed', NaN), l.setBlendParameter('missing', 1), l.resetBlendParameter('speed'),
            l.getBlendParameter('speed'), l.setBlendParameter('speed', 3), l.resetBlendParameters(),
            l.getBlendParameter('speed'), l.resetBlendParameter('missing')];
          try { l.getBlendParameter('missing'); results.push('no error'); } catch (e) { results.push(e.message); }
          throw new Error(JSON.stringify(results));
        }
        """)
        try scene.start()
        XCTAssertEqual(scene.engine.exceptionCount, 1, scene.engine.exceptions.joined(separator: "\n"))
        XCTAssertEqual(scene.result, """
        [1,true,4,false,false,true,1,true,true,1,false,"Blend parameter does not exist on this animation layer."]
        """)
    }

    private final class Scene {
        let engine: WPEParityScriptEngine
        var state: WPEParitySceneState
        var animator: WPEParityPuppetAnimator

        var result: String? {
            engine.exceptions.first.flatMap { message in
                message.range(of: "[").map { String(message[$0.lowerBound...].prefix { $0 != "\n" }) }
            }
        }

        init(script: String) throws {
            let json: [String: Any] = [
                "camera": ["eye": "0 0 0", "center": "0 0 -1", "up": "0 1 0"],
                "general": ["orthogonalprojection": ["width": 64, "height": 64]],
                "objects": [["id": 1, "image": "models/a.json", "size": "64 64",
                             "visible": ["value": true, "script": script],
                             "animationlayers": [["id": 10, "statemachine": 5, "name": "walk"]]]],
            ]
            let document = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: json),
                                                            userValues: [:])
            state = WPEParitySceneState(document: document, hdr: false)
            let animations = [1, 2].map { id in
                let keys = (0 ... 4).map { WPEPuppetAnimKey(frame: $0, translation: .zero, euler: .zero, scale: .one) }
                return WPEPuppetAnimation(id: id, name: "a\(id)", mode: "loop", fps: 4, frameCount: 4,
                                          channels: [WPEPuppetAnimChannel(boneIndex: 0, keyframes: keys)])
            }
            let machine = WPEPuppetStateMachine(
                id: 5, name: "walk", initialTarget: 0,
                targets: [.init(id: 1, name: "idle", state: 0), .init(id: 2, name: "run", state: 1)],
                states: [
                    .init(id: 10, name: "Idle", motion: 0, speed: 1, loops: 0 ... 0, flags: 0, transitions: 0 ..< 3),
                    .init(id: 11, name: "Run", motion: 1, speed: 1, loops: 0 ... 0, flags: 0, transitions: 3 ..< 4),
                ],
                transitions: [
                    .init(id: 20, target: 1, destination: 1, blend: 0), .init(id: 21, target: 1, destination: 1, blend: 0),
                    .init(id: 22, target: -1, destination: 0, blend: 0), .init(id: 23, target: 0, destination: 0, blend: 0),
                ]
            )
            let identity = (0 ..< 16).map { Float($0 % 5 == 0 ? 1 : 0) }
            let model = WPEPuppetModel(
                version: 26, meshes: [], bones: [WPEPuppetBone(index: 0, parentIndex: nil, rawMatrix: identity)],
                animations: animations, stateMachines: [machine],
                blendParameters: [WPEPuppetBlendParameter(id: 3, name: "speed", defaultValue: 1, minimum: 0, maximum: 4)]
            )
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
            engine.animationLayerHandler = { [unowned self] id, index, command, _ in
                guard id == "1", command == .frameCount,
                      let layer = animator.layers.first(where: { $0.sceneIndex == index }) else { return nil }
                return Double(layer.animation.frameCount)
            }
        }

        func start() throws {
            try engine.start(state: &state)
        }
    }
}
