import Foundation
import LiveWallpaperProWPE
import Testing
@testable import LiveWallpaper

@Suite("TEX mip validation")
struct WPETexMipValidationTests {
    @Test("Geometry rejects duplicate, enlarged, skipped and excess tail levels",
          arguments: [[(8, 8), (8, 8)], [(8, 8), (2, 2)], [(8, 8), (4, 5)], [(1, 1), (1, 1)]])
    func malformedGeometry(sizes: [(Int, Int)]) {
        #expect(throws: WPETexMipValidation.Invalid.self) {
            try WPETexMipValidation.geometry(sizes.enumerated().map { ($0.offset, $0.element.0, $0.element.1, 1) })
        }
    }

    @Test("Sparse decode metadata is allowed but nonempty truncated BC payload is rejected")
    func sparseAndTruncated() throws {
        try WPETexMipValidation.decoded([
            .init(index: 0, width: 4, height: 4, bytes: Data(repeating: 0, count: 16)),
            .init(index: 1, width: 2, height: 2, bytes: Data())
        ], format: .bc7)
        #expect(throws: WPETexMipValidation.Invalid.self) {
            try WPETexMipValidation.decoded([
                .init(index: 0, width: 4, height: 4, bytes: Data(repeating: 0, count: 15))
            ], format: .bc7)
        }
    }
}
