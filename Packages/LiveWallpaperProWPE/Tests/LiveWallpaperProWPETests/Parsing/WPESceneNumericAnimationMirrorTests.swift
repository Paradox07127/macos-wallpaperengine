import Foundation
import Testing
@testable import LiveWallpaperProWPE

/// Mirror mode: forward for the configured duration, reverse for the same
/// duration, then repeat.
@Suite("WPE scene numeric animation Mirror mode")
struct WPESceneNumericAnimationMirrorTests {
    private func linearMirror(
        length: Double = 10,
        wrapLoop: Bool = false
    ) -> WPESceneNumericAnimation {
        WPESceneNumericAnimation(
            tracks: [[
                WPESceneAnimationKeyframe(frame: 0, value: 0),
                WPESceneAnimationKeyframe(frame: length, value: 1)
            ]],
            fps: 10,
            length: length,
            mode: "mirror",
            wrapLoop: wrapLoop
        )
    }

    private func scalar(_ animation: WPESceneNumericAnimation, at time: Double) -> Double {
        animation.values(at: time, fallbacks: [-1])[0]
    }

    @Test("Mirror takes precedence over wrap-loop at runtime")
    func mirrorWithWrapLoopStillReverses() {
        let animation = linearMirror(wrapLoop: true)

        #expect(abs(scalar(animation, at: 1.25) - 0.75) < 1e-12)
        #expect(abs(scalar(animation, at: 1.75) - 0.25) < 1e-12)
    }

    @Test("A zero-length single-frame Mirror animation is stable")
    func zeroLengthSingleFrame() {
        let animation = WPESceneNumericAnimation(
            tracks: [[WPESceneAnimationKeyframe(frame: 0, value: 42)]],
            fps: 30,
            length: 0,
            mode: "mirror",
            wrapLoop: false
        )

        for time in [-10.0, 0, 0.5, 10, 1_000_000] {
            #expect(scalar(animation, at: time) == 42)
        }
    }
}

/// Tracks are positional — c0 is x, c1 is y. A broken track holds its position and
/// samples its fallback rather than collapsing the slots.
@Suite("Track positional alignment")
struct WPESceneAnimationTrackAlignmentTests {
    private func parse(_ text: String) -> WPESceneAnimatedValue? {
        let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        return object.flatMap { WPEValueParser.animatedValue($0) }
    }

    @Test("A gap in the track indices is filled, not collapsed")
    func sparseIndicesKeepPositions() throws {
        let animated = try #require(parse(#"""
        {
            "value": "1 2 3",
            "animation": {
                "c2": [
                    {"frame": 0, "value": 42},
                    {"frame": 10, "value": 42}
                ]
            }
        }
        """#))
        let values = animated.animation.values(at: 0, fallbacks: [1, 2, 3])
        #expect(values[0] == 1)
        #expect(values[1] == 2)
        #expect(values[2] == 42, "c2 drives z from slot 2, not slot 0")
    }
}
