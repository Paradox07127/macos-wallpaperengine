@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("PlainVideoFrameRateCompositionPolicy")
struct PlainVideoFrameRateCompositionPolicyTests {
    @Test("Explicit caps are passed to the player for source-cadence resolution")
    func explicitCapsReachPlayer() {
        #expect(PlainVideoFrameRateCompositionPolicy.compositionLimit(frameRateLimit: .fps15, screenRefreshRate: 60) == 15)
        #expect(PlainVideoFrameRateCompositionPolicy.compositionLimit(frameRateLimit: .fps30, screenRefreshRate: 60) == 30)
        #expect(PlainVideoFrameRateCompositionPolicy.compositionLimit(frameRateLimit: .fps60, screenRefreshRate: 120) == 60)
    }
}
