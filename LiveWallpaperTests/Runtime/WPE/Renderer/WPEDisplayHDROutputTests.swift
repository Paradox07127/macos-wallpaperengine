import CoreGraphics
@testable import LiveWallpaper
import Metal
import QuartzCore
import Testing

@Suite("WPE display HDR output")
struct WPEDisplayHDROutputTests {
    /// HDR-ness must be read from the DRAWABLE, not the defaults key: the surface
    /// refuses HDR output when no attached screen can show EDR.
    @Test("HDR output is read back from the drawable format, not from the defaults key")
    func hdrOutputIsReadFromTheDrawable() {
        #expect(WPEDisplayHDROutput.isHDROutput(drawablePixelFormat: .rgba16Float))
        #expect(WPEDisplayHDROutput.isHDROutput(drawablePixelFormat: .rgba8Unorm_srgb) == false)
        #expect(WPEDisplayHDROutput.isHDROutput(drawablePixelFormat: .bgra8Unorm) == false)
        for enabled in [true, false] {
            #expect(WPEDisplayHDROutput.isHDROutput(
                drawablePixelFormat: WPEDisplayHDROutput.drawablePixelFormat(hdrOutputEnabled: enabled)
            ) == enabled)
        }
    }

    @Test("mixed-screen output uses each target's capability; missing and invalid destinations stay SDR")
    func targetScreenDeterminesFormat() {
        let targetCapabilities: [CGFloat?] = [1, 4, nil, .nan, .infinity]
        let formats = targetCapabilities.map {
            WPEDisplayHDROutput.drawablePixelFormat(hdrOutputEnabled: WPEDisplayHDROutput.shouldRequestHDROutput(
                settingEnabled: true, targetMaximumPotentialEDR: $0
            ))
        }
        #expect(formats == [.rgba8Unorm_srgb, .rgba16Float, .rgba8Unorm_srgb, .rgba8Unorm_srgb, .rgba8Unorm_srgb])
    }

    /// The four pairings the present path can produce. Only float→8-bit is refused: the
    /// scaler does not tone map, so values past 1 would have nowhere to go.
    @Test("MetalFX accepts every format pairing except a float source into an 8-bit drawable")
    func metalFXFormatMatrix() {
        #expect(WPEMetalFXSpatialUpscaler.formatRejection(
            sourceFormat: .rgba8Unorm_srgb, drawableFormat: .rgba8Unorm_srgb
        ) == nil)
        #expect(WPEMetalFXSpatialUpscaler.formatRejection(
            sourceFormat: .rgba16Float, drawableFormat: .rgba16Float
        ) == nil)
        #expect(WPEMetalFXSpatialUpscaler.formatRejection(
            sourceFormat: .rgba8Unorm_srgb, drawableFormat: .rgba16Float
        ) == nil)
        #expect(WPEMetalFXSpatialUpscaler.formatRejection(
            sourceFormat: .rgba16Float, drawableFormat: .rgba8Unorm_srgb
        ) == .hdrInput)
    }
}
