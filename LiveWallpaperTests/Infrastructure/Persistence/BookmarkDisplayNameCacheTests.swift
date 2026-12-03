import Testing
import Foundation
import LiveWallpaperCore
import Observation
@testable import LiveWallpaper

@Suite("BookmarkDisplayNameCache")
@MainActor
struct BookmarkDisplayNameCacheTests {
    private let bookmarkA = Data("bookmark-A".utf8)

    @Test("resolveIfNeeded is idempotent — same bookmark resolved once")
    func resolveIfNeededIsIdempotent() {
        let cache = BookmarkDisplayNameCache()
        cache.resolveIfNeeded(bookmarkA)
        #expect(cache.name(for: bookmarkA) == nil)
        cache.record(bookmarkA, name: "manual.mp4")
        cache.resolveIfNeeded(bookmarkA)
        #expect(cache.name(for: bookmarkA) == "manual.mp4")
    }
}
