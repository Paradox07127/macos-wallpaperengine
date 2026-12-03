import CoreGraphics
import Foundation
import Testing
@testable import LiveWallpaperCore

@Suite("Display arrangement map geometry")
struct DisplayArrangementLayoutTests {
    /// 1920×1080 main at the origin, a second panel docked to its right.
    private let main = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    private let right = CGRect(x: 1920, y: 0, width: 1920, height: 1080)
    /// Global display space is y-up, so a display sitting physically ABOVE the
    /// main one has a positive origin.y.
    private let above = CGRect(x: 0, y: 1080, width: 1920, height: 1080)

    @Test("A display physically above the main one is drawn above it")
    func verticalAxisIsFlippedForDrawing() {
        let bounds = DisplayArrangementLayout.bounds(of: [main, above])
        let scale = DisplayArrangementLayout.scale(bounds: bounds, in: CGSize(width: 384, height: 150))
        let mainRect = DisplayArrangementLayout.tileRect(for: main, bounds: bounds, scale: scale, gap: 0)
        let aboveRect = DisplayArrangementLayout.tileRect(for: above, bounds: bounds, scale: scale, gap: 0)

        #expect(aboveRect.minY < mainRect.minY)
        #expect(abs(aboveRect.minY) < 0.001)
        #expect(abs(aboveRect.maxY - mainRect.minY) < 0.001)
    }
}
