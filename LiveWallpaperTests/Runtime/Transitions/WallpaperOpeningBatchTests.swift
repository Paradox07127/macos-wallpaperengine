import CoreGraphics
@testable import LiveWallpaper
import Testing

@Suite("Wallpaper opening batch")
@MainActor
struct WallpaperOpeningBatchTests {
    @Test("Every display in one batch shares the batch's start barrier; another batch has its own")
    func displaysShareTheBatchBarrier() throws {
        let batch = WallpaperOpeningBatch(displayIDs: [1, 2], effect: .loom)
        let other = WallpaperOpeningBatch(displayIDs: [1], effect: .loom)
        let first = try #require(batch.claim(1))
        let second = try #require(batch.claim(2))
        let elsewhere = try #require(other.claim(1))
        #expect(first.barrier === batch.barrier)
        #expect(second.barrier === first.barrier)
        #expect(elsewhere.barrier !== first.barrier)
    }
}
