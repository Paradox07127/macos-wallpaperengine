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
            sources.workshopContent = { _ in
                self.calls.append("content")
                return self.workshopContent
            }
            #endif
            sources.coverThumbnail = { name, size in
                self.calls.append("thumbnail:\(name):\(Int(size.width))x\(Int(size.height))")
                return self.cover
            }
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
        #expect(fixture.calls == ["thumbnail:cover.png:200x112"])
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
        #expect(fixture.calls == ["thumbnail:cover.png:200x112"], Comment(rawValue: "\(fixture.calls)"))
        #expect(request.scenePreviewOrigin == origin, "a bookmark drawing its saved cover no longer names its scene")
    }
    #endif

    @MainActor
    private final class HeldDecode {
        var holding = true
        var started = 0
        var cancelled = 0
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test("Cancelling the last card waiting for a thumbnail cancels its decode; another card still waiting keeps it", .timeLimit(.minutes(1)))
    func lastWaiterCancelsTheDecode() async throws {
        let cover = try makeImage()
        let decode = HeldDecode()
        var sources = ShelfThumbnailCache.Sources()
        sources.coverThumbnail = { _, _ in
            decode.started += 1
            while decode.holding, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
            }
            if Task.isCancelled {
                decode.cancelled += 1
            }
            return cover
        }
        let cache = ShelfThumbnailCache(sources: sources)
        let request = ShelfThumbnailCache.Request.bookmark(bookmark(cover: "held.png"))
        let first = Task { await cache.image(request, pixelSize: size, scale: 2) }
        let second = Task { await cache.image(request, pixelSize: size, scale: 2) }
        await waitUntil { decode.started == 1 }

        first.cancel()
        for _ in 0 ..< 20 {
            await Task.yield()
        }
        #expect(decode.cancelled == 0, "cancelling one card cancelled the decode another card still waits for")
        second.cancel()
        await waitUntil { decode.cancelled == 1 }
        #expect(decode.cancelled == 1, "the decode kept running with no card waiting for it")

        decode.holding = false
        _ = await first.value
        _ = await second.value
        #expect(await cache.image(request, pixelSize: size, scale: 2) != nil)
        #expect(decode.started == 2, "a new request joined the cancelled decode")
    }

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
