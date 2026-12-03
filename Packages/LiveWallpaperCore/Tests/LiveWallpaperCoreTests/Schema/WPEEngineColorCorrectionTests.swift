import Foundation
import Testing
@testable import LiveWallpaperCore

@Suite("WPE engine colour correction")
struct WPEEngineColorCorrectionTests {
    private let adjustedPreset: [String: WallpaperEngineProjectPropertyValue] = [
        "wec_e": .bool(true), "wec_brs": .number(50), "wec_con": .number(80),
        "wec_hue": .number(46), "wec_sa": .number(80)
    ]

    @Test("An adjusted preset maps onto the video path's own semantics")
    func adjustedMapsToSharedSemantics() throws {
        let parsed = try #require(WPEEngineColorCorrection.parse(adjustedPreset))
        // 50 is neutral, so brightness stays put. Do not inline the arithmetic into
        // `#expect`: untyped literal division there blows the type-checker budget.
        #expect(parsed.brightness == 0)
        #expect(parsed.contrast == 1.6)
        #expect(parsed.saturation == 1.6)
        #expect(parsed.hueDegrees == -14.4)
        // Control: this preset must not be mistaken for a no-op, or the renderer
        // would skip the pass and the author's look would still be lost.
        #expect(!parsed.isIdentity)
    }

    @Test("A string NaN is refused, not clamped")
    func stringNaNFallsBackToNeutral() throws {
        // `min`/`max` pass NaN straight through, and a NaN uniform makes every pixel in
        // the frame undefined.
        let parsed = try #require(WPEEngineColorCorrection.parse([
            "wec_e": .bool(true), "wec_brs": .string("NaN"), "wec_con": .string("nan"),
            "wec_hue": .number(.nan), "wec_sa": .number(50)
        ]))
        #expect(parsed.brightness.isFinite)
        #expect(parsed.contrast.isFinite)
        #expect(parsed.hueDegrees.isFinite)
        // Non-finite falls back to the neutral slider position.
        #expect(parsed.brightness == 0)
        #expect(parsed.contrast == 1)
        #expect(parsed.hueDegrees == 0)
    }
}
