import Foundation
@testable import LiveWallpaper
import Testing

@Suite("VideoEffectsManager: blur radius clamp")
struct VideoEffectsManagerTests {
    @Test("Non-finite or non-positive blur radius falls back to 0 (off)")
    func nonFiniteOrNonPositiveFallsBackToZero() {
        #expect(VideoEffectsManager.clampedBlurRadius(.nan) == 0)
        #expect(VideoEffectsManager.clampedBlurRadius(-5) == 0)
        #expect(VideoEffectsManager.clampedBlurRadius(0) == 0)
    }
}

@Suite("VideoEffectsManager: autoTimeTint hour cache", .serialized)
struct VideoEffectsManagerWarmthCacheTests {
    private static let calendar = Calendar(identifier: .gregorian)

    private static func date(hour: Int, minute: Int = 0, second: Int = 0) -> Date {
        var components = DateComponents()
        components.year = 2026
        components.month = 1
        components.day = 1
        components.hour = hour
        components.minute = minute
        components.second = second
        return calendar.date(from: components)!
    }

    @Test("A time zone change invalidates the cache even though the clock moved forward")
    func timeZoneChangeInvalidates() {
        defer { VideoEffectsManager.currentDateProvider = Date.init }
        VideoEffectsManager.resetWarmthCacheForTesting()

        VideoEffectsManager.currentDateProvider = { Self.date(hour: 10) }
        let before = VideoEffectsManager.warmthForCurrentHour()

        // The clock keeps moving forward, so both bounds still hold; only the
        // local hour changed underneath, which is what the observer is for.
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        VideoEffectsManager.currentDateProvider = { Self.date(hour: 10, minute: 30) }
        let after = VideoEffectsManager.warmthForCurrentHour()

        #expect(before == 6500)
        #expect(after == 6500)
        #expect(VideoEffectsManager.warmthRecomputeCount == 2)
    }
}
