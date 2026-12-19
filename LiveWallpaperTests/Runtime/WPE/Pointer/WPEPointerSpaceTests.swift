#if !LITE_BUILD
import CoreGraphics
@testable import LiveWallpaper
import simd
import Testing

/// The pointer arrives normalised to the drawable, but the scene is cropped or inset by
/// `present` whenever the aspect ratios differ. Numbers below are measured: a 1920×1080
/// scene on this machine's 1728×1117 built-in display.
@Suite("WPE pointer space")
struct WPEPointerSpaceTests {
    private static let sceneW = 1920
    private static let sceneH = 1080
    private static let builtInW = 1728
    private static let builtInH = 1117

    private func uniforms(_ mode: WPEPresentFitMode, target: (Int, Int)) -> WPEPresentUniforms {
        WPEPresentUniforms.make(
            fitMode: mode,
            sourceWidth: Self.sceneW,
            sourceHeight: Self.sceneH,
            targetWidth: target.0,
            targetHeight: target.1
        )
    }

    /// uvScale.x = 0.8702, uvOffset.x = 0.0649 for this pair, so the edges move inward
    /// by 125 scene pixels and the error grows linearly from the centre.
    @Test("cover on the built-in display pulls the edges in by the cropped amount")
    func coverCropsTheEdges() throws {
        let u = uniforms(.cover, target: (Self.builtInW, Self.builtInH))
        let left = try #require(u.scenePointer(fromDrawablePointer: SIMD2(0.0, 0.5)))
        let right = try #require(u.scenePointer(fromDrawablePointer: SIMD2(1.0, 0.5)))
        #expect(abs(left.x * Double(Self.sceneW) - 125) < 2)
        #expect(abs(right.x * Double(Self.sceneW) - 1795) < 2)
        // The uncropped axis must not move.
        #expect(abs(left.y - 0.5) < 0.0005)
    }

    @Test("a mouse off the view keeps its real position beyond the scene bounds")
    func offViewPointerKeepsItsPosition() throws {
        let view = CGRect(x: 100, y: 100, width: 200, height: 100)
        let geometry = WPEPointerMailbox.Geometry(viewFrameInScreen: view)
        let drawable = try #require(WPEPointerMailbox.unboundedPointer(forScreenLocation: CGPoint(x: 50, y: 250), geometry: geometry))
        #expect(drawable == SIMD2(-0.25, -0.5))
        #expect(WPEPointerMailbox.unboundedPointer(forScreenLocation: CGPoint(x: -.greatestFiniteMagnitude, y: 0), geometry: geometry) == nil)
        let scene = try #require(uniforms(.stretch, target: (Self.sceneW, Self.sceneH)).unboundedScenePointer(fromDrawablePointer: drawable))
        #expect(abs(scene.x + 0.25) < 1e-6 && abs(scene.y + 0.5) < 1e-6)
    }

    @Test("a spanned display without interaction gives no pointer; a mirror display maps against its own frame")
    func offPicturePointerRespectsSpanAndMirror() {
        let span = WPEPointerMailbox.Geometry(viewFrameInScreen: CGRect(x: 0, y: 0, width: 400, height: 100),
                                              interactiveFrames: [CGRect(x: 0, y: 0, width: 200, height: 100)])
        #expect(WPEPointerMailbox.unboundedPointer(forScreenLocation: CGPoint(x: 300, y: 50), geometry: span) == nil,
                "a display with mouse interaction off still steered the cursor")
        #expect(WPEPointerMailbox.unboundedPointer(forScreenLocation: CGPoint(x: 500, y: 50), geometry: span) == SIMD2(1.25, 0.5))
        let mirror = WPEPointerMailbox.Geometry(viewFrameInScreen: CGRect(x: 0, y: 0, width: 200, height: 100),
                                                mirrorFrames: [CGRect(x: 0, y: 0, width: 200, height: 100),
                                                               CGRect(x: 1000, y: 0, width: 400, height: 200)])
        #expect(WPEPointerMailbox.unboundedPointer(forScreenLocation: CGPoint(x: 1100, y: 100), geometry: mirror) == SIMD2(0.25, 0.5),
                "a mirror display's margin jumped by its desktop offset")
    }

    @Test("contain reports a pointer on the letterbox margin as outside the scene")
    func containRejectsTheMargin() {
        let u = uniforms(.contain, target: (Self.builtInW, Self.builtInH))
        // Scene is wider than the display, so `contain` bars run along the top/bottom.
        #expect(u.scenePointer(fromDrawablePointer: SIMD2(0.5, 0.01)) == nil)
        #expect(u.scenePointer(fromDrawablePointer: SIMD2(0.5, 0.5)) != nil)
    }
}
#endif
