import AppKit
import ImageIO
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing
import UniformTypeIdentifiers

/// Hover to play on the shelf: only a card whose scene's preview is a GIF, played over the card's picture once the pointer rests on it.
extension EditDeskStageViewTests {
    private static func sceneOrigin(preview file: String) -> WPEOrigin {
        WPEOrigin(
            workshopID: "123", title: "Scene", originalType: .scene,
            sourceFolderBookmark: Data([2]), cacheRelativePath: nil, previewFileName: file
        )
    }

    private static func preview(on tile: ShelfCardLayer) -> CAKeyframeAnimation? {
        tile.thumbnail.animation(forKey: ShelfPreviewPlayer.animationKey) as? CAKeyframeAnimation
    }

    #if !LITE_BUILD

    @Test("A Workshop card plays the author's GIF over its saved cover as over the author's preview; one showing its video's frame plays none")
    func workshopCardPlaysTheAuthorsGIFOverItsCover() {
        let entry = WPEHistoryEntry(origin: Self.sceneOrigin(preview: "preview.gif"), importedAt: Date(timeIntervalSince1970: 0))
        let video = WPEHistoryEntry(origin: WPEOrigin(
            workshopID: "456", title: "Video", originalType: .video, sourceFolderBookmark: Data([2]),
            cacheRelativePath: nil, previewFileName: "preview.gif", entryFile: "clip.mp4"
        ), importedAt: Date(timeIntervalSince1970: 0))
        func playsGIF(_ request: ShelfThumbnailCache.Request) -> Bool {
            ShelfPreviewPlayback.displaysGIF(showsPicture: true, previewOrigin: request.scenePreviewOrigin)
        }
        #expect(playsGIF(.workshop(entry)), "control: the author's GIF no longer plays")
        #expect(playsGIF(.workshop(entry, coverRevision: 1)), "a card showing its saved cover plays no GIF over it")
        #expect(!playsGIF(.workshop(video)), "a card showing its video's frame played the author's GIF")
    }
    #endif
}
