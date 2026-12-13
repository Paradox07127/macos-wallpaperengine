import Foundation
@testable import LiveWallpaper
import os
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
    private static let utc = TimeZone(identifier: "UTC")!

    private static func calendar(in zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    private static func utcDate(hour: Int, minute: Int = 0) -> Date {
        calendar(in: utc).date(from: DateComponents(year: 2026, month: 1, day: 1, hour: hour, minute: minute))!
    }

    @Test("A time zone change invalidates the cache even though the clock stays inside the cached hour")
    func timeZoneChangeInvalidates() {
        defer { VideoEffectsManager.resetWarmthCacheForTesting() }
        let now = OSAllocatedUnfairLock(initialState: Self.utcDate(hour: 10))
        let zone = OSAllocatedUnfairLock(initialState: Self.utc)
        VideoEffectsManager.resetWarmthCacheForTesting(
            date: { now.withLock { $0 } },
            calendar: { Self.calendar(in: zone.withLock { $0 }) }
        )

        let before = VideoEffectsManager.warmthForCurrentHour()

        // 10:30 UTC is still inside the cached 10:00–11:00 interval, so only the observer can drop the stale hour.
        now.withLock { $0 = Self.utcDate(hour: 10, minute: 30) }
        zone.withLock { $0 = TimeZone(secondsFromGMT: 8 * 3600)! }
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        let after = VideoEffectsManager.warmthForCurrentHour()

        #expect(before == 6500)
        #expect(after == 4500, "18:30 local maps to the evening warmth; 6500 means the cached UTC hour was served")
    }
}
