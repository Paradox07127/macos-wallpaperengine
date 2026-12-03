import CoreGraphics
@testable import LiveWallpaper
import Testing

@Suite("WPE MetalFX upscale plan")
struct WPEMetalUpscalePlanTests {
    private static let hd = CGSize(width: 1920, height: 1080)
    private static let uhd = CGSize(width: 3840, height: 2160)

    private static func plan(
        canvas: CGSize = hd,
        drawable: CGSize = uhd,
        fitMode: WPEPresentFitMode = .cover,
        isHDR: Bool = false,
        hdrOutputEnabled: Bool = false,
        renderScale: Double = 0.75,
        deviceSupports: Bool = true
    ) -> WPEMetalUpscalePlan {
        WPEMetalUpscalePlan.make(
            worldCanvas: canvas,
            drawableSize: drawable,
            fitMode: fitMode,
            isHDR: isHDR,
            hdrOutputEnabled: hdrOutputEnabled,
            renderScale: renderScale,
            deviceSupportsScaler: deviceSupports
        )
    }

    @Test("A sizeless drawable is its own verdict, and re-planning revives it")
    func drawableUnknownThenReplan() {
        let atLoad = Self.plan(canvas: Self.uhd, drawable: .zero)
        #expect(atLoad.verdict == .drawableUnknown)
        #expect(atLoad.renderPixelScale == 1.0)

        let revived = atLoad.adopting(Self.plan(canvas: Self.uhd, drawable: Self.uhd))
        #expect(revived.verdict == .active)
        #expect(revived.renderPixelScale == 0.75)
    }

    @Test("Degenerate sizes fall back to inactive instead of trapping")
    func degenerateSizes() {
        #expect(Self.plan(canvas: .zero).isActive == false)
        #expect(Self.plan(drawable: .zero).isActive == false)
    }

    // MARK: - The display clamp is independent of MetalFX

    @Test("An oversized canvas is clamped to the display even with MetalFX off")
    func oversizedCanvasClampsWithoutMetalFX() {
        let eightK = CGSize(width: 7680, height: 4320)
        let plan = Self.plan(canvas: eightK, drawable: Self.uhd, renderScale: 1.0)
        #expect(plan.isActive == false, "MetalFX is off; this is not an upscale")
        #expect(plan.displayFitScale == 0.5)
        #expect(plan.renderPixelScale == 0.5)
        let pixels = WPEMetalFXSpatialUpscaler.scaledCanvasSize(
            eightK, pixelScale: plan.renderPixelScale
        )
        #expect(pixels == Self.uhd)
    }

    /// Cover crops, so the visible part is scaled by the LARGER axis ratio. Clamping on the
    /// smaller one would under-sample whatever survives the crop.
    @Test("Cover clamps on the axis that fills the drawable")
    func coverClampsOnTheFillingAxis() {
        // 16:9 canvas on a 16:10 drawable: height fills, width overflows and is cropped.
        let canvas = CGSize(width: 7680, height: 4320)
        let drawable = CGSize(width: 3840, height: 2400)
        let cover = Self.plan(canvas: canvas, drawable: drawable, fitMode: .cover, renderScale: 1.0)
        #expect(cover.displayFitScale == 2400.0 / 4320.0)
        // Contain letterboxes instead, so the smaller ratio is the honest one there.
        let contain = Self.plan(canvas: canvas, drawable: drawable, fitMode: .contain, renderScale: 1.0)
        #expect(contain.displayFitScale == 3840.0 / 7680.0)
    }

    @Test("A decline only sticks when it came from the planned drawable")
    func declineNeedsMatchingDrawable() {
        let plan = Self.plan(canvas: Self.uhd, drawable: Self.uhd)
        #expect(plan.declineIsConclusive(forDrawableSize: Self.uhd))
        // A display reconfiguration can land a frame on a new drawable before
        // the geometry callback arrives; that refusal says nothing about this plan.
        #expect(plan.declineIsConclusive(forDrawableSize: Self.hd) == false)
    }
}
