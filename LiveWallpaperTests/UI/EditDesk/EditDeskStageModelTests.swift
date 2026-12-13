import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Observation
import Testing

@MainActor
@Suite("Edit Desk stage model")
struct EditDeskStageModelTests {
    private static func makeImage() throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 8,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return try #require(context.makeImage())
    }

    private static func shelf(_ count: Int) -> [StageCard] {
        (0 ..< count).map {
            StageCard(id: "card-\($0)", title: "Card \($0)", metaLine: "", thumbnail: nil, nowPlaying: nil, isDraggable: true)
        }
    }

    private static func cardsWithThumbnail(_ model: EditDeskStageModel) -> [Int] {
        model.shelfItems.indices.filter { model.shelfItems[$0].thumbnail != nil }
    }

    @Test("A card scrolled out and back in gets its cached thumbnail back")
    func shelfThumbnailReturnsAfterScrollingBack() throws {
        let model = EditDeskStageModel()
        model.shelfItems = Self.shelf(30)
        var cache: [Int: CGImage] = [:]
        for index in 0 ..< 30 {
            cache[index] = try Self.makeImage()
        }

        model.report(visibleShelfRange: 0 ..< 10)
        _ = model.refreshShelfThumbnails { cache[$0] }
        #expect(Self.cardsWithThumbnail(model) == Array(0 ..< 14))

        model.report(visibleShelfRange: 20 ..< 30)
        _ = model.refreshShelfThumbnails { cache[$0] }
        #expect(Self.cardsWithThumbnail(model) == Array(16 ..< 30))

        model.report(visibleShelfRange: 0 ..< 10)
        _ = model.refreshShelfThumbnails { cache[$0] }
        #expect(Self.cardsWithThumbnail(model) == Array(0 ..< 14), "Cards scrolled back into view stay blank although the cache still has their images")
        #expect((0 ..< 14).allSatisfy { model.shelfItems[$0].thumbnail === cache[$0] })
    }

    @Test("A decode that finishes after its card left the kept band does not pin the image to it")
    func lateDecodeOutsideTheBandIsDropped() throws {
        let model = EditDeskStageModel()
        model.shelfItems = Self.shelf(40)
        model.report(visibleShelfRange: 0 ..< 10)
        let image = try Self.makeImage()

        model.landThumbnail(image, for: "card-5", at: 5)
        model.landThumbnail(image, for: "card-30", at: 30)
        model.landThumbnail(image, for: "card-5", at: 6)
        #expect(model.shelfItems[6].thumbnail == nil)
        #expect(model.shelfItems[5].thumbnail === image)
        #expect(model.shelfItems[30].thumbnail == nil, "A late decode keeps its image alive on a card nobody is looking at")
    }
}
