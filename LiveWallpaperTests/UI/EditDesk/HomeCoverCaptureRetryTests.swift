import CoreGraphics
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Home cover capture retry")
struct HomeCoverCaptureRetryTests {
    private static func pixel() throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return try #require(context.makeImage())
    }

    @Test("A session with no frame yet is captured again until it has one")
    func retriesUntilAFrameLands() async throws {
        let frame = try Self.pixel()
        var calls = 0
        let image = await HomePage.captureCover(
            retryDelays: HomePage.coverRetryDelays,
            isNewest: { true },
            sleep: { _ in },
            capture: {
                calls += 1
                return calls < 8 ? nil : frame
            }
        )
        #expect(image === frame, "a capture that is nil during a transition hold leaves the card on the previous wallpaper")
        #expect(calls == 8, "a frame later than the old 1.4-second capture window must still refresh the preview")
    }

    private static func display(cover: CGImage?) -> StageDisplay {
        StageDisplay(
            id: 1, fingerprint: "", frame: .zero, isBuiltin: false, name: "",
            badgeText: "", statusText: "", cover: cover, state: .empty
        )
    }

    @Test("A display whose wallpaper was removed drops the cover of the wallpaper it no longer runs")
    func aRemovedWallpaperDropsItsCover() throws {
        var display = try Self.display(cover: Self.pixel())
        let cleared = HomePage.reconcileCover(&display, hasConfiguration: false)
        #expect(cleared, "the in-flight capture of the removed wallpaper is not told to stand down")
        #expect(display.cover == nil, "the detail top bar keeps showing the removed wallpaper")
    }
}
