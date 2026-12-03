#if !LITE_BUILD && DEBUG
@testable import LiveWallpaper
import LiveWallpaperProWPE
import XCTest

final class WPEParityRenderTargetUniformTests: XCTestCase {
    func testShrunkTargetReportsItsLogicalSize() {
        let id = WPEResourceID("_rt_shrunk")
        let resource = WPELogicalResource(id: id, width: 480, height: 270, lifetime: .pooled)
        let texture = WPEParityFrameDrawPlanner.renderTargetUniformTexture(resource, logicalSizes: [id: SIMD2(960, 540)])
        XCTAssertEqual([texture.textureWidth, texture.textureHeight, texture.imageWidth, texture.imageHeight],
                       [960, 540, 960, 540])
    }
}
#endif
