import Foundation
@testable import LiveWallpaper
@testable import LiveWallpaperCore
import Testing

@Suite("SchedulePolicy")
struct SchedulePolicyTests {
    @Test("Universal schedules cover midnight, restore the fallback and avoid redundant reloads")
    @MainActor
    func universalDailyCycle() throws {
        let web = WallpaperQueueEntry(title: "Web", content: .html(source: .inline("hello"), config: .default))
        let video = WallpaperQueueEntry(title: "Video", content: .video(bookmarkData: Data([1])))
        var config = ScreenConfiguration(screenID: 1, wallpaper: video.content)
        config.wallpaperMode = .schedule
        config.scheduleFallback = video
        config.scheduleSlots = [ScheduleSlot(startHour: 22, endHour: 6, label: "Night", wallpaper: web)]
        #expect(SchedulePolicy.decision(for: config, minute: 23 * 60) == .applyWallpaper(web))
        #expect(SchedulePolicy.decision(for: config, minute: 0) == .applyWallpaper(web))
        config = config.applyingAutomationEntry(web)
        #expect(SchedulePolicy.decision(for: config, minute: 3 * 60) == .none)
        #expect(SchedulePolicy.decision(for: config, minute: 6 * 60) == .applyWallpaper(video))
        let allDay = ScheduleSlot(startHour: 0, endHour: 24, label: "All day", wallpaper: web)
        #expect(SchedulePolicy.minuteRanges(for: allDay) == [0 ..< 1440])
        #expect(try !SchedulePolicy.conflicts(slot: allDay, against: #require(config.scheduleSlots)).isEmpty)
        config.scheduleSlots = [allDay]
        #expect(WallpaperAutomationCoordinator.hasDemand(config))
    }

    // MARK: - conflicts

    @Test("conflicts returns the overlapping slot IDs across hour boundaries", arguments: [
        (6, 12, "Morning", 10, 14, "Late Morning", true),
        (6, 12, "A", 12, 18, "B", false),
        (22, 6, "Night", 4, 9, "Morning", true),
        (8, 8, "Empty", 0, 24, "Wrap-disguise", false),
    ])
    func conflicts(start: Int, end: Int, label: String,
                   otherStart: Int, otherEnd: Int, otherLabel: String, overlaps: Bool) {
        let slot = ScheduleSlot(startHour: start, endHour: end, label: label)
        let other = ScheduleSlot(startHour: otherStart, endHour: otherEnd, label: otherLabel)
        let expected: Set<UUID> = overlaps ? [other.id] : []
        #expect(SchedulePolicy.conflicts(slot: slot, against: [other]) == expected)
    }
}
