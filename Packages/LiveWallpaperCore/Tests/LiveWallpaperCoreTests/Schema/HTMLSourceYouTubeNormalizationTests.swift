import Foundation
@testable import LiveWallpaperCore
import Testing

@Suite("HTMLSource YouTube normalization")
struct HTMLSourceYouTubeNormalizationTests {
    @Test("A youtu.be link keeps its video ID when trailing path segments follow it")
    func shortLinkUsesTheFirstPathSegment() throws {
        let plain = try HTMLSource.normalizingForWallpaper(#require(URL(string: "https://youtu.be/dQw4w9WgXcQ")))
        #expect(plain.absoluteString.contains("dQw4w9WgXcQ"))
        let trailing = try HTMLSource.normalizingForWallpaper(#require(URL(string: "https://youtu.be/dQw4w9WgXcQ/extra")))
        #expect(trailing == plain)
    }
}
