@testable import LiveWallpaperProWPE
import XCTest

final class WPEMediaSystemTextureTests: XCTestCase {
    func testOnlyTheExactNativeNamesResolve() {
        XCTAssertEqual(WPEMediaSystemTexture(bindingName: "$mediaThumbnail"), .thumbnail)
        XCTAssertEqual(WPEMediaSystemTexture(bindingName: "$mediaPreviousThumbnail"), .previousThumbnail)
        for name in ["$MEDIATHUMBNAIL", "$mediathumbnail", "$mediaPreviousthumbnail", "$mediaThumbnail ", "mediaThumbnail"] {
            XCTAssertNil(WPEMediaSystemTexture(bindingName: name), name)
        }
    }
}
