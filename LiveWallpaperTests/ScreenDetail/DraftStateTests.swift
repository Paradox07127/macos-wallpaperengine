import Foundation
import LiveWallpaperCore
import Testing
@testable import LiveWallpaper

@Suite("DraftState")
struct DraftStateTests {
    @Test("Nil config resets stale color space (C3 regression)")
    func nilConfigDropsColorSpaceResidue() {
        var config = ScreenConfiguration(
            screenID: 45,
            wallpaper: .html(source: .inline("<p>x</p>"), config: .default)
        )
        config.videoColorSpace = .rec2020HDR

        var draft = DraftState.from(
            config: config,
            fallbackHasPreviewSource: false
        )
        #expect(draft.videoColorSpace == .rec2020HDR)

        draft = .from(
            config: nil,
            fallbackHasPreviewSource: false
        )

        #expect(draft.videoColorSpace == .auto)
        #expect(draft.hasPreviewSource == false)
    }
}
