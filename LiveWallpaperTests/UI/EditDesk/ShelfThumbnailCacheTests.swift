import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

@MainActor
@Suite("Shelf thumbnail cache")
struct ShelfThumbnailCacheTests {
    private let size = CGSize(width: 200, height: 112)

    @MainActor
    private final class Fixture {
        var calls: [String] = []
        var cover: CGImage?
        var video: CGImage?
        var web: CGImage?
        /// What the box-sized video frame source hands back, and the boxes it was asked for.
        var frame: CGImage?
        var frameBoxes: [CGSize] = []
        var frameVideos: [WallpaperContent] = []
        #if !LITE_BUILD
        var scene: CGImage?
        /// What the card-sized cover decode hands back; logged with the long side it was asked for.
        var coverThumbnail: CGImage?
        var workshopContent: WallpaperContent?
        #endif
        /// While true a cover decode is logged but does not return, so a test can look at the tiles before it lands.
        var holding = false

        func sources() -> ShelfThumbnailCache.Sources {
            var sources = ShelfThumbnailCache.Sources()
            sources.cover = { name in
                self.calls.append("cover:\(name)")
                while self.holding {
                    try? await Task.sleep(for: .milliseconds(5))
                }
                return self.cover
            }
            sources.video = { _, _, _ in
                self.calls.append("video")
                return self.video
            }
            sources.videoFrame = { data, entryName, box in
                self.calls.append("frame")
                self.frameBoxes.append(box)
                self.frameVideos.append(.video(bookmarkData: data, packageEntryName: entryName))
                return self.frame
            }
            sources.web = { _, _ in
                self.calls.append("web")
                return self.web
            }
            #if !LITE_BUILD
            sources.scene = { _, _ in
                self.calls.append("scene")
                return self.scene
            }
            sources.coverThumbnail = { name, maxPixelSize in
                self.calls.append("coverThumbnail:\(name):\(maxPixelSize)")
                return self.coverThumbnail
            }
            sources.workshopContent = { _ in
                self.calls.append("content")
                return self.workshopContent
            }
            #endif
            return sources
        }
    }

    private func bookmark(cover: String? = nil) -> WallpaperBookmark {
        WallpaperBookmark(label: "", content: .video(bookmarkData: Data([1])), coverFileName: cover)
    }

    private func makeImage(filled color: CGColor? = nil) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: 1000, height: 560, bitsPerComponent: 8, bytesPerRow: 4000,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        if let color {
            context.setFillColor(color)
            context.fill(CGRect(x: 0, y: 0, width: 1000, height: 560))
        }
        return try #require(context.makeImage())
    }

    private func makeImage(width: Int, height: Int) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return try #require(context.makeImage())
    }

    /// The modal preview's box on a 2× display: 340×255 points.
    private let box = CGSize(width: 680, height: 510)

    @Test("A saved cover wins and is immediately available from the synchronous cache")
    func bookmarkCoverHit() async throws {
        let fixture = Fixture()
        fixture.cover = try makeImage()
        fixture.video = try makeImage()
        let cache = ShelfThumbnailCache(sources: fixture.sources())
        let request = ShelfThumbnailCache.Request.bookmark(bookmark(cover: "cover.png"))
        #expect(cache.cached(request, pixelSize: size, scale: 2) == nil)
        let image = try #require(await cache.image(request, pixelSize: size, scale: 2))
        #expect(cache.cached(request, pixelSize: size, scale: 2) === image)
        #expect(await cache.image(request, pixelSize: size, scale: 2) === image)
        #expect(fixture.calls == ["cover:cover.png"])
    }

    #if !LITE_BUILD

    private func workshopEntry(_ type: WPEType) -> WPEHistoryEntry {
        WPEHistoryEntry(origin: WPEOrigin(
            workshopID: "3441187616", title: "", originalType: type, sourceFolderBookmark: Data([2]),
            cacheRelativePath: nil, previewFileName: "preview.gif", entryFile: type == .video ? "cabin.mp4" : "scene.json"
        ), importedAt: Date(timeIntervalSince1970: 1_727_000_000))
    }

    @Test("A scene bookmark drawing its saved cover still names its scene, whose GIF plays over the cover")
    func coveredSceneBookmarkNamesItsScene() async throws {
        let fixture = Fixture()
        fixture.cover = try makeImage()
        fixture.scene = try makeImage()
        let cache = ShelfThumbnailCache(sources: fixture.sources())
        let origin = workshopEntry(.scene).origin
        let scene = SceneDescriptor(workshopID: origin.workshopID, cacheRelativePath: origin.workshopID, entryFile: "scene.json", capabilityTier: .imageOnly)
        let request = ShelfThumbnailCache.Request.bookmark(
            WallpaperBookmark(label: "", content: .scene(scene), wpeOrigin: origin, coverFileName: "cover.png")
        )
        _ = try #require(await cache.image(request, pixelSize: size, scale: 2))
        #expect(fixture.calls == ["cover:cover.png"], Comment(rawValue: "\(fixture.calls)"))
        #expect(request.scenePreviewOrigin == origin, "a bookmark drawing its saved cover no longer names its scene")
    }
    #endif

    // MARK: The modal's still

    @Test("The modal's still keeps the whole picture: a square fits the box and a wide one fits its width")
    func stillFitsTheWholePicture() async throws {
        let fixture = Fixture()
        fixture.cover = try makeImage(width: 1024, height: 1024)
        let cache = ShelfThumbnailCache(sources: fixture.sources())
        let square = try #require(await cache.still(.bookmark(bookmark(cover: "square.png")), box: box))
        #expect(square.width == 510 && square.height == 510, Comment(rawValue: "a square still came out \(square.width)×\(square.height)"))
        fixture.cover = try makeImage()
        let wide = try #require(await cache.still(.bookmark(bookmark(cover: "wide.png")), box: box))
        #expect(wide.width == 680 && wide.height == 381, Comment(rawValue: "a 1000×560 still came out \(wide.width)×\(wide.height)"))
    }

}
