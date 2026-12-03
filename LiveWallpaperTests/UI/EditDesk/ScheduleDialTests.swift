import AppKit
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("Schedule dial") @MainActor
struct ScheduleDialTests {
    @Test("All 24 hours round-trip through the dial; midnight and wrapping slot midpoints are stable")
    func geometry() {
        let center = CGPoint(x: 200, y: 200)
        for hour in 0 ..< 24 {
            let point = ScheduleDialGeometry.point(hour: Double(hour), radius: 100, center: center)
            #expect(ScheduleDialGeometry.minute(at: point, center: center) == hour * 60)
        }
        #expect(ScheduleDialGeometry.midpoint(ScheduleSlot(startHour: 22, endHour: 6, label: "Night")) == 2)
        #expect(ScheduleDialGeometry.midpoint(ScheduleSlot(startHour: 0, endHour: 24, label: "Day")) == 12)
        let beforeBoundary = ScheduleDialGeometry.point(hour: 5.8, radius: 100, center: center)
        #expect(Int(ScheduleDialGeometry.fractionalHour(at: beforeBoundary, center: center)) == 5)
        #expect(ScheduleDialGeometry.minute(at: beforeBoundary, center: center) == 360)
        #expect(ScheduleDialGeometry.span(ScheduleSlot(startHour: 8, endHour: 8, label: "Empty")) == 0)
    }
}
