import Foundation
@testable import LiveWallpaperProWPE
import Testing

@Suite("Shared numeric animation curves and camera parsing")
struct WPESceneCameraMotionTests {
    @Test("Single-sided tangents match simultaneous Windows alpha controls and hold their last frame")
    func capturedSingleSidedCurves() throws {
        let captures: [(Double, Double, Double)] = [
            (0.6471712887287138, 0.5792588591575623, 0.5334067344665527),
            (1.1332806944847105, 0.5500187873840332, 0.4856032729148865),
            (1.654940918087959, 0.5122692584991455, 0.4361492097377777),
            (2.1462675929069515, 0.472729355096817, 0.39158257842063904),
            (3.641894161701202, 0.33718639612197876, 0.2712104022502899),
            (4.206189587712288, 0.2817400097846985, 0.2348138689994812),
        ]
        for omit in [true, false] {
            for frontEnabled in [true, false] {
                var start: [String: Any] = ["frame": 0, "value": 0.6]
                var end: [String: Any] = ["frame": 90, "value": 0.2]
                if frontEnabled || !omit {
                    start["front"] = ["enabled": frontEnabled, "x": 0.50555557, "y": 0]
                }
                if !frontEnabled || !omit {
                    end["back"] = ["enabled": !frontEnabled, "x": -0.65555555, "y": 0.04]
                }
                let a = try #require(WPEValueParser.animatedValue(["value": 0.6, "animation": [
                    "c0": [start, end], "options": ["fps": 18, "length": 90, "mode": "single"],
                ]] as [String: Any]))
                for (time, front, back) in captures {
                    #expect(abs((a.scalar(at: time) ?? -1) - (frontEnabled ? front : back)) < 0.0001)
                }
                #expect(a.scalar(at: 0) == 0.6)
                #expect(a.scalar(at: 6.5) == 0.2)
            }
        }
    }

    @Test("Camera origin animation requires all three authored channels, as captured on Windows")
    func cameraOriginRequiresCompleteChannels() throws {
        for complete in [false, true] {
            var animation: [String: Any] = [
                "c0": [["frame": 0, "value": 0], ["frame": 90, "value": 80]],
                "c1": [["frame": 0, "value": 0], ["frame": 90, "value": 40]],
                "options": ["fps": 18, "length": 90, "mode": "single"],
            ]
            if complete {
                animation["c2"] = [["frame": 0, "value": 0], ["frame": 90, "value": 0]]
            }
            let doc = try WPESceneDocumentParser.parse(data: JSONSerialization.data(withJSONObject: [
                "camera": ["eye": "0 0 0", "center": "0 0 -1", "up": "0 1 0"],
                "general": ["orthogonalprojection": ["width": 256, "height": 128]],
                "objects": [["id": 3727, "camera": "default", "origin": ["value": "0 0 0", "animation": animation], "zoom": 1]],
            ]), userValues: [:])
            let motion = try #require(doc.cameraMotion)
            #expect(motion.origin == .zero)
            #expect((motion.originAnimation != nil) == complete)
            #expect(doc.authoredCameraObjects[0].sourceJSON["origin"]?["animation"] != nil)
        }
    }
}
